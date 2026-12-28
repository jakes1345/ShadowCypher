// Runs the web app's own encryption code (www/js/identity.js, www/js/chat-e2ee.js
// and the vendored openpgp.js and hash-wasm) in headless Chromium, so the desktop
// app's tests can check that the two interoperate.
//
//   node web-interop.mjs fixtures <out.json>   writes what the web app produces
//   node web-interop.mjs check <in.json>       opens what the desktop app produced
//
// Needs Node and Playwright with Chromium. The page is served from 127.0.0.1 so
// WebCrypto is available, exactly as on shadowcypher.site.
import { createServer } from 'node:http';
import { readFile, writeFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const { chromium } = require('playwright');

const here = path.dirname(fileURLToPath(import.meta.url));
const www = path.resolve(here, '../../../www');

const PAGE = `<!doctype html><meta charset="utf-8">
<script src="/vendor/openpgp-6.3.2.min.js"></script>
<script src="/vendor/hash-wasm-argon2-4.12.0.umd.min.js"></script>
<script src="/js/identity.js"></script>
<script src="/js/chat-e2ee.js"></script>`;

async function withPage(fn) {
    const server = createServer(async (req, res) => {
        const url = new URL(req.url, 'http://127.0.0.1');
        if (url.pathname === '/') { res.setHeader('Content-Type', 'text/html'); res.end(PAGE); return; }
        const file = path.resolve(www, '.' + url.pathname);
        if (!file.startsWith(www + path.sep)) { res.statusCode = 403; res.end(); return; }
        try {
            const body = await readFile(file);
            res.setHeader('Content-Type', file.endsWith('.js') ? 'text/javascript' : 'application/octet-stream');
            res.end(body);
        } catch { res.statusCode = 404; res.end(); }
    });
    await new Promise(r => server.listen(0, '127.0.0.1', r));
    const browser = await chromium.launch();
    try {
        const page = await browser.newPage();
        const errors = [];
        page.on('pageerror', e => errors.push(String(e)));
        await page.goto(`http://127.0.0.1:${server.address().port}/`);
        await page.waitForFunction(() => window.ScIdentity && window.ScChatE2ee && window.openpgp && window.hashwasm);
        if (errors.length) throw new Error(errors.join('\n'));
        return await fn(page);
    } finally {
        await browser.close();
        server.close();
    }
}

// Everything the desktop app has to read, made by the web app's code.
async function makeFixtures(page) {
    return page.evaluate(async () => {
        const hex = b => Array.from(b, x => x.toString(16).padStart(2, '0')).join('');
        const b64 = b => btoa(String.fromCharCode(...b));
        const enc = new TextEncoder();

        // Raw Argon2id outputs (the step before HKDF), for a few parameter sets.
        const argon2 = [];
        for (const v of [
            { password: 'correct horse battery staple', salt: 'c2hhZG93Y3lwaGVyLXNhbHQ=', m: 19456, t: 2, p: 1 },
            { password: 'pässwörd – 🔐', salt: 'AAECAwQFBgcICQoLDA0ODw==', m: 65536, t: 3, p: 1 },
            { password: 'x', salt: 'MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3', m: 32768, t: 1, p: 4 },
        ]) {
            const out = await hashwasm.argon2id({
                password: enc.encode(v.password), salt: Uint8Array.from(atob(v.salt), c => c.charCodeAt(0)),
                parallelism: v.p, iterations: v.t, memorySize: v.m, hashLength: 32, outputType: 'binary',
            });
            argon2.push({ ...v, hex: hex(out) });
        }

        // Two accounts, made exactly as the web app makes them at sign-up.
        async function account(handle, password, salt) {
            const kdf = { ...ScIdentity.KDF_V1, salt };
            const secrets = await ScIdentity.deriveSecrets(password, kdf);
            const { privateKey, publicKey, fingerprint } = await ScIdentity.createIdentity(handle);
            const bundle = await ScIdentity.buildBundle(privateKey, secrets.kek, null);
            return {
                handle, user_id: 'u-' + handle, password, kdf, ...secrets, fingerprint,
                public_key: publicKey, encrypted_private_key: bundle.encrypted_private_key,
                keyVersion: privateKey.keyPacket.version, privateKey,
            };
        }
        const alice = await account('alice', 'Alice’s pässword 1', 'YWxpY2Utc2FsdC0xMjM0NQ==');
        const bob = await account('bob', 'bob password two', 'Ym9iLXNhbHQtc2l4dGVlbiE=');
        const members = [alice, bob].map(a => ({ user_id: a.user_id, handle: a.handle, fingerprint: a.fingerprint, public_key: a.public_key }));

        // Chat: Alice writes to the DM, as chatEncodeOutgoing does.
        const prep = await ScChatE2ee.prepareRoom(members, alice.user_id, alice.privateKey);
        if (prep.status !== 'ready') throw new Error('prepareRoom: ' + prep.status);
        const chatText = 'Hi Bob 👋\nline two — ünïcödé\r\nthird line   ';
        const chat = await ScChatE2ee.encrypt(chatText, prep.recipients, alice.privateKey);
        // And one from Bob, to check that it does not pass as Alice's.
        const prepBob = await ScChatE2ee.prepareRoom(members, bob.user_id, bob.privateKey);
        const chatFromBob = await ScChatE2ee.encrypt('from bob', prepBob.recipients, bob.privateKey);
        // What the web app itself shows for them, to compare the desktop's reading with.
        const webChat = await ScChatE2ee.decrypt(chat, bob.privateKey, alice.privateKey.toPublic());
        const webForged = await ScChatE2ee.decrypt(chatFromBob, alice.privateKey, alice.privateKey.toPublic());

        // Mail: sealed to Alice's key the way mail_crypto.ts (sealBody) does it.
        const mailBody = { v: 1, text: 'Plain part\nwith two lines ✉', html: '<p>Hello <b>Alice</b></p>' };
        const mail = await openpgp.encrypt({
            message: await openpgp.createMessage({ text: JSON.stringify(mailBody) }),
            encryptionKeys: await openpgp.readKey({ armoredKey: alice.public_key }),
            format: 'armored',
        });

        // Drive: a binary file sealed to Alice's key, as app-drive.js does it.
        const file = new Uint8Array(3000);
        for (let i = 0; i < file.length; i++) file[i] = (i * 31 + 7) & 0xff;
        const drive = await openpgp.encrypt({
            message: await openpgp.createMessage({ binary: file }),
            encryptionKeys: alice.privateKey.toPublic(),
            format: 'binary',
        });

        const strip = a => { const { privateKey, ...rest } = a; return rest; };
        return {
            generator: 'www/js/identity.js + www/js/chat-e2ee.js, openpgp.js ' + openpgp.config.versionString,
            argon2,
            alice: strip(alice), bob: strip(bob),
            chat: { from: 'alice', text: chatText, content: chat, web_text: webChat.text, web_verified: webChat.verified },
            chatFromBob: { from: 'bob', text: 'from bob', content: chatFromBob, web_verified_as_alice: webForged.verified },
            mail: { body_pgp: mail, opened: mailBody },
            drive: { pgp_b64: b64(drive), plain_b64: b64(file) },
        };
    });
}

// Opens, with the web app's code, what the desktop app wrote.
async function check(page, input) {
    return page.evaluate(async (input) => {
        const bin = s => Uint8Array.from(atob(s), c => c.charCodeAt(0));
        const results = {};
        const reader = input.reader; // the account that opens it, with its password
        const kdf = reader.kdf;
        const { kek } = await ScIdentity.deriveSecrets(reader.password, kdf);
        const key = await ScIdentity.unlockPrivateKey(reader.encrypted_private_key, kek);
        const sender = await openpgp.readKey({ armoredKey: input.sender_public_key });

        // The C++ chat envelope, through the web app's ScChatE2ee.decrypt.
        if (!ScChatE2ee.isE2ee(input.chat)) throw new Error('not a v2 envelope');
        results.chat = await ScChatE2ee.decrypt(input.chat, key, sender);

        // Room check, as the web app does it before sending: the C++ side's
        // view of the keys must be the web app's view too.
        results.prepare = (await ScChatE2ee.prepareRoom(input.members, reader.user_id, key)).status;

        // A Drive file sealed by C++, opened as app-drive.js opens it.
        if (input.drive_pgp_b64) {
            const message = await openpgp.readMessage({ binaryMessage: bin(input.drive_pgp_b64) });
            const { data } = await openpgp.decrypt({ message, decryptionKeys: key, format: 'binary' });
            results.drive_b64 = btoa(String.fromCharCode(...data));
        }
        return results;
    }, input);
}

const [mode, file] = process.argv.slice(2);
if (mode === 'fixtures' && file) {
    const fx = await withPage(makeFixtures);
    await writeFile(file, JSON.stringify(fx, null, 2) + '\n');
    console.log(`wrote ${file} (${fx.generator}; key version v${fx.alice.keyVersion})`);
} else if (mode === 'check' && file) {
    const input = JSON.parse(await readFile(file, 'utf8'));
    const r = await withPage(page => check(page, input));
    console.log(JSON.stringify(r));
    const failures = [];
    if (r.chat.text !== input.expect.chat_text) failures.push(`chat text: got ${JSON.stringify(r.chat.text)}`);
    if (r.chat.verified !== true) failures.push(`chat signature: verified=${r.chat.verified}`);
    if (r.prepare !== 'ready') failures.push(`prepareRoom: ${r.prepare}`);
    if (input.drive_pgp_b64 && r.drive_b64 !== input.expect.drive_b64) failures.push('drive bytes differ');
    if (failures.length) { console.error('FAIL\n' + failures.join('\n')); process.exit(1); }
    console.log('OK: the web app decrypted and verified what the desktop app produced');
} else {
    console.error('usage: node web-interop.mjs fixtures <out.json> | check <in.json>');
    process.exit(2);
}
