import { describe, it, expect, vi, afterEach } from "vitest";
import { fakeBackend, type Row } from "./helpers/fake_backend";
import { canUseRoom, dmParticipants, getMessages, getOnlineUsers, sendMessage, updatePresence } from "../chat";

afterEach(() => vi.unstubAllGlobals());

const ALICE = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const BOB = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const MALLORY = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const TEAM = "11111111-1111-4111-8111-111111111111";
// openDm names a DM from the first 12 hex digits of each user id, which
// anyone can see on #global messages, so the name is not a secret.
const DM = `dm${ALICE.replace(/-/g, "").slice(0, 12)}${BOB.replace(/-/g, "").slice(0, 12)}`;

const user = (id: string, handle: string) => ({ id, email: `${handle}@shadowcypher.site`, handle });
const alice = user(ALICE, "alice");
const bob = user(BOB, "bob");
const mallory = user(MALLORY, "mallory");

function backend(extra: Record<string, Row[]> = {}) {
  const be = fakeBackend({
    tables: {
      chat_rooms: [
        { id: "r-dm", name: DM, display_name: `alice:bob:${ALICE}:${BOB}`, room_type: "dm", team_id: null },
        { id: "r-team", name: "team-x", display_name: "#team-x", room_type: "team", team_id: TEAM },
        { id: "r-global", name: "global", display_name: "#global", room_type: "global", team_id: null },
      ],
      chat_messages: [{ id: "m1", room_id: "r-dm", user_id: ALICE, nick: "alice", content: "the secret", created_at: "2026-12-01T00:00:00Z" }],
      chat_presence: [],
      user_keys: [],
      profiles: [],
      team_members: [
        { team_id: TEAM, user_id: ALICE, status: "active" },
        { team_id: TEAM, user_id: MALLORY, status: "left" },
      ],
      ...extra,
    },
  });
  vi.stubGlobal("fetch", be.fetch);
  return be;
}

const get = (path: string) => new Request(`https://api.example${path}`);
const post = (path: string, body: unknown) => new Request(`https://api.example${path}`, { method: "POST", body: JSON.stringify(body) });

describe("dmParticipants", () => {
  it("reads the two user ids from a DM's display name", () => {
    expect(dmParticipants(`alice:bob:${ALICE}:${BOB}`)).toEqual([ALICE, BOB]);
  });
  it("finds no one in anything else", () => {
    expect(dmParticipants("#global")).toBeNull();
    expect(dmParticipants("a:b:c")).toBeNull();
    expect(dmParticipants(`a:b::${BOB}`)).toBeNull();
  });
});

describe("DM rooms", () => {
  it("are not readable by someone outside them", async () => {
    const be = backend();
    const res = await getMessages(get(`/v1/chat/messages?room=${DM}`), be.env, mallory, {});
    expect(res.status).toBe(404);
    expect(await res.text()).not.toContain("the secret");
  });

  it("refuse posts, presence and the online list from someone outside them", async () => {
    const be = backend();
    expect((await sendMessage(post("/v1/chat/send", { room: DM, content: "hi" }), be.env, mallory, {})).status).toBe(404);
    expect((await updatePresence(post("/v1/chat/presence", { room: DM }), be.env, mallory, {})).status).toBe(404);
    expect((await getOnlineUsers(get(`/v1/chat/online?room=${DM}`), be.env, mallory, {})).status).toBe(404);
    expect(be.tables.chat_messages).toHaveLength(1);
    expect(be.tables.chat_presence).toEqual([]);
  });

  it("work for both people in them", async () => {
    const be = backend();
    for (const who of [alice, bob]) {
      const res = await getMessages(get(`/v1/chat/messages?room=${DM}`), be.env, who, {});
      expect(res.status).toBe(200);
      expect(await res.text()).toContain("the secret");
    }
    expect((await sendMessage(post("/v1/chat/send", { room: DM, content: "reply" }), be.env, bob, {})).status).toBe(200);
  });
});

describe("other rooms", () => {
  it("let only active team members into a team room", async () => {
    const be = backend();
    expect((await getMessages(get("/v1/chat/messages?room=team-x"), be.env, alice, {})).status).toBe(200);
    expect((await getMessages(get("/v1/chat/messages?room=team-x"), be.env, mallory, {})).status).toBe(404);
    expect((await getMessages(get("/v1/chat/messages?room=team-x"), be.env, bob, {})).status).toBe(404);
  });

  it("leave #global open to everyone signed in", async () => {
    const be = backend();
    expect((await getMessages(get("/v1/chat/messages?room=global"), be.env, mallory, {})).status).toBe(200);
  });

  it("are checked the same way for the WebSocket route", async () => {
    const be = backend();
    const dm = { room_type: "dm", team_id: null, display_name: `alice:bob:${ALICE}:${BOB}` };
    expect(await canUseRoom(be.env, dm, MALLORY)).toBe(false);
    expect(await canUseRoom(be.env, dm, BOB)).toBe(true);
    expect(await canUseRoom(be.env, { room_type: "dm", team_id: null, display_name: "broken" }, ALICE)).toBe(false);
  });
});
