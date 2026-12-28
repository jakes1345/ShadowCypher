/**
 * Identity keys for zero-access encryption.
 *
 *   GET  /v1/auth/kdf?handle=        — public: password-stretching params for login
 *   GET  /v1/identity/lookup?handle= — public: a user's public key
 *   GET  /v1/identity/me             — authed: own key bundle (private keys locked)
 *   POST /v1/identity/me             — authed: store or update own key bundle
 *   POST /v1/identity/me/locked      — authed: own locked private key, on proof of the password (desktop)
 *
 * Keys are generated and unlocked only in the client (www/js/identity.js).
 * The server checks that what it stores is well-formed and still locked.
 */

import * as openpgp from "openpgp";
import type { Env } from "./index";
import { dbInsert, dbSelect, dbUpdate, lookupAuthUserByEmail } from "./supabase";
import { isReservedHandle } from "./reserved";
import { audit, clientHints } from "./audit";

interface AuthedUser { id: string; email: string; handle?: string }

interface KeyRow {
  user_id: string;
  handle: string;
  fingerprint: string;
  public_key: string;
  encrypted_private_key: string;
  recovery_private_key: string | null;
  updated_at: string;
}

const HANDLE_RE = /^[a-z0-9_]{2,32}$/;
const MAX_PUBLIC = 16_384;
const MAX_PRIVATE = 32_768;
const DOMAIN = "shadowcypher.site";

const json = (body: unknown, init: ResponseInit = {}, cors: HeadersInit = {}): Response =>
  new Response(JSON.stringify(body), {
    ...init,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store", ...cors, ...(init.headers || {}) },
  });

// API keys live on devices and agents, so on their own they must not hand out the
// locked private key (offline guessing) or install a new key (redirecting mail).
// Those calls also need the user's Supabase session; installing a key needs a
// sign-in from the last few minutes.
const FRESH_SIGN_IN_SECONDS = 15 * 60;

async function requireSession(req: Request, env: Env, user: AuthedUser, fresh: boolean, cors: HeadersInit): Promise<Response | null> {
  const token = req.headers.get("X-Session-Token");
  if (!token) return json({ error: "session_required" }, { status: 401 }, cors);
  const resp = await fetch(`${env.SUPABASE_URL}/auth/v1/user`, {
    headers: { apikey: env.SUPABASE_SERVICE_ROLE_KEY, Authorization: `Bearer ${token}` },
  });
  if (!resp.ok) return json({ error: "session_invalid" }, { status: 401 }, cors);
  const sessionUser = (await resp.json()) as { id?: string };
  if (sessionUser.id !== user.id) return json({ error: "session_mismatch" }, { status: 403 }, cors);
  if (fresh) {
    // The auth server has just validated this token, so its claims can be read as-is.
    // amr records when the user actually authenticated; iat moves on every refresh.
    let signedInAt = 0;
    try {
      const b64 = token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
      const claims = JSON.parse(atob(b64)) as { amr?: { timestamp?: number }[] };
      signedInAt = Math.max(0, ...(claims.amr ?? []).map((a) => a.timestamp ?? 0));
    } catch { /* treated as stale */ }
    if (Date.now() / 1000 - signedInAt > FRESH_SIGN_IN_SECONDS)
      return json({ error: "reauth_required" }, { status: 401 }, cors);
  }
  return null;
}

function handleParam(req: Request): string | null {
  const h = new URL(req.url).searchParams.get("handle")?.trim().toLowerCase().replace(/^@/, "") ?? "";
  return HANDLE_RE.test(h) ? h : null;
}

// Mirrors validateKdf in www/js/identity.js.
function sanitizeKdf(raw: unknown): Record<string, unknown> | null {
  const k = raw as { v?: unknown; alg?: unknown; m?: unknown; t?: unknown; p?: unknown; salt?: unknown } | null;
  if (!k || k.v !== 1 || k.alg !== "argon2id") return null;
  const int = (x: unknown, lo: number, hi: number) => Number.isInteger(x) && (x as number) >= lo && (x as number) <= hi;
  if (!int(k.m, 19456, 262144) || !int(k.t, 1, 10) || !int(k.p, 1, 4)) return null;
  if (typeof k.salt !== "string" || !/^[A-Za-z0-9+/]{22,88}={0,2}$/.test(k.salt)) return null;
  return { v: 1, alg: "argon2id", m: k.m, t: k.t, p: k.p, salt: k.salt };
}

export async function getKdfParams(req: Request, env: Env, cors: HeadersInit): Promise<Response> {
  const handle = handleParam(req);
  if (!handle) return json({ error: "invalid_handle" }, { status: 400 }, cors);
  let user;
  try {
    user = await lookupAuthUserByEmail(env, `${handle}@${DOMAIN}`);
  } catch {
    // Never answer "legacy" when we couldn't check: the client would send the raw password.
    return json({ error: "lookup_unavailable" }, { status: 503 }, cors);
  }
  // Unknown and not-yet-upgraded accounts look the same: v0 means "send the password as-is".
  const kdf = sanitizeKdf(user?.user_metadata?.kdf) ?? { v: 0 };
  // The reserved list is public (it is in the repo), so saying so reveals nothing about who exists.
  return json(isReservedHandle(handle) ? { ...kdf, reserved: true } : kdf, {}, cors);
}

