import { describe, it, expect, vi, afterEach } from "vitest";
import { fakeBackend, type Row } from "./helpers/fake_backend";
import { withTeamPlans } from "../plans";
import { checkAgent, planForUser, seatHolders } from "../plan_access";
import { acceptInvite, inviteMember } from "../teams";
import { purgeExpiredScans } from "../retention";
import { createIncident, heartbeatAgent, listAgents, uploadScan } from "../guardian";
import { dispatchCvePushNotification, dispatchIncidentNotification } from "../notifications";
import { dispatchMailWebhook } from "../webhooks";

afterEach(() => vi.unstubAllGlobals());

const DAY = 86_400_000;
const ME = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const OWNER = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const STRANGER = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const agentId = (n: number) => `0000000${n}-0000-4000-8000-000000000000`;

const profile = (user_id: string, p: Record<string, unknown> = {}): Row => ({
  user_id, plan: "community", trial_ends_at: null, subscription_status: null, current_period_end: null, ...p,
});
const operator = (user_id: string) => profile(user_id, { plan: "operator", subscription_status: "active" });
const endedTrial = (user_id: string) => profile(user_id, { trial_ends_at: new Date(Date.now() - DAY).toISOString() });
const agent = (n: number, user_id = ME): Row => ({
  id: agentId(n), user_id, hostname: `host-${n}`, created_at: `2026-0${n}-01T00:00:00Z`,
});

function backend(tables: Record<string, Row[]>) {
  const be = fakeBackend({
    tables: {
      profiles: [], teams: [], team_members: [], agents: [], scans: [], devices: [], incidents: [],
      notification_prefs: [], webhooks: [],
      ...tables,
    },
  });
  vi.stubGlobal("fetch", be.fetch);
  return be;
}

const user = { id: ME, email: "me@shadowcypher.site" };
const post = (path: string, body?: unknown) =>
  new Request(`https://api.example${path}`, { method: "POST", body: body === undefined ? undefined : JSON.stringify(body) });

describe("withTeamPlans", () => {
  it("gives Operator to members of a team whose owner is on Operator", () => {
    expect(withTeamPlans("community", ["operator"])).toBe("operator");
    expect(withTeamPlans("guardian_pro", ["community", "operator"])).toBe("operator");
  });

  it("passes nothing on from an owner who is not on Operator", () => {
    expect(withTeamPlans("community", ["guardian_pro"])).toBe("community");
    expect(withTeamPlans("community", [])).toBe("community");
  });

  it("never lowers a member's own plan", () => {
    expect(withTeamPlans("guardian_pro", ["community"])).toBe("guardian_pro");
    expect(withTeamPlans("operator", [])).toBe("operator");
  });
});

describe("planForUser", () => {
  it("is the user's own plan when they are in no team", async () => {
    const be = backend({ profiles: [profile(ME, { plan: "guardian_pro", subscription_status: "active" })] });
    expect(await planForUser(be.env, ME)).toBe("guardian_pro");
  });

  it("is Operator for an active member of an Operator owner's team", async () => {
    const be = backend({
      profiles: [profile(ME), operator(OWNER)],
      teams: [{ id: "11111111-1111-4111-8111-111111111111", owner_id: OWNER }],
      team_members: [{ team_id: "11111111-1111-4111-8111-111111111111", user_id: ME, status: "active" }],
    });
    expect(await planForUser(be.env, ME)).toBe("operator");
  });

  it("is the user's own plan once they leave, or while the invite is pending", async () => {
    for (const status of ["left", "pending"]) {
      const be = backend({
        profiles: [profile(ME), operator(OWNER)],
        teams: [{ id: "11111111-1111-4111-8111-111111111111", owner_id: OWNER }],
        team_members: [{ team_id: "11111111-1111-4111-8111-111111111111", user_id: ME, status }],
      });
      expect(await planForUser(be.env, ME)).toBe("community");
    }
  });

  it("is the user's own plan when the owner's subscription has lapsed", async () => {
    const be = backend({
      profiles: [profile(ME), profile(OWNER, { plan: "operator", subscription_status: "canceled" })],
      teams: [{ id: "11111111-1111-4111-8111-111111111111", owner_id: OWNER }],
      team_members: [{ team_id: "11111111-1111-4111-8111-111111111111", user_id: ME, status: "active" }],
    });
    expect(await planForUser(be.env, ME)).toBe("community");
  });

  it("uses a profile the caller already has, without reading it again", async () => {
    const be = backend({});
    expect(await planForUser(be.env, ME, operator(ME) as never)).toBe("operator");
    expect(be.calls).not.toContain("GET profiles");
  });
});

