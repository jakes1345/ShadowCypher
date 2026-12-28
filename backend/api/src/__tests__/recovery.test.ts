import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import type { Env } from "../index";

const mocks = vi.hoisted(() => ({
  sendEmail: vi.fn(async () => true),
  rateLimit: vi.fn(async () => true),
}));
vi.mock("../emails", () => ({ sendRecoveryKitEmail: mocks.sendEmail }));
vi.mock("../ratelimit", () => ({ rateLimit: mocks.rateLimit }));

import { recoverAccount, sendRecoveryKit, hashRecoveryCode, normalizeRecoveryCode } from "../recovery";

const env = { SUPABASE_URL: "https://db.example", SUPABASE_SERVICE_ROLE_KEY: "svc" } as unknown as Env;
const cors = {};
const CODE = "abcd-ef01-2345";
const OTHER_CODE = "1111-2222-3333";

// A stand-in for the Supabase endpoints the recovery flow uses.
type User = { id: string; email: string; user_metadata: Record<string, unknown> };
let users: User[];
// public.recovery_codes: user id → unused code hashes.
let codeTable: Map<string, string[]>;
let fail: { generateLink?: boolean; verify?: boolean; consume?: boolean; lookup?: boolean; codes?: boolean };
let calls: { method: string; path: string; body: unknown }[];
let revoked: string[];
let sessionCount: number;
// When set, user lookups are held until this many have arrived, so concurrent
// requests all read the code list before any of them uses the code.
let lookupBarrier: { n: number; waiting: (() => void)[] } | null;

function fakeSupabase(input: RequestInfo | URL, init?: RequestInit): Promise<Response> {
  const url = new URL(typeof input === "string" ? input : input instanceof URL ? input.href : input.url);
  const method = init?.method ?? "GET";
  const body = init?.body ? JSON.parse(init.body as string) : undefined;
  calls.push({ method, path: url.pathname, body });
  const ok = (b: unknown) => Promise.resolve(new Response(JSON.stringify(b), { status: 200 }));
  const err = (s: number) => Promise.resolve(new Response(JSON.stringify({ msg: "nope" }), { status: s }));

  if (method === "GET" && url.pathname === "/auth/v1/admin/users") {
    if (fail.lookup) return err(503);
    const want = url.searchParams.get("filter") ?? "";
    const snapshot = JSON.stringify({ users: users.filter((u) => u.email.includes(want)) });
    const reply = () => new Response(snapshot, { status: 200 });
    const barrier = lookupBarrier;
    if (!barrier) return Promise.resolve(reply());
    return new Promise((resolve) => {
      barrier.waiting.push(() => resolve(reply()));
      if (barrier.waiting.length >= barrier.n) barrier.waiting.forEach((go) => go());
    });
  }
  if (method === "GET" && url.pathname.startsWith("/auth/v1/admin/users/")) {
    const u = users.find((x) => x.id === decodeURIComponent(url.pathname.split("/").pop()!));
    return u ? ok(u) : err(404);
  }
  if (method === "POST" && url.pathname === "/auth/v1/admin/generate_link") {
    if (fail.generateLink) return err(500);
    const u = users.find((x) => x.email === body.email);
    if (!u || body.type !== "recovery") return err(422);
    // GoTrue returns the user with the link fields at the top level.
    return ok({ ...u, action_link: "https://x/verify", hashed_token: `hash-${u.id}`, verification_type: "recovery" });
  }
  if (method === "POST" && url.pathname === "/auth/v1/verify") {
    if (fail.verify || body.type !== "recovery" || !String(body.token_hash).startsWith("hash-")) return err(403);
    sessionCount++;
    return ok({ access_token: `at-${sessionCount}`, refresh_token: `rt-${sessionCount}`, token_type: "bearer" });
  }
  if (url.pathname === "/rest/v1/recovery_codes") {
    const userId = (url.searchParams.get("user_id") ?? "").replace(/^eq\./, "");
    const list = codeTable.get(userId) ?? [];
    if (method === "GET") {
      if (fail.codes) return err(503);
      expect(url.searchParams.get("select")).toBe("code_hash");
      return ok(list.map((code_hash) => ({ code_hash })));
    }
    if (method === "DELETE") {
      if (fail.consume) return err(503);
      expect((init?.headers as Record<string, string>).Prefer).toBe("return=representation");
      const hash = (url.searchParams.get("code_hash") ?? "").replace(/^eq\./, "");
      if (!list.includes(hash)) return ok([]);
      codeTable.set(userId, list.filter((h) => h !== hash));
      return ok([{ user_id: userId, code_hash: hash }]);
    }
  }
  if (method === "POST" && url.pathname === "/auth/v1/logout") {
    revoked.push(String((init?.headers as Record<string, string>).Authorization).replace("Bearer ", ""));
    return Promise.resolve(new Response(null, { status: 204 }));
  }
  return err(404);
}

