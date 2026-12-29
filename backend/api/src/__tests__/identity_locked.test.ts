import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import type { Env } from "../index";

// POST /v1/identity/me/locked: the desktop app's way to its own locked key.
// The API key alone must not be enough; the password-derived login secret is.

const db = vi.hoisted(() => ({ rows: [] as Record<string, unknown>[], audits: [] as string[] }));

vi.mock("../supabase", () => ({
  dbSelect: vi.fn(async (_env: unknown, _table: string, opts: { filters?: Record<string, string>; select?: string }) => {
    const [[col, cond]] = Object.entries(opts.filters ?? {});
    const want = cond.replace(/^eq\./, "");
    const cols = (opts.select ?? "").split(",");
    return db.rows.filter((r) => r[col] === want).map((r) => Object.fromEntries(cols.map((c) => [c, r[c]])));
  }),
  dbInsert: vi.fn(),
  dbUpdate: vi.fn(),
  lookupAuthUserByEmail: vi.fn(),
}));
vi.mock("../audit", () => ({
  audit: vi.fn(async (_env: unknown, _id: string, event: string) => { db.audits.push(event); }),
  clientHints: () => ({}),
}));

import { getMyLockedKey } from "../identity";

const env = { SUPABASE_URL: "https://auth.test", SUPABASE_SERVICE_ROLE_KEY: "service" } as Env;
const cors = {};
const alice = { id: "u-alice", email: "alice@shadowcypher.site", handle: "alice" };
const GOOD = "A".repeat(42) + "g"; // 43 base64url characters, like a real login secret
const row = {
  user_id: "u-alice",
  handle: "alice",
  fingerprint: "abcd",
  public_key: "PUBLIC",
  encrypted_private_key: "LOCKED",
  recovery_private_key: "RECOVERY",
  updated_at: "2026-01-01T00:00:00Z",
};

// A stand-in auth server: accepts GOOD for alice's email, records every call.
let calls: { url: string; init?: RequestInit }[] = [];
let authDown = false;
beforeEach(() => {
  db.rows.length = 0;
  db.audits.length = 0;
  calls = [];
  authDown = false;
  vi.stubGlobal("fetch", vi.fn(async (url: string, init?: RequestInit) => {
    calls.push({ url: String(url), init });
    if (String(url).includes("/auth/v1/logout")) return new Response(null, { status: 204 });
    if (!String(url).includes("/auth/v1/token?grant_type=password")) return new Response("unexpected", { status: 500 });
    if (authDown) return new Response("{}", { status: 502 });
    const { email, password } = JSON.parse(String(init?.body));
    if (email === "alice@shadowcypher.site" && password === GOOD)
      return new Response(JSON.stringify({ access_token: "tok-1", user: { id: "u-alice" } }));
    return new Response(JSON.stringify({ error: "invalid_grant" }), { status: 400 });
  }));
});
afterEach(() => vi.unstubAllGlobals());

const req = (body: unknown) =>
  new Request("https://api.shadowcypher.site/v1/identity/me/locked", { method: "POST", body: typeof body === "string" ? body : JSON.stringify(body) });
const read = async (r: Response) => ({ status: r.status, body: (await r.json()) as Record<string, unknown> });

describe("POST /v1/identity/me/locked", () => {
  it("returns the locked key, without the recovery copy, for the right login secret", async () => {
    db.rows.push(row);
    const res = await read(await getMyLockedKey(req({ login_secret: GOOD }), env, alice, cors));
    expect(res).toEqual({
      status: 200,
      body: { fingerprint: "abcd", public_key: "PUBLIC", encrypted_private_key: "LOCKED", updated_at: "2026-01-01T00:00:00Z" },
    });
    expect(db.audits).toEqual(["identity_key_fetched"]);
  });

  it("checks the secret against the account's own email, and revokes the session it made", async () => {
    db.rows.push(row);
    await getMyLockedKey(req({ login_secret: GOOD }), env, alice, cors);
    expect(calls[0].url).toBe("https://auth.test/auth/v1/token?grant_type=password");
    expect(JSON.parse(String(calls[0].init?.body))).toEqual({ email: "alice@shadowcypher.site", password: GOOD });
    expect(calls[1].url).toBe("https://auth.test/auth/v1/logout?scope=local");
    expect(new Headers(calls[1].init?.headers).get("Authorization")).toBe("Bearer tok-1");
  });

  it("refuses a wrong login secret and hands out nothing", async () => {
    db.rows.push(row);
    const res = await read(await getMyLockedKey(req({ login_secret: "B".repeat(43) }), env, alice, cors));
    expect(res).toEqual({ status: 401, body: { error: "wrong_password" } });
    expect(db.audits).toEqual([]);
  });

  it("refuses an API key with no login secret at all", async () => {
    db.rows.push(row);
    expect((await read(await getMyLockedKey(req({}), env, alice, cors))).body.error).toBe("invalid_login_secret");
    expect((await read(await getMyLockedKey(req("not json"), env, alice, cors))).body.error).toBe("invalid_json");
    expect(calls).toHaveLength(0);
  });

  it("only takes a derived secret, never a plain password", async () => {
    db.rows.push(row);
    for (const s of ["hunter2", "A".repeat(44), "A".repeat(42) + "=", "A".repeat(42) + "+"]) {
      expect((await getMyLockedKey(req({ login_secret: s }), env, alice, cors)).status).toBe(400);
    }
    expect(calls).toHaveLength(0);
  });

  it("refuses when the secret signs in a different account", async () => {
    db.rows.push(row);
    const mallory = { id: "u-mallory", email: "alice@shadowcypher.site" };
    expect((await read(await getMyLockedKey(req({ login_secret: GOOD }), env, mallory, cors))).status).toBe(401);
  });

  it("says when the account has no key yet", async () => {
    expect(await read(await getMyLockedKey(req({ login_secret: GOOD }), env, alice, cors)))
      .toEqual({ status: 404, body: { error: "no_identity" } });
  });

  it("fails closed when the auth server is down", async () => {
    db.rows.push(row);
    authDown = true;
    expect((await read(await getMyLockedKey(req({ login_secret: GOOD }), env, alice, cors))))
      .toEqual({ status: 503, body: { error: "auth_unavailable" } });
  });
});