describe("checkAgent", () => {
  it("accepts data with no agent_id: an on-demand scan, which every plan includes", async () => {
    const be = backend({ agents: [agent(1), agent(2)] });
    expect(await checkAgent(be.env, ME, undefined, "community")).toBe("ok");
    expect(await checkAgent(be.env, ME, null, "community")).toBe("ok");
  });

  it("keeps the oldest agents up to the limit and pauses the rest", async () => {
    // Registered out of order, to show it goes by registration date.
    const be = backend({ agents: [agent(3), agent(1), agent(2)] });
    expect(await checkAgent(be.env, ME, agentId(1), "community")).toBe("ok");
    expect(await checkAgent(be.env, ME, agentId(2), "community")).toBe("over_plan_limit");
    expect(await checkAgent(be.env, ME, agentId(3), "community")).toBe("over_plan_limit");
    expect(await checkAgent(be.env, ME, agentId(3), "guardian_pro")).toBe("ok");
  });

  it("refuses an agent that belongs to someone else, or an id that is not an agent's", async () => {
    const be = backend({ agents: [agent(1), agent(2, STRANGER)] });
    expect(await checkAgent(be.env, ME, agentId(2), "operator")).toBe("unknown_agent");
    expect(await checkAgent(be.env, ME, "not-a-uuid", "operator")).toBe("unknown_agent");
    expect(await checkAgent(be.env, ME, 42, "operator")).toBe("unknown_agent");
  });
});

describe("Guardian after a trial ends", () => {
  // Three agents registered during the 14-day Pro trial; the trial is over.
  const afterTrial = () => backend({ profiles: [endedTrial(ME)], agents: [agent(1), agent(2), agent(3)] });

  it("lets the first agent keep reporting", async () => {
    const be = afterTrial();
    expect((await heartbeatAgent(post(`/v1/agents/heartbeat?agent_id=${agentId(1)}`), be.env, user, {})).status).toBe(200);
    expect((await uploadScan(post("/v1/scans", { scan_type: "arp", agent_id: agentId(1) }), be.env, user, {})).status).toBe(200);
    expect(be.tables.scans).toHaveLength(1);
  });

  it("takes the agent_id from a JSON body as well, as the desktop app sends it", async () => {
    const be = afterTrial();
    expect((await heartbeatAgent(post("/v1/agents/heartbeat", { agent_id: agentId(1) }), be.env, user, {})).status).toBe(200);
    expect((await heartbeatAgent(post("/v1/agents/heartbeat", { agent_id: agentId(2) }), be.env, user, {})).status).toBe(402);
    expect((await heartbeatAgent(post("/v1/agents/heartbeat"), be.env, user, {})).status).toBe(400);
  });

  it("pauses the others with 402 and stores nothing from them", async () => {
    const be = afterTrial();
    const hb = await heartbeatAgent(post(`/v1/agents/heartbeat?agent_id=${agentId(2)}`), be.env, user, {});
    expect(hb.status).toBe(402);
    expect(await hb.json()).toMatchObject({ error: "plan_required", current_plan: "community" });

    const scan = await uploadScan(post("/v1/scans", { scan_type: "arp", agent_id: agentId(3), devices: [{ mac: "aa:bb" }] }), be.env, user, {});
    expect(scan.status).toBe(402);
    const inc = await createIncident(post("/v1/incidents", { severity: "warning", category: "arp", title: "x", agent_id: agentId(2) }), be.env, user, {});
    expect(inc.status).toBe(402);

    expect(be.tables.scans).toEqual([]);
    expect(be.tables.devices).toEqual([]);
    expect(be.tables.incidents).toEqual([]);
  });

  it("still accepts an on-demand scan sent without an agent", async () => {
    const be = afterTrial();
    expect((await uploadScan(post("/v1/scans", { scan_type: "arp" }), be.env, user, {})).status).toBe(200);
  });

  it("refuses data sent as another user's agent", async () => {
    const be = backend({ profiles: [operator(ME)], agents: [agent(1, STRANGER)] });
    const res = await uploadScan(post("/v1/scans", { scan_type: "arp", agent_id: agentId(1) }), be.env, user, {});
    expect(res.status).toBe(404);
    expect(be.tables.scans).toEqual([]);
  });

  it("marks the paused agents in the agent list", async () => {
    const be = afterTrial();
    const body = await (await listAgents(new Request("https://api.example/v1/agents"), be.env, user, {})).json() as {
      agents: Array<{ id: string; paused_by_plan: boolean }>; plan: string; max_agents: number;
    };
    expect(body).toMatchObject({ plan: "community", max_agents: 1 });
    const paused = Object.fromEntries(body.agents.map((a) => [a.id, a.paused_by_plan]));
    expect(paused).toEqual({ [agentId(1)]: false, [agentId(2)]: true, [agentId(3)]: true });
  });

  it("lets a team member's agents report under the owner's Operator plan", async () => {
    const be = backend({
      profiles: [endedTrial(ME), operator(OWNER)],
      teams: [{ id: "11111111-1111-4111-8111-111111111111", owner_id: OWNER }],
      team_members: [{ team_id: "11111111-1111-4111-8111-111111111111", user_id: ME, status: "active" }],
      agents: [agent(1), agent(2), agent(3)],
    });
    const res = await uploadScan(post("/v1/scans", { scan_type: "arp", agent_id: agentId(3) }), be.env, user, {});
    expect(res.status).toBe(200);
  });
});

