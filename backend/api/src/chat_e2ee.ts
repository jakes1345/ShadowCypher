/**
 * End-to-end encrypted chat: what the server checks.
 *
 * The server never sees chat keys. In a DM or a team room, the web app (and
 * the desktop app, shadowcypher-qt/src/crypto/ChatE2ee.h)
 * encrypts each message to every member's OpenPGP identity key (the same key
 * Shadow Mail uses, unlocked only on the user's device) and signs it with the
 * sender's key. The server stores and relays the result as an envelope:
 *
 *   {"v":2,"pgp":"<base64 OpenPGP message>"}
 *
 * Here the server only:
 *   - checks the shape of what it stores (classifyContent);
 *   - lists a room's members and their public keys (GET /v1/chat/keys);
 *   - refuses unencrypted messages in a DM or team room whose members all
 *     have keys (e2eeRequired), so a client that can't encrypt (an old
 *     cached web app or desktop build) can't quietly send plaintext there.
 *
 * #global and public rooms are open to anyone signed in, so end-to-end
 * encryption there would protect nothing; their messages are plain text, or
 * a {"v":1,...} envelope under a password the room's people share.
 */

import type { Env } from "./index";
import { dbSelect } from "./supabase";
import { canUseRoom, dmParticipants } from "./chat";

export const MAX_TEXT = 2000;
export const MAX_ENVELOPE = 16000;

const B64 = /^[A-Za-z0-9+/]+={0,2}$/;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export type ContentKind = "plain" | "room_password" | "e2ee";
export type Classified =
  | { ok: true; kind: ContentKind; content: string }
  | { ok: false; error: "content_required" | "message_too_long" };

function sameKeys(o: Record<string, unknown>, keys: string[]): boolean {
  const own = Object.keys(o);
  return own.length === keys.length && keys.every((k) => own.includes(k));
}

/**
 * What a message is, and whether it may be stored. Text over the limit is
 * refused, not cut: cutting an envelope makes it impossible to decrypt.
 */
export function classifyContent(raw: unknown): Classified {
  const content = typeof raw === "string" ? raw.trim() : "";
  if (!content) return { ok: false, error: "content_required" };

  if (content.startsWith("{") && content.length <= MAX_ENVELOPE) {
    let o: unknown = null;
    try { o = JSON.parse(content); } catch { /* typed text that starts with { */ }
    if (o && typeof o === "object" && !Array.isArray(o)) {
      const env = o as Record<string, unknown>;
      if (env.v === 2 && typeof env.pgp === "string" && B64.test(env.pgp) && sameKeys(env, ["v", "pgp"]))
        return { ok: true, kind: "e2ee", content };
      if (env.v === 1 && typeof env.ct === "string" && typeof env.nonce === "string"
          && B64.test(env.ct) && B64.test(env.nonce) && sameKeys(env, ["v", "ct", "nonce"]))
        return { ok: true, kind: "room_password", content };
    }
  }
  if (content.length > MAX_TEXT) return { ok: false, error: "message_too_long" };
  return { ok: true, kind: "plain", content };
}

export interface RoomForKeys {
  room_type: string;
  team_id: string | null;
  display_name: string;
}

/** The user ids of a DM's two people or a team room's active members; null for open rooms. */
export async function roomMemberIds(env: Env, room: RoomForKeys): Promise<string[] | null> {
  if (room.room_type === "dm") return dmParticipants(room.display_name) ?? [];
  if (room.room_type === "team") {
    if (!room.team_id) return [];
    const rows = await dbSelect<{ user_id: string | null }>(env, "team_members", {
      select: "user_id",
      filters: { team_id: `eq.${room.team_id}`, status: "eq.active" },
      limit: 100,
    });
    return [...new Set(rows.map((r) => r.user_id).filter((u): u is string => !!u))];
  }
  return null;
}

export interface MemberKey {
  user_id: string;
  handle: string | null;
  fingerprint: string | null;
  public_key: string | null;
}

/** Each member with their public key, or nulls for a member who has none yet. */
export async function roomKeys(env: Env, memberIds: string[]): Promise<MemberKey[]> {
  const ids = memberIds.filter((id) => UUID_RE.test(id));
  if (!ids.length) return [];
  const inList = `in.(${ids.join(",")})`;
  const [keys, profiles] = await Promise.all([
    dbSelect<{ user_id: string; handle: string; fingerprint: string; public_key: string }>(env, "user_keys", {
      select: "user_id,handle,fingerprint,public_key",
      filters: { user_id: inList },
      limit: 100,
    }),
    dbSelect<{ user_id: string; handle: string | null }>(env, "profiles", {
      select: "user_id,handle",
      filters: { user_id: inList },
      limit: 100,
    }),
  ]);
  const keyOf = new Map(keys.map((k) => [k.user_id, k]));
  const handleOf = new Map(profiles.map((p) => [p.user_id, p.handle]));
  return ids.map((id) => {
    const k = keyOf.get(id);
    return {
      user_id: id,
      handle: k?.handle ?? handleOf.get(id) ?? null,
      fingerprint: k?.fingerprint ?? null,
      public_key: k?.public_key ?? null,
    };
  });
}

/** True for a DM or team room in which every member has a key. */
export async function e2eeRequired(env: Env, room: RoomForKeys): Promise<boolean> {
  const ids = await roomMemberIds(env, room);
  if (!ids || !ids.length) return false;
  const keys = await roomKeys(env, ids);
  return keys.length === ids.length && keys.every((k) => !!k.public_key);
}

/**
 * Checks a message before it is stored: its shape, and that a room which
 * needs end-to-end encryption gets it. Returns an error code, or null.
 */
export async function checkOutgoing(
  env: Env,
  room: RoomForKeys,
  raw: unknown,
): Promise<{ error: string; status: number } | { content: string; kind: ContentKind }> {
  const c = classifyContent(raw);
  if (!c.ok) return { error: c.error, status: c.error === "message_too_long" ? 413 : 400 };
  if (c.kind !== "e2ee" && (await e2eeRequired(env, room)))
    return { error: "end_to_end_required", status: 422 };
  return { content: c.content, kind: c.kind };
}

interface AuthedUser { id: string }

function json(body: unknown, status: number, cors: HeadersInit): Response {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json", ...cors } });
}

/**
 * GET /v1/chat/keys?room=
 * → 200 { room, encrypted: false }                          an open room
 * → 200 { room, encrypted: true, required, members: [...] } a DM or team room
 * → 404 { error: "room_not_found" }                         no such room, or not yours
 *
 * The web app pins each member's fingerprint the first time it sees it and
 * warns if it changes, so a server that swapped a key would be noticed.
 */
export async function getRoomKeys(req: Request, env: Env, user: AuthedUser, cors: HeadersInit): Promise<Response> {
  const roomName = (new URL(req.url).searchParams.get("room") ?? "").slice(0, 64);
  if (!roomName) return json({ error: "room_required" }, 400, cors);
  const rows = await dbSelect<RoomForKeys & { name: string }>(env, "chat_rooms", {
    select: "name,display_name,room_type,team_id",
    filters: { name: `eq.${roomName}` },
    limit: 1,
  });
  const room = rows[0];
  if (!room || !(await canUseRoom(env, room, user.id))) return json({ error: "room_not_found" }, 404, cors);

  const ids = await roomMemberIds(env, room);
  if (ids === null) return json({ room: room.name, encrypted: false }, 200, cors);
  const members = await roomKeys(env, ids);
  const required = members.length > 0 && members.every((m) => !!m.public_key);
  return json({ room: room.name, encrypted: true, required, members }, 200, cors);
}