const recoverReq = (body: unknown) =>
  new Request("https://api.shadowcypher.site/v1/auth/recover", { method: "POST", body: JSON.stringify(body) });
const kitReq = (body: unknown) =>
  new Request("https://api.shadowcypher.site/v1/auth/send-recovery-kit", { method: "POST", body: JSON.stringify(body) });
const read = async (r: Response) => ({ status: r.status, body: (await r.json()) as Record<string, unknown> });
const codesOf = (id: string) => codeTable.get(id) ?? [];
const consumeCalls = () => calls.filter((c) => c.method === "DELETE" && c.path === "/rest/v1/recovery_codes");

beforeEach(async () => {
  users = [{
    id: "u-alice",
    email: "alice@shadowcypher.site",
    user_metadata: { handle: "alice", kdf: { v: 1 } },
  }];
  codeTable = new Map([["u-alice", [await hashRecoveryCode(CODE), await hashRecoveryCode(OTHER_CODE)]]]);
  fail = {};
  calls = [];
  revoked = [];
  sessionCount = 0;
  lookupBarrier = null;
  mocks.sendEmail.mockClear();
  mocks.rateLimit.mockClear();
  mocks.rateLimit.mockResolvedValue(true);
  vi.stubGlobal("fetch", vi.fn(fakeSupabase));
});
afterEach(() => vi.unstubAllGlobals());