describe("alerts", () => {
  it("sends no CVE push on the free plan, without even reading the push settings", async () => {
    const be = backend({ profiles: [profile(ME)] });
    be.env.PUSH_VAPID_PRIVATE_KEY = "k";
    await dispatchCvePushNotification(be.env, ME, { cve_id: "CVE-1", severity: "HIGH", device_name: "nas", description: "d" });
    expect(be.calls).not.toContain("GET notification_prefs");
  });

  it("reads the push settings for a team member on an Operator team", async () => {
    const be = backend({
      profiles: [profile(ME), operator(OWNER)],
      teams: [{ id: "11111111-1111-4111-8111-111111111111", owner_id: OWNER }],
      team_members: [{ team_id: "11111111-1111-4111-8111-111111111111", user_id: ME, status: "active" }],
    });
    be.env.PUSH_VAPID_PRIVATE_KEY = "k";
    await dispatchCvePushNotification(be.env, ME, { cve_id: "CVE-1", severity: "HIGH", device_name: "nas", description: "d" });
    expect(be.calls).toContain("GET notification_prefs");
  });

  it("gives a team member incident alerts the owner pays for", async () => {
    const free = backend({ profiles: [profile(ME)] });
    const r1 = await dispatchIncidentNotification(free.env, { id: "i", severity: "critical", category: "arp", title: "t", detail: null, user_id: ME });
    expect(r1.reason).toBe("alerts_require_pro");

    const member = backend({
      profiles: [profile(ME), operator(OWNER)],
      teams: [{ id: "11111111-1111-4111-8111-111111111111", owner_id: OWNER }],
      team_members: [{ team_id: "11111111-1111-4111-8111-111111111111", user_id: ME, status: "active" }],
    });
    const r2 = await dispatchIncidentNotification(member.env, { id: "i", severity: "critical", category: "arp", title: "t", detail: null, user_id: ME });
    expect(r2.reason).not.toBe("alerts_require_pro");
  });
  it("stops forwarding mail to a webhook once the trial has ended", async () => {
    const mail = { from: "a@example.com", to: "me@shadowcypher.site", subject: "s", preview: "p", received_at: "2026-12-01T00:00:00Z", user_id: ME };
    const lapsed = backend({ profiles: [endedTrial(ME)] });
    await dispatchMailWebhook(lapsed.env, mail);
    expect(lapsed.calls).not.toContain("GET webhooks");

    const paid = backend({ profiles: [profile(ME, { plan: "guardian_pro", subscription_status: "active" })] });
    await dispatchMailWebhook(paid.env, mail);
    expect(paid.calls).toContain("GET webhooks");
  });
});