export async function lookupIdentity(req: Request, env: Env, cors: HeadersInit): Promise<Response> {
  const handle = handleParam(req);
  if (!handle) return json({ error: "invalid_handle" }, { status: 400 }, cors);
  const rows = await dbSelect<KeyRow>(env, "user_keys", {
    select: "handle,fingerprint,public_key",
    filters: { handle: `eq.${handle}` },
    limit: 1,
  });
  if (!rows.length) return json({ error: "no_identity" }, { status: 404 }, cors);
  const { fingerprint, public_key } = rows[0];
  return json({ handle, fingerprint, public_key }, {}, cors);
}

export async function getMyIdentity(req: Request, env: Env, user: AuthedUser, cors: HeadersInit): Promise<Response> {
  const denied = await requireSession(req, env, user, false, cors);
  if (denied) return denied;
  const rows = await dbSelect<KeyRow>(env, "user_keys", {
    select: "fingerprint,public_key,encrypted_private_key,recovery_private_key,updated_at",
    filters: { user_id: `eq.${user.id}` },
    limit: 1,
  });
  if (!rows.length) return json({ error: "no_identity" }, { status: 404 }, cors);
  return json(rows[0], {}, cors);
}

/**
 * POST /v1/identity/me/locked  { login_secret }
 *
 * For apps that sign in with an API key and never get a Supabase session (the
 * desktop app signs in through the browser). They still need the user's locked
 * private key to unlock it on the device with the password.
 *
 * The API key alone must not hand it out: whoever stole an API key could then
 * guess passwords offline against Argon2id. So the app proves it knows the
 * password first. It derives the login secret on the device (www/js/identity.js,
 * shadowcypher-qt/src/crypto/IdentityKdf.cpp) and sends that, never the
 * password; the auth server checks it exactly as it does at sign-in, and the
 * session that check creates is revoked at once. Without the password, an API
 * key thief gets only online guesses, rate-limited here and by the auth server,
 * which is no more than anyone can already try at the sign-in page.
 *
 * The login secret does not unlock the key (that is the other HKDF output, the
 * kek, which never leaves the device). The recovery copy is not returned.
 *
 * → 200 { fingerprint, public_key, encrypted_private_key, updated_at }
 * → 401 { error: "wrong_password" }    the login secret was not accepted
 * → 404 { error: "no_identity" }       the account has no key yet
 */
const LOGIN_SECRET_RE = /^[A-Za-z0-9_-]{43}$/;

export async function getMyLockedKey(req: Request, env: Env, user: AuthedUser, cors: HeadersInit): Promise<Response> {
  let body: { login_secret?: unknown };
  try { body = (await req.json()) as { login_secret?: unknown }; } catch { return json({ error: "invalid_json" }, { status: 400 }, cors); }
  const secret = body?.login_secret;
  // Only a derived secret is accepted, never a plain password: v0 accounts upgrade on the web first.
  if (typeof secret !== "string" || !LOGIN_SECRET_RE.test(secret))
    return json({ error: "invalid_login_secret" }, { status: 400 }, cors);
  if (!user.email) return json({ error: "account_has_no_email" }, { status: 400 }, cors);

  let resp: Response;
  try {
    resp = await fetch(`${env.SUPABASE_URL}/auth/v1/token?grant_type=password`, {
      method: "POST",
      headers: { apikey: env.SUPABASE_SERVICE_ROLE_KEY, "Content-Type": "application/json" },
      body: JSON.stringify({ email: user.email, password: secret }),
    });
  } catch {
    return json({ error: "auth_unavailable" }, { status: 503 }, cors);
  }
  if (resp.status === 400 || resp.status === 401 || resp.status === 403 || resp.status === 422)
    return json({ error: "wrong_password" }, { status: 401 }, cors);
  if (!resp.ok) return json({ error: "auth_unavailable" }, { status: 503 }, cors);
  const session = (await resp.json().catch(() => ({}))) as { access_token?: string; user?: { id?: string } };
  // Revoke the session the check created: nothing here needs it.
  if (session.access_token) {
    await fetch(`${env.SUPABASE_URL}/auth/v1/logout?scope=local`, {
      method: "POST",
      headers: { apikey: env.SUPABASE_SERVICE_ROLE_KEY, Authorization: `Bearer ${session.access_token}` },
    }).catch(() => undefined);
  }
  if (session.user?.id !== user.id) return json({ error: "wrong_password" }, { status: 401 }, cors);

  const rows = await dbSelect<KeyRow>(env, "user_keys", {
    select: "fingerprint,public_key,encrypted_private_key,updated_at",
    filters: { user_id: `eq.${user.id}` },
    limit: 1,
  });
  if (!rows.length) return json({ error: "no_identity" }, { status: 404 }, cors);
  const { fingerprint, public_key, encrypted_private_key, updated_at } = rows[0];
  void audit(env, user.id, "identity_key_fetched", { ...clientHints(req), metadata: { fingerprint } });
  return json({ fingerprint, public_key, encrypted_private_key, updated_at }, {}, cors);
}

