/**
 * Account recovery with one-time recovery codes.
 *
 * At sign-up the web app makes 8 codes ("xxxx-xxxx-xxxx", 12 hex digits), shows
 * them once and stores only their SHA-256 hashes in the user's metadata
 * (`recovery_codes`). It can also ask us to email the codes to a throwaway
 * address once (`sendRecoveryKit`).
 *
 * POST /v1/auth/recover takes a handle and one code and, if they match, returns
 * a Supabase session so the web app can set a new password. It does not touch
 * the user's encryption key: for zero-access (kdf v1) accounts the OpenPGP key
 * can only be unlocked with the separate recovery phrase, and without it the
 * user gets a new key and loses access to anything encrypted to the old one.
 */

import type { Env } from "./index";
import { lookupAuthUserByEmail } from "./supabase";
import { sendRecoveryKitEmail } from "./emails";
import { rateLimit } from "./ratelimit";

const CODE_PATTERN = /^[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}$/;
const HANDLE_PATTERN = /^[a-z0-9_]{2,32}$/;
const MAX_CODES = 8;

// One answer for "no such handle" and "wrong code", so the endpoint can't be
// used to find out which handles exist.
const INVALID = { error: "invalid_handle_or_code" } as const;

function json(body: unknown, status: number, cors: HeadersInit): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Strict-Transport-Security": "max-age=31536000", ...cors },
  });
}

function adminHeaders(env: Env): Record<string, string> {
  return {
    apikey: env.SUPABASE_SERVICE_ROLE_KEY,
    Authorization: `Bearer ${env.SUPABASE_SERVICE_ROLE_KEY}`,
    "Content-Type": "application/json",
  };
}

/** Puts a code in the form the web app hashed it in: lowercase, dashes every 4 digits. */
export function normalizeRecoveryCode(raw: string): string {
  const compact = raw.trim().toLowerCase().replace(/[\s-]/g, "");
  if (/^[0-9a-f]{12}$/.test(compact)) return compact.replace(/(.{4})(?=.)/g, "$1-");
  return raw.trim().toLowerCase();
}

export async function hashRecoveryCode(code: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(code));
  return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

function storedHashes(meta: Record<string, unknown> | undefined): string[] {
  const list = meta?.recovery_codes;
  return Array.isArray(list) ? list.filter((h): h is string => typeof h === "string") : [];
}

/** Ends a session we issued but must not hand out. Best effort. */
async function revokeSession(env: Env, accessToken: string): Promise<void> {
  await fetch(`${env.SUPABASE_URL}/auth/v1/logout?scope=local`, {
    method: "POST",
    headers: { apikey: env.SUPABASE_SERVICE_ROLE_KEY, Authorization: `Bearer ${accessToken}` },
  }).catch(() => null);
}

/**
 * POST /v1/auth/recover  { handle, code }
 * → 200 { access_token, refresh_token, remaining_codes, encryption_key }
 * → 401 { error: "invalid_handle_or_code" }   unknown handle, wrong or used code
 * → 502/503                                    upstream failure; the code is NOT used up
 */