describe("POST /v1/auth/recover", () => {
  it("returns a session from the real GoTrue routes and uses the code up once", async () => {
    const res = await read(await recoverAccount(recoverReq({ handle: "@Alice", code: CODE }), env, "1.1.1.1", cors));
    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({
      access_token: "at-1",
      refresh_token: "rt-1",
      remaining_codes: 1,
      encryption_key: "recovery_phrase_required",
    });
    expect(calls.find((c) => c.path === "/auth/v1/admin/generate_link")?.body)
      .toEqual({ type: "recovery", email: "alice@shadowcypher.site" });
    expect(calls.find((c) => c.path === "/auth/v1/verify")?.body)
      .toEqual({ type: "recovery", token_hash: "hash-u-alice" });
    expect(calls.some((c) => c.path.includes("generate-link"))).toBe(false);
    expect(consumeCalls()).toHaveLength(1);
    expect(codesOf("u-alice")).toEqual([await hashRecoveryCode(OTHER_CODE)]);
    expect(revoked).toEqual([]);
  });

  it("accepts a code typed in capitals or without dashes", async () => {
    expect(normalizeRecoveryCode(" ABCDEF012345 ")).toBe(CODE);
    const res = await recoverAccount(recoverReq({ handle: "alice", code: "ABCD EF01 2345" }), env, "ip", cors);
    expect(res.status).toBe(200);
  });

  it("reports no encryption key for an account without one", async () => {
    delete users[0].user_metadata.kdf;
    const res = await read(await recoverAccount(recoverReq({ handle: "alice", code: CODE }), env, "ip", cors));
    expect(res.body.encryption_key).toBe("none");
  });

  it.each([
    ["generate_link fails", { generateLink: true }],
    ["verify fails", { verify: true }],
  ])("keeps the code when %s", async (_name, f) => {
    fail = f;
    const res = await recoverAccount(recoverReq({ handle: "alice", code: CODE }), env, "ip", cors);
    expect(res.status).toBe(502);
    expect(consumeCalls()).toHaveLength(0);
    expect(codesOf("u-alice")).toHaveLength(2);
    // The code still works once Supabase is back.
    fail = {};
    expect((await recoverAccount(recoverReq({ handle: "alice", code: CODE }), env, "ip", cors)).status).toBe(200);
  });

  it("keeps the code and withholds the session when it can't be marked used", async () => {
    fail = { consume: true };
    const res = await read(await recoverAccount(recoverReq({ handle: "alice", code: CODE }), env, "ip", cors));
    expect(res.status).toBe(503);
    expect(res.body.access_token).toBeUndefined();
    expect(revoked).toEqual(["at-1"]);
    expect(codesOf("u-alice")).toHaveLength(2);
  });

  it("gives the same answer for an unknown handle and a wrong code", async () => {
    const wrongCode = await recoverAccount(recoverReq({ handle: "alice", code: "9999-9999-9999" }), env, "ip", cors);
    const noUser = await recoverAccount(recoverReq({ handle: "nobody", code: CODE }), env, "ip", cors);
    const badHandle = await recoverAccount(recoverReq({ handle: "no such!", code: CODE }), env, "ip", cors);
    const a = { status: wrongCode.status, body: await wrongCode.text() };
    expect(a).toEqual({ status: 401, body: JSON.stringify({ error: "invalid_handle_or_code" }) });
    expect({ status: noUser.status, body: await noUser.text() }).toEqual(a);
    expect({ status: badHandle.status, body: await badHandle.text() }).toEqual(a);
    expect(calls.some((c) => c.path === "/auth/v1/admin/generate_link")).toBe(false);
  });

  it("rejects a code that was already used", async () => {
    expect((await recoverAccount(recoverReq({ handle: "alice", code: CODE }), env, "ip", cors)).status).toBe(200);
    const again = await read(await recoverAccount(recoverReq({ handle: "alice", code: CODE }), env, "ip", cors));
    expect(again).toEqual({ status: 401, body: { error: "invalid_handle_or_code" } });
  });

  it("lets only one of two simultaneous requests with the same code through", async () => {
    // Both requests read the code list before either marks the code used.
    lookupBarrier = { n: 2, waiting: [] };
    const [r1, r2] = await Promise.all([
      recoverAccount(recoverReq({ handle: "alice", code: CODE }), env, "ip", cors),
      recoverAccount(recoverReq({ handle: "alice", code: CODE }), env, "ip", cors),
    ]);
    expect([r1.status, r2.status].sort()).toEqual([200, 401]);
    expect(revoked).toHaveLength(1);
    expect(codesOf("u-alice")).toHaveLength(1);
  });

  it("ignores codes in user metadata, where a signed-in user could plant them", async () => {
    codeTable.clear();
    users[0].user_metadata.recovery_codes = [await hashRecoveryCode(CODE)];
    const res = await read(await recoverAccount(recoverReq({ handle: "alice", code: CODE }), env, "ip", cors));
    expect(res).toEqual({ status: 401, body: { error: "invalid_handle_or_code" } });
    expect(calls.some((c) => c.path === "/auth/v1/admin/generate_link")).toBe(false);
  });

  it("reports an unreadable code table as unavailable, not as a wrong code", async () => {
    fail = { codes: true };
    expect((await recoverAccount(recoverReq({ handle: "alice", code: CODE }), env, "ip", cors)).status).toBe(503);
    expect(calls.some((c) => c.path === "/auth/v1/admin/generate_link")).toBe(false);
  });

  it("reports an auth outage as unavailable, not as a wrong code", async () => {
    fail = { lookup: true };
    expect((await recoverAccount(recoverReq({ handle: "alice", code: CODE }), env, "ip", cors)).status).toBe(503);
  });

  it("is rate limited per IP", async () => {
    mocks.rateLimit.mockResolvedValueOnce(false);
    expect((await recoverAccount(recoverReq({ handle: "alice", code: CODE }), env, "9.9.9.9", cors)).status).toBe(429);
    expect(mocks.rateLimit).toHaveBeenCalledWith(undefined, "recover:9.9.9.9", 5, 3_600_000);
    expect(codesOf("u-alice")).toHaveLength(2);
  });

  it("requires a handle and a code", async () => {
    expect((await recoverAccount(recoverReq({ handle: "alice" }), env, "ip", cors)).status).toBe(400);
  });
});