type Checked = { fingerprint: string; publicKey: string; locked: string; recovery?: string };

async function checkBundle(body: Record<string, unknown>, handle: string): Promise<Checked | string> {
  const { public_key, encrypted_private_key, recovery_private_key } = body;
  if (typeof public_key !== "string" || public_key.length > MAX_PUBLIC) return "invalid_public_key";
  if (typeof encrypted_private_key !== "string" || encrypted_private_key.length > MAX_PRIVATE) return "invalid_private_key";
  if (recovery_private_key !== undefined && (typeof recovery_private_key !== "string" || recovery_private_key.length > MAX_PRIVATE))
    return "invalid_recovery_key";

  let pub: openpgp.Key;
  try { pub = await openpgp.readKey({ armoredKey: public_key }); } catch { return "invalid_public_key"; }
  if (pub.isPrivate()) return "public_key_is_private";
  const fingerprint = pub.getFingerprint();
  if (!pub.getUserIDs().some((id) => id.toLowerCase().includes(`<${handle}@${DOMAIN}>`))) return "user_id_mismatch";

  const lockedCopies = [encrypted_private_key, ...(typeof recovery_private_key === "string" ? [recovery_private_key] : [])];
  for (const armored of lockedCopies) {
    let priv: openpgp.PrivateKey;
    try { priv = await openpgp.readPrivateKey({ armoredKey: armored }); } catch { return "invalid_private_key"; }
    if (priv.getFingerprint() !== fingerprint) return "fingerprint_mismatch";
    // A private key stored unlocked would defeat the whole design.
    if (priv.isDecrypted()) return "private_key_not_encrypted";
  }
  return {
    fingerprint,
    publicKey: public_key,
    locked: encrypted_private_key,
    recovery: typeof recovery_private_key === "string" ? recovery_private_key : undefined,
  };
}

export async function saveMyIdentity(req: Request, env: Env, user: AuthedUser, cors: HeadersInit): Promise<Response> {
  const handle = user.handle?.toLowerCase();
  if (!handle || !HANDLE_RE.test(handle)) return json({ error: "account_has_no_handle" }, { status: 400 }, cors);

  // Every write needs a recent sign-in. A "locked private key" can be forged from
  // the public key alone (the fingerprint covers only the public half), so an API
  // key by itself could otherwise overwrite both locked copies and brick the key.
  const denied = await requireSession(req, env, user, true, cors);
  if (denied) return denied;

  const raw = await req.text();
  if (raw.length > 2 * MAX_PRIVATE + MAX_PUBLIC + 1024) return json({ error: "payload_too_large" }, { status: 413 }, cors);
  let body: Record<string, unknown>;
  try { body = JSON.parse(raw) as Record<string, unknown>; } catch { return json({ error: "invalid_json" }, { status: 400 }, cors); }

  const checked = await checkBundle(body, handle);
  if (typeof checked === "string") return json({ error: checked }, { status: 400 }, cors);

  const existing = (await dbSelect<KeyRow>(env, "user_keys", {
    select: "fingerprint",
    filters: { user_id: `eq.${user.id}` },
    limit: 1,
  }))[0];
  const now = new Date().toISOString();

  if (!existing) {
    await dbInsert(env, "user_keys", {
      user_id: user.id,
      handle,
      fingerprint: checked.fingerprint,
      public_key: checked.publicKey,
      encrypted_private_key: checked.locked,
      recovery_private_key: checked.recovery ?? null,
    });
    void audit(env, user.id, "identity_created", { ...clientHints(req), metadata: { fingerprint: checked.fingerprint } });
    return json({ fingerprint: checked.fingerprint, created: true }, {}, cors);
  }

  if (existing.fingerprint === checked.fingerprint) {
    // Same key, re-locked (password change or new recovery phrase).
    const update: Record<string, unknown> = { encrypted_private_key: checked.locked, updated_at: now };
    if (checked.recovery) update.recovery_private_key = checked.recovery;
    await dbUpdate(env, "user_keys", { user_id: `eq.${user.id}` }, update);
    return json({ fingerprint: checked.fingerprint, created: false }, {}, cors);
  }

  // A different key makes anything encrypted to the old one unreadable; require intent.
  if (body.replace !== true) {
    return json({ error: "identity_exists", fingerprint: existing.fingerprint }, { status: 409 }, cors);
  }
  await dbUpdate(env, "user_keys", { user_id: `eq.${user.id}` }, {
    handle,
    fingerprint: checked.fingerprint,
    public_key: checked.publicKey,
    encrypted_private_key: checked.locked,
    recovery_private_key: checked.recovery ?? null,
    updated_at: now,
  });
  void audit(env, user.id, "identity_replaced", {
    ...clientHints(req),
    metadata: { old_fingerprint: existing.fingerprint, fingerprint: checked.fingerprint },
  });
  return json({ fingerprint: checked.fingerprint, created: true, replaced: true }, {}, cors);
}