describe("team size", () => {
  const TEAM = "11111111-1111-4111-8111-111111111111";
  const TEAM2 = "22222222-2222-4222-8222-222222222222";
  const member = (n: number) => `9999999${n}-9999-4999-8999-999999999999`;
  const active = (n: number, team = TEAM): Row => ({
    team_id: team, user_id: member(n), invited_email: null, role: "member", status: "active", joined_at: `2026-0${n}-01T00:00:00Z`,
  });
  const ownerRow = (team = TEAM): Row => ({ team_id: team, user_id: OWNER, invited_email: OWNER, role: "owner", status: "active", joined_at: "2025-01-01T00:00:00Z" });
  const invited = (email: string, team = TEAM): Row => ({ team_id: team, user_id: null, invited_email: email, role: "member", status: "pending", joined_at: null });
  const owner = { id: OWNER, email: "owner@shadowcypher.site" };

  it("covers the five earliest to join, counting someone in two teams once, and never the owner", () => {
    const rows = [ownerRow(), active(7), active(2), active(1, TEAM2), active(1), active(3), active(4), active(5), active(6)];
    expect([...seatHolders(rows as never, OWNER)].sort()).toEqual([1, 2, 3, 4, 5].map(member).sort());
  });

  it("gives Operator to the first five members only", async () => {
    const be = backend({
      profiles: [operator(OWNER), ...[1, 2, 3, 4, 5, 6].map((n) => profile(member(n)))],
      teams: [{ id: TEAM, owner_id: OWNER }],
      team_members: [ownerRow(), ...[1, 2, 3, 4, 5, 6].map((n) => active(n))],
    });
    expect(await planForUser(be.env, member(5))).toBe("operator");
    expect(await planForUser(be.env, member(6))).toBe("community");
  });

  it("refuses a sixth invite, counting pending invites and every team the owner has", async () => {
    const be = backend({
      profiles: [operator(OWNER)],
      teams: [{ id: TEAM, owner_id: OWNER }, { id: TEAM2, owner_id: OWNER }],
      team_members: [ownerRow(), ownerRow(TEAM2), active(1), active(2), invited("c@example.com"), active(3, TEAM2), invited("e@example.com", TEAM2)],
    });
    const res = await inviteMember(post("/v1/teams/invite", { team_id: TEAM, email: "f@example.com" }), be.env, owner, {});
    expect(res.status).toBe(409);
    expect(await res.json()).toMatchObject({ error: "team_member_limit", limit: 5 });
    expect(be.tables.team_members.some((r) => r.invited_email === "f@example.com")).toBe(false);
  });

  it("still lets the owner re-send an invite that already holds a seat", async () => {
    const be = backend({
      profiles: [operator(OWNER)],
      teams: [{ id: TEAM, owner_id: OWNER }],
      team_members: [ownerRow(), active(1), active(2), active(3), active(4), invited("e@example.com")],
    });
    const res = await inviteMember(post("/v1/teams/invite", { team_id: TEAM, email: "E@example.com" }), be.env, owner, {});
    expect(res.status).toBe(200);
  });

  it("allows invites while seats are free", async () => {
    const be = backend({
      profiles: [operator(OWNER)],
      teams: [{ id: TEAM, owner_id: OWNER }],
      team_members: [ownerRow(), active(1), active(2), active(3), active(4)],
    });
    expect((await inviteMember(post("/v1/teams/invite", { team_id: TEAM, email: "e@example.com" }), be.env, owner, {})).status).toBe(200);
  });

  it("refuses to accept an invite into a team that is already full", async () => {
    const be = backend({
      teams: [{ id: TEAM, owner_id: OWNER }],
      team_members: [ownerRow(), ...[1, 2, 3, 4, 5].map((n) => active(n)), { ...invited("me@shadowcypher.site"), user_id: ME }],
    });
    const res = await acceptInvite(post("/v1/teams/accept", { team_id: TEAM }), be.env, user, {});
    expect(res.status).toBe(409);
    expect(be.tables.team_members.find((r) => r.user_id === ME)?.status).toBe("pending");
  });

  it("purges history for a member past the limit as for their own plan", async () => {
    const be = backend({
      profiles: [operator(OWNER), ...[1, 2, 3, 4, 5, 6].map((n) => profile(member(n)))],
      teams: [{ id: TEAM, owner_id: OWNER }],
      team_members: [ownerRow(), ...[1, 2, 3, 4, 5, 6].map((n) => active(n))],
      scans: [
        { id: "fifth", user_id: member(5), started_at: new Date(Date.now() - 400 * DAY).toISOString() },
        { id: "sixth", user_id: member(6), started_at: new Date(Date.now() - 400 * DAY).toISOString() },
      ],
    });
    await purgeExpiredScans(be.env);
    expect(be.tables.scans.map((r) => r.id)).toEqual(["fifth"]);
  });
});