export async function recoverAccount(req: Request, env: Env, ip: string, cors: HeadersInit): Promise<Response> {
  if (!(await rateLimit(env.SHADOW_RL, `recover:${ip}`, 5, 3_600_000)))
    return json({ error: "rate_limited" }, 429, cors);

  const body = (await req.json().catch(() => null)) as { handle?: unknown; code?: unknown } | null;
  if (typeof body?.handle !== "string" || typeof body.code !== "string" || !body.handle.trim() || !body.code.trim())
    return json({ error: "handle_and_code_required" }, 400, cors);

  const handle = body.handle.trim().toLowerCase().replace(/^@/, "");
  const codeHash = await hashRecoveryCode(normalizeRecoveryCode(body.code));
  if (!HANDLE_PATTERN.test(handle)) return json(INVALID, 401, cors);

  let user;
  try {
    user = await lookupAuthUserByEmail(env, `${handle}@shadowcypher.site`);
  } catch {
    return json({ error: "recovery_unavailable" }, 503, cors);
  }
  const hashes = storedHashes(user?.user_metadata);
  if (!user?.email || !hashes.includes(codeHash)) return json(INVALID, 401, cors);

  // 1. Get a one-time recovery token for the user. generate_link sends no email.
  //    https://supabase.com/docs/reference/javascript/auth-admin-generatelink
  const linkResp = await fetch(`${env.SUPABASE_URL}/auth/v1/admin/generate_link`, {
    method: "POST",
    headers: adminHeaders(env),
    body: JSON.stringify({ type: "recovery", email: user.email }),
  }).catch(() => null);
  if (!linkResp?.ok) return json({ error: "recovery_failed" }, 502, cors);
  const link = (await linkResp.json().catch(() => null)) as
    | { hashed_token?: string; properties?: { hashed_token?: string } }
    | null;
  const tokenHash = link?.hashed_token ?? link?.properties?.hashed_token;
  if (!tokenHash) return json({ error: "recovery_failed" }, 502, cors);

  // 2. Exchange it for a session, the same call supabase-js verifyOtp({ token_hash, type }) makes.
  const verifyResp = await fetch(`${env.SUPABASE_URL}/auth/v1/verify`, {
    method: "POST",
    headers: adminHeaders(env),
    body: JSON.stringify({ type: "recovery", token_hash: tokenHash }),
  }).catch(() => null);
  if (!verifyResp?.ok) return json({ error: "recovery_failed" }, 502, cors);
  const session = (await verifyResp.json().catch(() => null)) as
    | { access_token?: string; refresh_token?: string }
    | null;
  if (!session?.access_token || !session.refresh_token) return json({ error: "recovery_failed" }, 502, cors);

  // 3. Only now use up the code, atomically (migration 0027). If another request
  //    used it first, or we can't record that it's used, don't hand out the session.
  const consumeResp = await fetch(`${env.SUPABASE_URL}/rest/v1/rpc/consume_recovery_code`, {
    method: "POST",
    headers: adminHeaders(env),
    body: JSON.stringify({ p_user_id: user.id, p_code_hash: codeHash }),
  }).catch(() => null);
  const consumed = consumeResp?.ok ? await consumeResp.json().catch(() => null) : null;
  if (consumed !== true) {
    await revokeSession(env, session.access_token);
    if (consumeResp?.ok) return json(INVALID, 401, cors);
    return json({ error: "recovery_unavailable" }, 503, cors);
  }

  const zeroAccess = Boolean(user.user_metadata?.kdf);
  return json(
    {
      access_token: session.access_token,
      refresh_token: session.refresh_token,
      remaining_codes: hashes.filter((h) => h !== codeHash).length,
      // A recovery code restores sign-in only. The encryption key needs the
      // recovery phrase; without it the user gets a new key.
      encryption_key: zeroAccess ? "recovery_phrase_required" : "none",
    },
    200,
    cors,
  );
}

/**
 * POST /v1/auth/send-recovery-kit  { disposal_email, codes }   (API key required)
 *
 * Emails the signed-in user's own recovery codes to an address they give once,
 * at sign-up. The address is not stored. To keep this from being a mail relay:
 * the caller must be signed in, every code must be one of that account's
 * current codes (checked against the stored hashes), the handle comes from the
 * account rather than the request, and sends are rate-limited per IP and per user.
 */
export async function sendRecoveryKit(
  req: Request,
  env: Env,
  user: { id: string },
  ip: string,
  cors: HeadersInit,
): Promise<Response> {
  if (!(await rateLimit(env.SHADOW_RL, `recovery-kit:${ip}`, 3, 3_600_000)))
    return json({ error: "rate_limited" }, 429, cors);
  if (!(await rateLimit(env.SHADOW_RL, `recovery-kit-user:${user.id}`, 2, 86_400_000)))
    return json({ error: "rate_limited" }, 429, cors);

  const body = (await req.json().catch(() => null)) as { disposal_email?: unknown; codes?: unknown } | null;
  const email = typeof body?.disposal_email === "string" ? body.disposal_email.trim() : "";
  const codes = Array.isArray(body?.codes) ? body.codes : [];
  if (
    !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length > 254 ||
    codes.length === 0 || codes.length > MAX_CODES ||
    !codes.every((c) => typeof c === "string" && CODE_PATTERN.test(c))
  ) {
    return json({ error: "invalid_request" }, 400, cors);
  }

  // Read the account fresh: the Neon fast path for API keys doesn't carry the hashes.
  const resp = await fetch(`${env.SUPABASE_URL}/auth/v1/admin/users/${encodeURIComponent(user.id)}`, {
    headers: adminHeaders(env),
  }).catch(() => null);
  if (!resp?.ok) return json({ error: "unavailable" }, 503, cors);
  const account = (await resp.json().catch(() => null)) as
    | { email?: string; user_metadata?: Record<string, unknown> }
    | null;
  const hashes = new Set(storedHashes(account?.user_metadata));
  const submitted = await Promise.all((codes as string[]).map(hashRecoveryCode));
  if (!hashes.size || !submitted.every((h) => hashes.has(h)))
    return json({ error: "codes_do_not_match_account" }, 403, cors);

  const metaHandle = account?.user_metadata?.handle;
  const handle = typeof metaHandle === "string" && metaHandle ? metaHandle : (account?.email ?? "").split("@")[0];
  const sent = await sendRecoveryKitEmail(env, email, handle, codes as string[]).catch(() => false);
  if (!sent) return json({ error: "send_failed" }, 502, cors);
  return json({ sent: true }, 200, cors);
}
