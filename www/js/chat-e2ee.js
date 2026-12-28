// End-to-end encrypted chat for DMs and team rooms. Runs only on this device.
//
// Each message is encrypted to the OpenPGP identity key of every member of
// the room (the sender included, so they can read their own history) and
// signed with the sender's key. The server stores {"v":2,"pgp":"<base64>"}
// and can read neither the text nor who it was meant for beyond the room.
//
// The server hands out the members' public keys, so a dishonest server could
// hand out its own. To notice that, each member's fingerprint is remembered
// on this device the first time it is seen (per signed-in account) and a
// change is reported before anything is sent. People can also compare
// fingerprints with each other out of band.
//
// Requires the vendored `openpgp` global.
(function (root) {
    'use strict';
    const DOMAIN = 'shadowcypher.site';
    const PIN_PREFIX = 'sc_chat_pins_v1:';

    function lib() {
        const l = root.openpgp;
        if (!l) throw new Error('openpgp library is not loaded');
        return l;
    }
    function b64encode(bytes) {
        let s = '';
        for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
        return btoa(s);
    }
    function b64decode(str) {
        const s = atob(str);
        const out = new Uint8Array(s.length);
        for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
        return out;
    }
    function storage() {
        try { return root.localStorage || null; } catch { return null; }
    }

    function isE2ee(content) {
        if (typeof content !== 'string' || !content.startsWith('{')) return false;
        try { const o = JSON.parse(content); return o && o.v === 2 && typeof o.pgp === 'string'; } catch { return false; }
    }

    // Fingerprints this device has seen for each user, for the signed-in account `me`.
    function loadPins(me) {
        const s = storage();
        if (!s || !me) return {};
        try { return JSON.parse(s.getItem(PIN_PREFIX + me) || '{}') || {}; } catch { return {}; }
    }
    function savePins(me, pins) {
        const s = storage();
        if (s && me) s.setItem(PIN_PREFIX + me, JSON.stringify(pins));
    }

    // Groups a fingerprint in fours so two people can read it to each other.
    function formatFingerprint(fp) {
        return String(fp || '').toUpperCase().replace(/[^0-9A-F]/g, '').match(/.{1,4}/g)?.join(' ') || '';
    }

    // Checks one member's key as the server sent it: it parses, it is a
    // public key, its fingerprint is the one the server stated, and its user
    // ID is that member's handle@shadowcypher.site.
    async function readMemberKey(member) {
        const openpgp = lib();
        const key = await openpgp.readKey({ armoredKey: member.public_key });
        if (key.isPrivate()) throw new Error('not a public key');
        const fp = key.getFingerprint();
        if (member.fingerprint && fp.toLowerCase() !== String(member.fingerprint).toLowerCase())
            throw new Error('fingerprint does not match the key');
        const want = `${member.handle}@${DOMAIN}`.toLowerCase();
        const emails = key.getUserIDs().map(u => (u.match(/<([^>]+)>/) || [])[1] || '').map(e => e.toLowerCase());
        if (member.handle && !emails.includes(want)) throw new Error(`key is not for @${member.handle}`);
        return { key, fingerprint: fp };
    }

    // Works out whether a room can be end-to-end encrypted right now.
    //   status 'ready'   — every member has a key that checks out and matches what this device saw before
    //   status 'missing' — someone has no key yet (messages can't be end-to-end encrypted)
    //   status 'changed' — someone's key differs from the one this device saw before
    //   status 'invalid' — a key the server sent doesn't check out
    //   status 'no_key'  — this device doesn't have the user's own private key unlocked
    async function prepareRoom(members, me, myPrivateKey) {
        if (!myPrivateKey) return { status: 'no_key', recipients: [], missing: [], changed: [], invalid: [] };
        const pins = loadPins(me);
        const recipients = [], missing = [], changed = [], invalid = [];
        const myFp = myPrivateKey.getFingerprint();
        for (const m of members) {
            const handle = m.handle || 'someone';
            if (!m.public_key) { missing.push(handle); continue; }
            let checked;
            try { checked = await readMemberKey(m); } catch (e) { invalid.push({ handle, reason: e.message }); continue; }
            if (m.user_id === me && checked.fingerprint !== myFp) {
                // The server's copy of my own key isn't the key I hold.
                invalid.push({ handle, reason: 'the server has a different key for you' });
                continue;
            }
            const pinned = pins[m.user_id];
            if (pinned && pinned !== checked.fingerprint)
                changed.push({ handle, user_id: m.user_id, previous: pinned, current: checked.fingerprint });
            recipients.push({ user_id: m.user_id, handle, fingerprint: checked.fingerprint, key: checked.key });
        }
        const status = invalid.length ? 'invalid' : missing.length ? 'missing' : changed.length ? 'changed' : 'ready';
        return { status, recipients, missing, changed, invalid };
    }

    // Remembers the fingerprints in `recipients` as the ones to expect from now on.
    function pinRecipients(me, recipients) {
        const pins = loadPins(me);
        for (const r of recipients) pins[r.user_id] = r.fingerprint;
        savePins(me, pins);
    }

    // Encrypts to every recipient and signs with the sender's key.
    async function encrypt(text, recipients, myPrivateKey) {
        const openpgp = lib();
        if (!recipients.length) throw new Error('no recipients');
        const message = await openpgp.createMessage({ text });
        const binary = await openpgp.encrypt({
            message,
            encryptionKeys: recipients.map(r => r.key),
            signingKeys: myPrivateKey,
            format: 'binary',
        });
        return JSON.stringify({ v: 2, pgp: b64encode(binary) });
    }

    // Decrypts with the user's own key. `verified` is true when the signature
    // checks out against the sender's key, false when it doesn't or is
    // missing, and null when the sender's key isn't known.
    async function decrypt(content, myPrivateKey, senderKey) {
        const openpgp = lib();
        const { pgp } = JSON.parse(content);
        const message = await openpgp.readMessage({ binaryMessage: b64decode(pgp) });
        const result = await openpgp.decrypt({
            message,
            decryptionKeys: myPrivateKey,
            verificationKeys: senderKey ? [senderKey] : [],
        });
        let verified = null;
        if (senderKey) {
            verified = false;
            if (result.signatures.length) {
                try { await result.signatures[0].verified; verified = true; } catch { verified = false; }
            }
        }
        return { text: String(result.data), verified };
    }

    root.ScChatE2ee = Object.freeze({
        isE2ee,
        prepareRoom,
        pinRecipients,
        encrypt,
        decrypt,
        readMemberKey,
        formatFingerprint,
    });
})(typeof window !== 'undefined' ? window : globalThis);
