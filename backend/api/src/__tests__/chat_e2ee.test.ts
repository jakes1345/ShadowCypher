import { describe, it, expect, vi, afterEach } from "vitest";
import { fakeBackend, type Row } from "./helpers/fake_backend";
import { classifyContent, getRoomKeys, MAX_TEXT } from "../chat_e2ee";
import { sendMessage } from "../chat";

afterEach(() => vi.unstubAllGlobals());

const ALICE = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const BOB = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const CAROL = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const MALLORY = "dddddddd-dddd-4ddd-8ddd-dddddddddddd";
const TEAM = "11111111-1111-4111-8111-111111111111";

const user = (id: string, handle: string) => ({ id, email: `${handle}@shadowcypher.site`, handle });
const alice = user(ALICE, "alice");
const mallory = user(MALLORY, "mallory");

const e2ee = JSON.stringify({ v: 2, pgp: "wcBMA0xvc2VkIG1lc3NhZ2U=" });
const roomPw = JSON.stringify({ v: 1, ct: "Y2lwaGVy", nonce: "bm9uY2Vub25jZQ==" });
const key = (id: string, handle: string): Row => ({
  user_id: id, handle, fingerprint: `fp-${handle}`, public_key: `-----BEGIN PGP PUBLIC KEY BLOCK-----\n${handle}\n-----END PGP PUBLIC KEY BLOCK-----`,
});

function backend(extra: Record<string, Row[]> = {}) {
  const be = fakeBackend({
    tables: {
      chat_rooms: [
        { id: "r-dm", name: "dm-ab", display_name: `alice:bob:${ALICE}:${BOB}`, room_type: "dm", team_id: null },
        { id: "r-team", name: "team-x", display_name: "#team-x", room_type: "team", team_id: TEAM },
        { id: "r-global", name: "global", display_name: "#global", room_type: "global", team_id: null },
      ],
      chat_messages: [],
      chat_presence: [],
      team_members: [
        { team_id: TEAM, user_id: ALICE, status: "active" },
        { team_id: TEAM, user_id: CAROL, status: "active" },
        { team_id: TEAM, user_id: MALLORY, status: "left" },
      ],
      profiles: [
        { user_id: ALICE, handle: "alice" }, { user_id: BOB, handle: "bob" }, { user_id: CAROL, handle: "carol" },
      ],
      user_keys: [key(ALICE, "alice"), key(BOB, "bob")],
      ...extra,
    },
  });
  vi.stubGlobal("fetch", be.fetch);
  return be;
}

const get = (path: string) => new Request(`https://api.example${path}`);
const send = (room: string, content: unknown) =>
  new Request("https://api.example/v1/chat/send", { method: "POST", body: JSON.stringify({ room, content }) });

describe("classifyContent", () => {
  it("tells plain text, room-password envelopes and end-to-end envelopes apart", () => {
    expect(classifyContent("hello")).toEqual({ ok: true, kind: "plain", content: "hello" });
    expect(classifyContent(roomPw)).toMatchObject({ ok: true, kind: "room_password" });
    expect(classifyContent(e2ee)).toMatchObject({ ok: true, kind: "e2ee" });
  });

  it("treats a malformed or padded envelope as typed text", () => {
    expect(classifyContent(JSON.stringify({ v: 2, pgp: "not base64!" })).ok && classifyContent(JSON.stringify({ v: 2, pgp: "not base64!" }))).toMatchObject({ kind: "plain" });
    expect(classifyContent(JSON.stringify({ v: 2, pgp: "QUJD", extra: "smuggled" }))).toMatchObject({ kind: "plain" });
    expect(classifyContent('{"just":"typing json"}')).toMatchObject({ kind: "plain" });
  });

  it("refuses text over the limit instead of cutting it, but allows a large envelope", () => {
    expect(classifyContent("x".repeat(MAX_TEXT))).toMatchObject({ ok: true });
    expect(classifyContent("x".repeat(MAX_TEXT + 1))).toEqual({ ok: false, error: "message_too_long" });
    const big = JSON.stringify({ v: 2, pgp: "A".repeat(6000) });
    expect(classifyContent(big)).toMatchObject({ ok: true, kind: "e2ee", content: big });
  });

  it("refuses empty messages", () => {
    expect(classifyContent("   ")).toEqual({ ok: false, error: "content_required" });
    expect(classifyContent(undefined)).toEqual({ ok: false, error: "content_required" });
  });
});