describe("POST /v1/auth/send-recovery-kit", () => {
  const alice = { id: "u-alice" };

  it("sends the account's own codes, with the handle from the account", async () => {
    const res = await read(await sendRecoveryKit(
      kitReq({ disposal_email: "throwaway@proton.me", codes: [CODE, OTHER_CODE], handle: "mallory" }),
      env, alice, "ip", cors));
    expect(res).toEqual({ status: 200, body: { sent: true } });
    expect(mocks.sendEmail).toHaveBeenCalledWith(env, "throwaway@proton.me", "alice", [CODE, OTHER_CODE]);
  });

  it("won't send text that isn't one of the account's codes", async () => {
    const forged = await sendRecoveryKit(
      kitReq({ disposal_email: "victim@example.com", codes: ["9999-9999-9999"] }), env, alice, "ip", cors);
    expect(forged.status).toBe(403);
    const spam = await sendRecoveryKit(
      kitReq({ disposal_email: "victim@example.com", codes: ["Buy cheap pills at example.com"] }), env, alice, "ip", cors);
    expect(spam.status).toBe(400);
    const mixed = await sendRecoveryKit(
      kitReq({ disposal_email: "victim@example.com", codes: [CODE, "9999-9999-9999"] }), env, alice, "ip", cors);
    expect(mixed.status).toBe(403);
    expect(mocks.sendEmail).not.toHaveBeenCalled();
  });

  it("won't send for an account with no codes", async () => {
    codeTable.set("u-alice", []);
    const res = await sendRecoveryKit(kitReq({ disposal_email: "a@b.co", codes: [CODE] }), env, alice, "ip", cors);
    expect(res.status).toBe(403);
    expect(mocks.sendEmail).not.toHaveBeenCalled();
  });

  it("checks the codes against the table, not the metadata", async () => {
    codeTable.clear();
    users[0].user_metadata.recovery_codes = [await hashRecoveryCode(CODE)];
    const res = await sendRecoveryKit(kitReq({ disposal_email: "a@b.co", codes: [CODE] }), env, alice, "ip", cors);
    expect(res.status).toBe(403);
    expect(mocks.sendEmail).not.toHaveBeenCalled();
  });

  it("is rate limited per IP and per user", async () => {
    await sendRecoveryKit(kitReq({ disposal_email: "a@b.co", codes: [CODE] }), env, alice, "5.5.5.5", cors);
    expect(mocks.rateLimit).toHaveBeenCalledWith(undefined, "recovery-kit:5.5.5.5", 3, 3_600_000);
    expect(mocks.rateLimit).toHaveBeenCalledWith(undefined, "recovery-kit-user:u-alice", 2, 86_400_000);
    mocks.rateLimit.mockResolvedValueOnce(true).mockResolvedValueOnce(false);
    const res = await sendRecoveryKit(kitReq({ disposal_email: "a@b.co", codes: [CODE] }), env, alice, "ip", cors);
    expect(res.status).toBe(429);
  });
});

describe("send-recovery-kit route", () => {
  it("rejects a request without an API key before sending anything", async () => {
    const { default: worker } = await import("../index");
    const req = new Request("https://api.shadowcypher.site/v1/auth/send-recovery-kit", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ disposal_email: "victim@example.com", codes: [CODE], handle: "alice" }),
    });
    const res = await worker.fetch(req, { ...env, ALLOWED_ORIGINS: "" } as Env);
    expect(res.status).toBe(401);
    expect(mocks.sendEmail).not.toHaveBeenCalled();
  });
});