describe("GET /v1/chat/keys", () => {
  it("gives both people's keys in a DM, and says encryption is required", async () => {
    const be = backend();
    const res = await getRoomKeys(get("/v1/chat/keys?room=dm-ab"), be.env, alice, {});
    const body = await res.json() as { encrypted: boolean; required: boolean; members: Array<{ handle: string; fingerprint: string }> };
    expect(res.status).toBe(200);
    expect(body).toMatchObject({ encrypted: true, required: true });
    expect(body.members.map((m) => [m.handle, m.fingerprint])).toEqual([["alice", "fp-alice"], ["bob", "fp-bob"]]);
  });

  it("lists active team members, marking one without a key, and doesn't require encryption then", async () => {
    const be = backend();
    const body = await (await getRoomKeys(get("/v1/chat/keys?room=team-x"), be.env, alice, {})).json() as {
      required: boolean; members: Array<{ handle: string; public_key: string | null }>;
    };
    expect(body.required).toBe(false);
    expect(body.members.map((m) => [m.handle, !!m.public_key])).toEqual([["alice", true], ["carol", false]]);
  });

  it("says an open room is not end-to-end encrypted", async () => {
    const be = backend();
    expect(await (await getRoomKeys(get("/v1/chat/keys?room=global"), be.env, alice, {})).json())
      .toEqual({ room: "global", encrypted: false });
  });

  it("answers 404 to someone outside the room", async () => {
    const be = backend();
    expect((await getRoomKeys(get("/v1/chat/keys?room=dm-ab"), be.env, mallory, {})).status).toBe(404);
    expect((await getRoomKeys(get("/v1/chat/keys?room=team-x"), be.env, mallory, {})).status).toBe(404);
  });
});

describe("sending", () => {
  it("refuses plain text in a DM where both people have keys, and stores nothing", async () => {
    const be = backend();
    const res = await sendMessage(send("dm-ab", "hello in the clear"), be.env, alice, {});
    expect(res.status).toBe(422);
    expect(await res.json()).toEqual({ error: "end_to_end_required" });
    const pw = await sendMessage(send("dm-ab", roomPw), be.env, alice, {});
    expect(pw.status).toBe(422);
    expect(be.tables.chat_messages).toEqual([]);
  });

  it("stores an end-to-end envelope there unchanged", async () => {
    const be = backend();
    expect((await sendMessage(send("dm-ab", e2ee), be.env, alice, {})).status).toBe(200);
    expect(be.tables.chat_messages.map((m) => m.content)).toEqual([e2ee]);
  });

  it("allows plain text in a DM where someone has no key yet", async () => {
    const be = backend({ user_keys: [key(ALICE, "alice")] });
    expect((await sendMessage(send("dm-ab", "hi bob"), be.env, alice, {})).status).toBe(200);
  });

  it("allows plain text and room-password envelopes in open rooms", async () => {
    const be = backend();
    expect((await sendMessage(send("global", "hi all"), be.env, alice, {})).status).toBe(200);
    expect((await sendMessage(send("global", roomPw), be.env, alice, {})).status).toBe(200);
  });

  it("refuses an over-long message with 413 instead of storing a cut copy", async () => {
    const be = backend();
    const res = await sendMessage(send("global", "x".repeat(MAX_TEXT + 1)), be.env, alice, {});
    expect(res.status).toBe(413);
    expect(be.tables.chat_messages).toEqual([]);
  });
});
