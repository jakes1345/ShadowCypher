        // Navigation (early, so onclick handlers work)
        const shutter=document.getElementById('pageShutter');
        const indicator=document.getElementById('navIndicator');
        function updateIndicator(el){if(!el)return;indicator.style.width=el.offsetWidth+'px';indicator.style.left=el.offsetLeft+'px';}
        async function navTo(pageId,el){
            const target=document.getElementById('page-'+pageId);
            if(!target||target.classList.contains('active'))return;
            shutter.classList.add('active');
            await new Promise(r=>setTimeout(r,500));
            document.querySelectorAll('.page').forEach(p=>p.classList.remove('active'));
            document.querySelectorAll('.nav-tab').forEach(t=>t.classList.remove('active'));
            target.classList.add('active');
            const navEl=el||document.getElementById('nav-'+pageId);
            if(navEl){navEl.classList.add('active');updateIndicator(navEl);}
            window.scrollTo({top:0});
            await new Promise(r=>setTimeout(r,100));
            shutter.classList.remove('active');
        }

        // THREE.JS Background — decorative only; without WebGL (or if the CDN
        // script is blocked) the rest of this script must still run.
        try {
        const scene = new THREE.Scene(), camera = new THREE.Camera();
        const renderer = new THREE.WebGLRenderer({canvas:document.getElementById('void-canvas'),alpha:true});
        const geo = new THREE.PlaneGeometry(2,2);
        const mat = new THREE.ShaderMaterial({
            uniforms:{time:{value:0},resolution:{value:new THREE.Vector2(window.innerWidth,window.innerHeight)}},
            vertexShader:`void main(){gl_Position=vec4(position,1.0);}`,
            fragmentShader:`
                precision highp float;
                uniform float time;
                uniform vec2 resolution;

                // Value noise + FBM for organic enterprise-grade ambient gradients
                float hash(vec2 p){p=fract(p*vec2(127.1,311.7));p+=dot(p,p+19.19);return fract(p.x*p.y);}
                float vnoise(vec2 p){
                    vec2 i=floor(p), f=fract(p);
                    float a=hash(i), b=hash(i+vec2(1,0)), c=hash(i+vec2(0,1)), d=hash(i+vec2(1,1));
                    vec2 u=f*f*(3.0-2.0*f);
                    return mix(mix(a,b,u.x), mix(c,d,u.x), u.y);
                }
                float fbm(vec2 p){
                    float v=0.0, a=0.5;
                    for(int k=0;k<5;k++){ v+=a*vnoise(p); p*=2.02; a*=0.5; }
                    return v;
                }

                void main(){
                    vec2 uv=gl_FragCoord.xy/resolution.xy;
                    float aspect=resolution.x/resolution.y;
                    vec2 p=uv*vec2(aspect,1.0);
                    float t=time*0.04;

                    // Deep navy base
                    vec3 col=vec3(0.012,0.012,0.028);

                    // L1: slow drifting purple nebula via 2-domain FBM (no orbits)
                    vec2 q=vec2(fbm(p*1.3+vec2(t,-t*0.6)), fbm(p*1.3+vec2(-t*0.7,t*0.5)));
                    float neb=fbm(p*2.0+q*1.8+vec2(t*0.3,0.0));
                    neb=smoothstep(0.35,0.95,neb);
                    col+=mix(vec3(0.0), vec3(0.42,0.18,0.78), neb)*0.55;

                    // L2: cool blue accent pocket, opposite-phase drift
                    float blue=fbm(p*1.6-q*1.2+vec2(-t*0.5,t*0.4));
                    blue=smoothstep(0.55,0.85,blue);
                    col+=vec3(0.18,0.22,0.55)*blue*0.22;

                    // L3: soft horizon glow band — diagonal, slow vertical breathe
                    float band=exp(-pow((uv.y-0.55-0.04*sin(time*0.05))*4.5,2.0));
                    col+=vec3(0.32,0.16,0.62)*band*0.18;

                    // L4: faint orthogonal grid that softly breathes (radar-feel, no harsh lines)
                    vec2 g=fract(uv*vec2(38.0,22.0))-0.5;
                    float gridLine=smoothstep(0.49,0.50,max(abs(g.x),abs(g.y)));
                    float breathe=0.5+0.5*sin(time*0.15);
                    col+=vec3(0.18,0.10,0.32)*(1.0-gridLine)*0.05*(0.6+0.4*breathe);

                    // L5: rare bokeh specks (lens dust feel) — sparse high-threshold hash
                    vec2 cellId=floor(p*60.0);
                    float spark=hash(cellId);
                    if(spark>0.992){
                        vec2 cf=fract(p*60.0)-0.5;
                        float pulse=0.5+0.5*sin(time*0.4+spark*30.0);
                        col+=vec3(0.55,0.35,0.95)*exp(-dot(cf,cf)*40.0)*0.35*pulse;
                    }

                    // Vignette to keep focus on content
                    vec2 vc=uv-0.5;
                    col*=1.0-dot(vc,vc)*0.55;

                    gl_FragColor=vec4(col, 0.42);
                }
            `
        });
        scene.add(new THREE.Mesh(geo,mat));
        function animate(t){mat.uniforms.time.value=t*0.001;renderer.render(scene,camera);requestAnimationFrame(animate);}
        animate(0);
        window.addEventListener('resize',()=>{mat.uniforms.resolution.value.set(window.innerWidth,window.innerHeight);renderer.setSize(window.innerWidth,window.innerHeight);});
        renderer.setSize(window.innerWidth,window.innerHeight);
        } catch (e) { console.warn('Background animation disabled:', e.message); }

        // ─── Native app mode (Capacitor) ──────────────────────────────────────
        // When running as an installed app, skip the marketing homepage and go
        // straight to the dashboard. Hide marketing-only nav items.
        const IS_NATIVE = !!(window.Capacitor?.isNativePlatform?.() ||
                             navigator.userAgent.includes('wv') && window.location.protocol !== 'https:' ||
                             window.matchMedia('(display-mode: standalone)').matches);

        // The marketing pages live at / now; the app only shows its own sections.
        document.addEventListener('DOMContentLoaded', () => {
            const hidden = ['nav-home', 'nav-arsenal', 'nav-ghost', 'nav-shadowos'];
            if (IS_NATIVE) hidden.push('nav-pricing');
            hidden.forEach(id => {
                const el = document.getElementById(id);
                if (el) el.style.display = 'none';
            });
            const requested = new URLSearchParams(location.search).get('nav');
            const start = requested && document.getElementById('page-' + requested) ? requested : 'guardian';
            navTo(start, document.getElementById('nav-' + start));
        });

        if (IS_NATIVE) {
            document.addEventListener('DOMContentLoaded', () => {

                // Wire Capacitor push notifications if available
                (async () => {
                    try {
                        const { PushNotifications } = window.Capacitor?.Plugins || {};
                        if (!PushNotifications) return;
                        const perm = await PushNotifications.requestPermissions();
                        if (perm.receive === 'granted') {
                            await PushNotifications.register();
                        }
                        PushNotifications.addListener('registration', ({ value }) => {
                            // Ship device token to backend for targeted pushes
                            callApi('/v1/notifications/preferences', {
                                method: 'POST',
                                body: JSON.stringify({ push_enabled: true, push_token: value }),
                            }).catch(() => {});
                        });
                        PushNotifications.addListener('pushNotificationReceived', n => {
                            // Foreground notification — show a toast
                            cliPrint(`🔔 ${n.title}: ${n.body}`, 'var(--accent-primary)');
                        });
                        PushNotifications.addListener('pushNotificationActionPerformed', ({ notification }) => {
                            // User tapped a background notification — deep-link to incidents
                            const data = notification?.data || {};
                            if (data.incident_id) navTo('guardian', document.getElementById('nav-guardian'));
                        });
                    } catch (e) { console.warn('[push]', e); }
                })();
            });
        }

        // Supabase Initialization
        let supabaseClient = null;
        try {
            const SUPABASE_URL = 'https://umruqwvyipylfslwwozj.supabase.co';
            const SUPABASE_ANON_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InVtcnVxd3Z5aXB5bGZzbHd3b3pqIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzcyNDY1NzYsImV4cCI6MjA5MjgyMjU3Nn0.KSjgi54wIOZ_6LSp6Bs_plmtyeOKpul8FXwQhHqwtm4';
            if (typeof supabase !== 'undefined') {
                supabaseClient = supabase.createClient(SUPABASE_URL, SUPABASE_ANON_KEY);
            }
        } catch (e) { console.error("Supabase Init Error:", e); }

        // Toast helper for auth + status messages
        function cliPrint(msg, color) {
            const log = document.getElementById('swarm-log');
            const line = document.createElement('div');
            line.style.color = color || 'var(--accent-primary)';
            line.style.fontSize = '0.75rem';
            line.style.fontFamily = 'var(--font-mono, monospace)';
            line.textContent = `> ${msg}`;
            if (log) {
                log.prepend(line);
                while (log.childElementCount > 12) log.removeChild(log.lastChild);
            }
        }

        function showToast(msg, type = 'info') {
            const container = document.getElementById('toast-container');
            if (!container) return;
            const palette = {
                success: ['rgba(0,200,100,0.12)', 'rgba(0,200,100,0.3)', '#00c864'],
                warning: ['rgba(255,184,77,0.12)', 'rgba(255,184,77,0.3)', '#ffb84d'],
                error:   ['rgba(255,59,107,0.12)', 'rgba(255,59,107,0.3)', '#ff3b6b'],
                info:    ['rgba(180,74,255,0.12)', 'rgba(180,74,255,0.3)', '#b44aff'],
            };
            const [bg, border, color] = palette[type] || palette.info;
            const el = document.createElement('div');
            el.style.cssText = `background:${bg};border:1px solid ${border};color:${color};padding:10px 14px;font-size:0.76rem;font-family:var(--font-mono,monospace);letter-spacing:0.5px;pointer-events:auto;cursor:pointer;word-break:break-word;opacity:1;transition:opacity 0.3s;`;
            el.textContent = msg;
            el.onclick = () => el.remove();
            container.appendChild(el);
            setTimeout(() => { el.style.opacity = '0'; setTimeout(() => el.remove(), 300); }, 4500);
        }

        // Generate cryptographically random per-user API key
        function generateApiKey() {
            const bytes = new Uint8Array(24);
            crypto.getRandomValues(bytes);
            const hex = Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('');
            return `sc_live_${hex}`;
        }

        // Ensure the signed-in user has an api_key in their metadata; mint one if missing.
        // Requires an active session (so it works post email-confirmation).
        async function ensureApiKey(user) {
            if (user?.user_metadata?.api_key) return user.user_metadata.api_key;
            if (!supabaseClient) return null;
            const { data: { session } } = await supabaseClient.auth.getSession();
            if (!session) return null;
            const apiKey = generateApiKey();
            const { error } = await supabaseClient.auth.updateUser({
                data: { ...(user.user_metadata || {}), api_key: apiKey, api_key_created_at: new Date().toISOString() }
            });
            if (error) { cliPrint(`Could not mint API key: ${error.message}`, 'var(--critical)'); return null; }
            return apiKey;
        }

        // ── Vault: PBKDF2 device key + AES-GCM session encryption ─────────────
        // Mirrors the Argon2id + AES-256-GCM pattern from shadowcypher/chat/auth.py
        // Browser SubtleCrypto doesn't support Argon2id natively; PBKDF2-SHA256
        // with 600k iterations is the standard browser equivalent.

        function getDeviceId() {
            let id = localStorage.getItem('sc_device_id');
            if (!id) { id = crypto.randomUUID(); localStorage.setItem('sc_device_id', id); }
            return id;
        }

        async function deriveDeviceKey(password) {
            const enc = new TextEncoder();
            const keyMat = await crypto.subtle.importKey('raw', enc.encode(password), 'PBKDF2', false, ['deriveBits']);
            const salt = enc.encode(getDeviceId());
            const bits = await crypto.subtle.deriveBits({ name: 'PBKDF2', hash: 'SHA-256', salt, iterations: 600000 }, keyMat, 256);
            return crypto.subtle.importKey('raw', bits, 'AES-GCM', false, ['encrypt', 'decrypt']);
        }

        async function vaultStore(password, token) {
            try {
                const key = await deriveDeviceKey(password);
                const iv = crypto.getRandomValues(new Uint8Array(12));
                const ct = await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, key, new TextEncoder().encode(token));
                localStorage.setItem('sc_vault', JSON.stringify({ iv: Array.from(iv), ct: Array.from(new Uint8Array(ct)) }));
            } catch { /* non-fatal — session still works, just not vault-locked */ }
        }

        async function vaultLoad(password) {
            try {
                const raw = localStorage.getItem('sc_vault');
                if (!raw) return null;
                const { iv, ct } = JSON.parse(raw);
                const key = await deriveDeviceKey(password);
                const plain = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: new Uint8Array(iv) }, key, new Uint8Array(ct));
                return new TextDecoder().decode(plain);
            } catch { return null; }
        }

        // ── Recovery codes ───────────────────────────────────────────────────────

        let _plainRecoveryCodes = [];
        let _plainRecoveryPhrase = '';

        function generateRecoveryCodes() {
            const codes = [];
            for (let i = 0; i < 8; i++) {
                const b = crypto.getRandomValues(new Uint8Array(6));
                codes.push(Array.from(b).map(x => x.toString(16).padStart(2, '0')).join('').replace(/(.{4})/g, '$1-').replace(/-$/, ''));
            }
            return codes;
        }

        async function hashRecoveryCode(code) {
            const buf = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(code));
            return Array.from(new Uint8Array(buf)).map(b => b.toString(16).padStart(2, '0')).join('');
        }

        function showRecoveryKit(codes, phrase = '') {
            _plainRecoveryCodes = codes;
            _plainRecoveryPhrase = phrase;
            const grid = document.getElementById('recovery-codes-grid');
            grid.innerHTML = codes.map(c =>
                `<div style="background:#0e0e1e; border:1px solid #222; padding:10px 14px; letter-spacing:2px; color:#fff;">${c}</div>`
            ).join('');
            document.getElementById('recovery-codes-block').style.display = codes.length ? 'block' : 'none';
            document.getElementById('recovery-phrase-block').style.display = phrase ? 'block' : 'none';
            document.getElementById('recovery-phrase-value').textContent = phrase;
            const modal = document.getElementById('recovery-kit-modal');
            modal.style.display = 'flex';
            const check = document.getElementById('recovery-confirm-check');
            const btn = document.getElementById('recovery-done-btn');
            check.checked = false;
            btn.disabled = true; btn.style.opacity = '0.4'; btn.style.cursor = 'not-allowed';
            check.onchange = () => {
                btn.disabled = !check.checked;
                btn.style.opacity = check.checked ? '1' : '0.4';
                btn.style.cursor = check.checked ? 'pointer' : 'not-allowed';
            };
        }

        function closeRecoveryKit() {
            document.getElementById('recovery-kit-modal').style.display = 'none';
            document.getElementById('recovery-phrase-value').textContent = '';
            _plainRecoveryCodes = [];
            _plainRecoveryPhrase = '';
        }

        function recoveryKitText() {
            const parts = [];
            if (_plainRecoveryCodes.length) parts.push('Account recovery codes (each works once):\n' + _plainRecoveryCodes.join('\n'));
            if (_plainRecoveryPhrase) parts.push('Encryption recovery phrase (unlocks your encryption key; we cannot reset it):\n' + _plainRecoveryPhrase);
            return parts.join('\n\n');
        }

        function copyRecoveryCodes() {
            navigator.clipboard.writeText(recoveryKitText()).then(() =>
                cliPrint('Recovery kit copied.', 'var(--success)')
            );
        }

        function downloadRecoveryCodes() {
            const blob = new Blob([
                'ShadowCypher Recovery Kit\n' +
                'Generated: ' + new Date().toISOString() + '\n\n' +
                'Keep this secret.\n\n' +
                recoveryKitText() + '\n'
            ], { type: 'text/plain' });
            const a = document.createElement('a'); a.href = URL.createObjectURL(blob);
            a.download = 'shadowcypher-recovery-kit.txt'; a.click();
        }

        // ── Identity keys (zero-access encryption) ──────────────────────────────
        // See js/identity.js. The unlocked private key lives in memory only.

        let _identityKey = null;

        // Login parameters for a handle: {v:0} = plain password, {v:1,...} = split.
        // null = this API doesn't support identity keys yet, so keep the old flow.
        async function fetchKdf(handle) {
            let resp;
            try {
                resp = await fetch(`${API_BASE}/v1/auth/kdf?handle=${encodeURIComponent(handle)}`);
            } catch {
                throw new Error("Can't reach ShadowCypher right now. Try again in a moment.");
            }
            if (resp.status === 404) return null;
            const data = await resp.json().catch(() => ({}));
            if (!resp.ok) throw new Error(resp.status === 503
                ? 'Sign-in is temporarily unavailable. Try again in a moment.'
                : (data.error || `HTTP ${resp.status}`));
            return data;
        }

        // The API key alone can't read the locked key or install a new one; the
        // signed-in session has to come along.
        async function identityApi(apiKey, method, body) {
            const { data: { session } } = await supabaseClient.auth.getSession();
            if (!session) throw new Error('sign in again to use your encryption key');
            const resp = await fetch(`${API_BASE}/v1/identity/me`, {
                method,
                headers: {
                    'Content-Type': 'application/json',
                    'Authorization': `Bearer ${apiKey}`,
                    'X-Session-Token': session.access_token,
                },
                body: body ? JSON.stringify(body) : undefined,
            });
            const data = await resp.json().catch(() => ({}));
            if (method === 'GET' && resp.status === 404 && data.error === 'no_identity') return null;
            if (!resp.ok) throw new Error(data.error || `HTTP ${resp.status}`);
            return data;
        }

        // Creates and uploads a new key; returns the recovery phrase to show the user.
        async function createAndStoreIdentity(apiKey, handle, kek, replace = false) {
            const { privateKey } = await ScIdentity.createIdentity(handle);
            const phrase = ScIdentity.newRecoveryPhrase();
            const bundle = await ScIdentity.buildBundle(privateKey, kek, phrase);
            await identityApi(apiKey, 'POST', replace ? { ...bundle, replace: true } : bundle);
            _identityKey = privateKey;
            return phrase;
        }

        // After a successful sign-in with the plain password (a v0 account): move the
        // account to the split password, so the server stops holding anything the raw
        // password can be recovered from, and give it an identity key. Every client
        // that sends a password is this web app (the desktop and Android apps sign in
        // through the browser), so nothing is locked out by the change.
        // Returns {kdf, secrets} on success, or null when the account stays on v0.
        async function upgradeToSplitPassword(handle, password, user) {
            const kdf = ScIdentity.newKdfParams();
            const secrets = await ScIdentity.deriveSecrets(password, kdf);
            const { error } = await supabaseClient.auth.updateUser({
                password: secrets.loginSecret,
                data: { ...(user.user_metadata || {}), kdf },
            });
            if (error) throw new Error(`could not upgrade sign-in: ${error.message}`);
            // The next sign-in reads kdf back from the API; if it didn't stick, the stored
            // password and the parameters disagree and the account would be locked out.
            const check = await fetchKdf(handle).catch(() => null);
            if (!check || check.v !== 1 || check.salt !== kdf.salt) {
                const rollback = await supabaseClient.auth.updateUser({ password });
                if (rollback.error) throw new Error(`sign-in upgrade failed half-way (${rollback.error.message}); reset your password from the sign-in page`);
                return null;
            }
            return { kdf, secrets };
        }

        // After a successful sign-in to a split-password account: unlock the identity
        // key or create one. Returns a new recovery phrase, if any.
        async function setUpIdentityAfterSignIn(handle, kdf, secrets, user) {
            if (kdf.v !== 1 || !secrets) return '';
            const apiKey = await ensureApiKey(user);
            if (!apiKey) throw new Error('no API key on this account');
            const mine = await identityApi(apiKey, 'GET');
            if (!mine) return createAndStoreIdentity(apiKey, handle, secrets.kek);
            try {
                _identityKey = await ScIdentity.unlockPrivateKey(mine.encrypted_private_key, secrets.kek);
            } catch {
                throw new Error('your encryption key could not be unlocked with this password');
            }
            return '';
        }

        // ── Auth ─────────────────────────────────────────────────────────────────

        async function handleAuth(mode) {
            if (!supabaseClient) { cliPrint("Auth offline — try again in a moment.", "var(--warning)"); return; }

            if (mode === 'login') {
                const rawHandle = document.getElementById('login-handle').value.trim().replace(/^@/, '');
                const password = document.getElementById('login-password').value;
                if (!rawHandle || !password) { showAuthBanner('Handle and password required.', 'error'); return; }
                const handle = rawHandle.toLowerCase();
                const email = `${handle}@shadowcypher.site`;
                try {
                    const kdf = await fetchKdf(handle);
                    let secrets = null;
                    if (kdf?.v === 1) {
                        showAuthBanner('Unlocking…', 'info');
                        secrets = await ScIdentity.deriveSecrets(password, kdf);
                    }
                    const result = await supabaseClient.auth.signInWithPassword({
                        email, password: secrets ? secrets.loginSecret : password,
                    });
                    if (result.error) throw result.error;
                    await vaultStore(password, result.data.session.access_token);
                    cliPrint(`Signed in as @${handle}`, 'var(--success)');
                    // onAuthStateChange picks up SIGNED_IN
                    if (kdf?.v === 1) {
                        setUpIdentityAfterSignIn(handle, kdf, secrets, result.data.user)
                            .then(phrase => { if (phrase) showRecoveryKit([], phrase); })
                            .catch(err => cliPrint(`Encryption key: ${err.message}`, 'var(--warning)'));
                    } else if (kdf?.v === 0) {
                        upgradeToSplitPassword(handle, password, result.data.user)
                            .then(up => up ? setUpIdentityAfterSignIn(handle, up.kdf, up.secrets, result.data.user) : '')
                            .then(phrase => {
                                if (phrase) {
                                    cliPrint('Your account now uses zero-access encryption. Save your recovery phrase.', 'var(--success)');
                                    showRecoveryKit([], phrase);
                                }
                            })
                            .catch(err => cliPrint(`Encryption upgrade: ${err.message}`, 'var(--warning)'));
                    }
                } catch (err) {
                    cliPrint(`Sign in failed: ${err.message}`, 'var(--critical)');
                    showAuthBanner(err.message || 'Sign in failed.', 'error');
                }
                return;
            }

            // Signup
            const rawHandle = document.getElementById('signup-handle').value.trim().replace(/^@/, '').toLowerCase();
            const password = document.getElementById('signup-password').value;
            const disposalEmail = document.getElementById('signup-disposal-email').value.trim();

            if (!rawHandle) { showAuthBanner('Handle is required.', 'error'); return; }
            if (!/^[a-z0-9_]{2,32}$/.test(rawHandle)) {
                showAuthBanner('Handle must be 2–32 characters: lowercase letters, numbers, underscores only.', 'error'); return;
            }
            if (!password || password.length < 10) { showAuthBanner('Password must be at least 10 characters.', 'error'); return; }

            const email = `${rawHandle}@shadowcypher.site`;
            const codes = generateRecoveryCodes();
            const codeHashes = await Promise.all(codes.map(hashRecoveryCode));

            try {
                // Only split the password if this API can hand the parameters back at login.
                const kdfInfo = await fetchKdf(rawHandle);
                if (kdfInfo && kdfInfo.reserved) {
                    showAuthBanner(`The handle @${rawHandle} is reserved. Choose a different one.`, 'error');
                    return;
                }
                const supportsIdentity = kdfInfo !== null;
                const kdf = supportsIdentity ? ScIdentity.newKdfParams() : null;
                const secrets = kdf ? await ScIdentity.deriveSecrets(password, kdf) : null;
                const apiKey = generateApiKey();

                const result = await supabaseClient.auth.signUp({
                    email,
                    password: secrets ? secrets.loginSecret : password,
                    options: {
                        data: {
                            handle: rawHandle,
                            // A database trigger moves these into an API-only table and strips them
                            // from the metadata, so they never reach the access token.
                            recovery_codes: codeHashes,
                            api_key: apiKey,
                            api_key_created_at: new Date().toISOString(),
                            ...(kdf ? { kdf } : {}),
                        }
                    }
                });
                if (result.error) throw result.error;

                let phrase = '';
                if (result.data.session) {
                    await vaultStore(password, result.data.session.access_token);
                    // Without a session (email confirmation on), the key is created at first sign-in.
                    if (secrets) {
                        phrase = await createAndStoreIdentity(apiKey, rawHandle, secrets.kek)
                            .catch(err => { cliPrint(`Encryption key: ${err.message}`, 'var(--warning)'); return ''; });
                    }
                }

                // Send recovery kit to disposal email if provided — backend discards the address after sending.
                // The API only sends this account's own codes, so it needs the new account's key.
                if (disposalEmail) {
                    callApi('/v1/auth/send-recovery-kit', {
                        method: 'POST',
                        headers: { Authorization: `Bearer ${apiKey}` },
                        body: JSON.stringify({ disposal_email: disposalEmail, codes }),
                    }).catch(() => null);
                }

                cliPrint(`Account created: @${rawHandle}`, 'var(--success)');
                showRecoveryKit(codes, phrase);

            } catch (err) {
                let msg = err.message || 'Signup failed.';
                if (msg.includes('already registered')) msg = `The handle @${rawHandle} is taken. Choose a different one.`;
                // The database refuses reserved names; Supabase reports that as a generic save error.
                if (msg.includes('Database error saving new user')) msg = `The handle @${rawHandle} isn't available. Choose a different one.`;
                cliPrint(`Signup: ${msg}`, 'var(--critical)');
                showAuthBanner(msg, 'error');
            }
        }

        async function handleRecovery() {
            if (!supabaseClient) { cliPrint('Auth offline.', 'var(--warning)'); return; }
            const rawHandle = document.getElementById('forgot-handle').value.trim().replace(/^@/, '').toLowerCase();
            const code = document.getElementById('forgot-code').value.trim().toLowerCase();
            if (!rawHandle || !code) { showAuthBanner('Handle and recovery code required.', 'error'); return; }
            try {
                const data = await callApi('/v1/auth/recover', {
                    method: 'POST',
                    body: JSON.stringify({ handle: rawHandle, code }),
                });
                const { access_token, refresh_token } = data;
                if (!access_token || !refresh_token) throw new Error('Recovery failed — no session returned.');
                await supabaseClient.auth.setSession({ access_token, refresh_token });
                toggleAuth('reset');
                showAuthBanner(data.encryption_key === 'recovery_phrase_required'
                    ? 'Recovery successful. Set a new password below, and enter your encryption recovery phrase to keep your encryption key.'
                    : 'Recovery successful. Set a new password below.', 'info');
            } catch (err) {
                cliPrint(`Recovery failed: ${err.message}`, 'var(--critical)');
                showAuthBanner(err.message, 'error');
            }
        }

        function showAuthBanner(msg, kind) {
            let banner = document.getElementById('auth-banner');
            if (!banner) {
                banner = document.createElement('div');
                banner.id = 'auth-banner';
                banner.style.cssText = 'margin-bottom:20px;padding:15px;border-radius:4px;font-size:0.85rem;';
                document.getElementById('account-auth')?.prepend(banner);
            }
            banner.style.background = kind === 'error' ? 'rgba(255,0,60,0.08)' : 'rgba(180,74,255,0.08)';
            banner.style.borderLeft = `3px solid ${kind === 'error' ? 'var(--accent-secondary)' : 'var(--accent-primary)'}`;
            banner.style.color = kind === 'error' ? 'var(--accent-secondary)' : '#ddd';
            banner.textContent = msg;
        }

        async function signOut() {
            _sessionApiKey = null;
            _identityKey = null;
            if (supabaseClient) await supabaseClient.auth.signOut();
            // onAuthStateChange will fire SIGNED_OUT and clean up the UI
            cliPrint('Signed out.', 'var(--warning)');
        }
        // Keep the old name pointing at the new function for the inline onclick handler
        const mockLogout = signOut;

        const API_BASE = window.SHADOWCYPHER_API || 'https://api.shadowcypher.site';
        let _sessionApiKey = null;

        async function callApi(path, opts = {}) {
            // timeoutMs is ours, not fetch's: most calls should fail fast, a few are slow by nature.
            const { timeoutMs = 10000, ...fetchOpts } = opts;
            const headers = { 'Content-Type': 'application/json', ...(fetchOpts.headers || {}) };
            if (_sessionApiKey) headers['Authorization'] = `Bearer ${_sessionApiKey}`;
            const controller = new AbortController();
            const timeoutId = setTimeout(() => controller.abort(), timeoutMs);
            try {
                const resp = await fetch(`${API_BASE}${path}`, { ...fetchOpts, headers, signal: controller.signal });
                clearTimeout(timeoutId);
                const data = await resp.json().catch(() => ({}));
                if (!resp.ok) {
                    const e = new Error(data.error || data.message || `HTTP ${resp.status}`);
                    if (typeof data.reason === 'string') e.reason = data.reason;
                    throw e;
                }
                return data;
            } catch (err) {
                clearTimeout(timeoutId);
                if (err.name === 'AbortError') throw new Error('Request timed out');
                throw err;
            }
        }

        async function updateUIForUser(user) {
            document.getElementById('account-auth').style.display = 'none';
            document.getElementById('account-dashboard').style.display = 'block';
            const signoutLink = document.getElementById('nav-signout');
            if (signoutLink) signoutLink.style.display = '';
            // Derive nick the same way the server does (email handle, sanitized)
            _myNick = user.email.split('@')[0].replace(/[^a-zA-Z0-9_-]/g, '').slice(0, 20) || 'user';
            _currentUserId = user.id || null;
            const name = user.user_metadata?.handle || user.email.split('@')[0];
            const h2 = document.querySelector('#account-dashboard h2');
            if (h2) h2.innerText = `Welcome, ${name}`;

            // Mint key if missing, then show it
            const apiKey = await ensureApiKey(user);
            const keyEl = document.getElementById('api-key');
            if (keyEl) {
                if (apiKey) {
                    _sessionApiKey = apiKey;
                    keyEl.innerText = apiKey.slice(0, 12) + '…' + apiKey.slice(-4);
                } else {
                    keyEl.innerText = 'no key — click "Mint key" →';
                    addMintKeyButton(user);
                }
            }

            // Call the real backend to verify the key round-trips and pull live plan/profile
            try {
                const me = await callApi('/v1/me');
                const effective = me.effective_plan || me.plan || 'community';
                cliPrint(`API verified · plan=${effective} · ${me.email}`, 'var(--success)');
                const planBadge = document.querySelector('#account-dashboard .status-badge');
                if (planBadge) {
                    let label = `Plan: ${effective.replace('_', ' ')}`;
                    if (me.in_trial) label += ` · trial: ${me.trial_days_remaining}d left`;
                    planBadge.innerHTML = `<div class="status-dot"></div>${escapeHtml(label)}`;
                }

                // Referral promo banner: show for free (community) users, hide for paid
                const promoBanner = document.getElementById('referral-promo-banner');
                if (promoBanner) {
                    promoBanner.style.display = (effective === 'community') ? 'flex' : 'none';
                }

                // Trial near-expiry nudge
                if (me.in_trial && me.trial_days_remaining <= 3) {
                    showApiBanner(`Your Pro trial ends in ${me.trial_days_remaining} day(s). Subscribe to keep alerts, multi-device monitoring, and history.`);
                }

                // If user has a paid subscription, show "Manage subscription" button
                if (me.plan && me.plan !== 'community') {
                    let btn = document.getElementById('manage-sub-btn');
                    if (!btn) {
                        btn = document.createElement('button');
                        btn.id = 'manage-sub-btn';
                        btn.className = 'btn-primary';
                        btn.style.cssText = 'margin-top:20px;font-size:0.7rem;padding:10px 20px;background:transparent;border:1px solid var(--accent-primary);color:var(--accent-primary);';
                        btn.textContent = 'Manage subscription';
                        btn.onclick = manageSubscription;
                        document.querySelector('#account-dashboard .status-badge')?.parentElement?.appendChild(btn);
                    }
                }
            } catch (err) {
                cliPrint(`API check failed: ${err.message}`, 'var(--warning)');
            }

            // Handle ?checkout=success returns from Stripe
            const params = new URLSearchParams(window.location.search);
            if (params.get('checkout') === 'success') {
                cliPrint('Subscription active. Welcome to Pro.', 'var(--success)');
                history.replaceState(null, '', window.location.pathname);
            } else if (params.get('checkout') === 'canceled') {
                cliPrint('Checkout canceled.', 'var(--warning)');
                history.replaceState(null, '', window.location.pathname);
            }
            // Deep-link: ?nav=<page> (mail, chat, pricing, account, … — push
            // notifications and the homepage's plan buttons use it). The
            // DOMContentLoaded handler above already opened the page; this
            // makes sure it is still showing after sign-in, then tidies the URL.
            const navParam = params.get('nav');
            if (navParam && document.getElementById('page-' + navParam)) {
                navTo(navParam, document.getElementById('nav-' + navParam));
                history.replaceState(null, '', window.location.pathname);
            }
            // Poll unread count when logged in
            mailPollUnread();

            // Hide the logged-out teaser once authenticated
            const previewTeaser = document.getElementById('guardian-preview-teaser');
            if (previewTeaser) previewTeaser.style.display = 'none';

            // Pull real Guardian data and start auto-refresh
            await refreshGuardian();
            if (window._guardianTimer) clearInterval(window._guardianTimer);
            window._guardianTimer = setInterval(refreshGuardian, 30000);

            // Load threat feed (CVE data — refreshes every 30 min)
            loadThreats().catch(() => {});
            if (window._threatTimer) clearInterval(window._threatTimer);
            window._threatTimer = setInterval(() => loadThreats().catch(() => {}), 30 * 60 * 1000);

            // Load CVE alerts matched against this user's devices (refreshes hourly)
            loadCveAlerts().catch(() => {});
            if (window._cveAlertTimer) clearInterval(window._cveAlertTimer);
            window._cveAlertTimer = setInterval(() => loadCveAlerts().catch(() => {}), 60 * 60 * 1000);

            // Load notification prefs + teams + AI usage + webhooks + stats + audit + mfa + referrals
            loadNotifPrefs().catch(() => {});
            loadTeams().catch(() => {});
            loadAiUsage().catch(() => {});
            loadWebhooks().catch(() => {});
            loadStats().catch(() => {});
            loadAudit().catch(() => {});
            loadMfa().catch(() => {});
            loadReferral().catch(() => {});
            // Attribute referral if user came from /r/<code>
            attributeReferralIfNeeded().catch(() => {});

            // First-time onboarding (only fires if localStorage flag absent)
            setTimeout(() => startOnboarding(), 600);
        }

        function addMintKeyButton(user) {
            if (document.getElementById('mint-key-btn')) return;
            const keyEl = document.getElementById('api-key');
            if (!keyEl?.parentElement) return;
            const btn = document.createElement('button');
            btn.id = 'mint-key-btn';
            btn.className = 'mono';
            btn.style.cssText = 'margin-left:10px;background:var(--accent-primary);color:#000;border:none;padding:5px 12px;font-size:0.65rem;cursor:pointer;font-weight:700;';
            btn.textContent = 'MINT KEY';
            btn.onclick = async () => {
                btn.disabled = true; btn.textContent = '...';
                const apiKey = await ensureApiKey(user);
                if (apiKey) {
                    _sessionApiKey = apiKey;
                    keyEl.innerText = apiKey.slice(0, 12) + '…' + apiKey.slice(-4);
                    btn.remove();
                    cliPrint('API key minted. Copy it now.', 'var(--success)');
                } else {
                    btn.disabled = false; btn.textContent = 'MINT KEY';
                }
            };
            keyEl.parentElement.appendChild(btn);
        }

        async function refreshGuardian() {
            // Signed out there is no key, so every call would fail. Returning to
            // the tab calls this whether or not anyone is signed in.
            if (!_sessionApiKey) return;
            const indicator = document.getElementById('guardian-refresh-indicator');
            if (indicator) indicator.style.opacity = '1';
            try {
                const [agentsResp, devicesResp, incidentsResp, scansResp] = await Promise.all([
                    callApi('/v1/agents'),
                    callApi('/v1/devices'),
                    callApi('/v1/incidents'),
                    callApi('/v1/scans/recent'),
                ]);
                renderAgents(agentsResp.agents || []);
                renderDevices(devicesResp.devices || []);
                renderIncidents(incidentsResp.incidents || []);
                renderScans(scansResp.scans || []);
                showApiBanner(null);
            } catch (err) {
                console.warn('[guardian] refresh failed', err.message);
                if (err.message.includes('plan_required')) {
                    showApiBanner('This feature requires a paid plan. <a data-on-click="navTo(\'pricing\', document.getElementById(\'nav-pricing\'))" style="color:var(--accent-primary);cursor:pointer;">See pricing →</a>');
                } else if (err.message.includes('db_select_failed') || err.message.includes('500')) {
                    showApiBanner('Backend tables missing — run the SQL migrations in Supabase.');
                } else if (err.message.includes('key_not_found')) {
                    showApiBanner('Your API key is invalid or revoked. Click MINT KEY to issue a new one.');
                } else {
                    showApiBanner(`Backend error: ${err.message}`);
                }
            } finally {
                if (indicator) indicator.style.opacity = '0';
            }
        }

        function renderAgents(agents) {
            const dot = document.getElementById('agent-status-dot');
            const label = document.getElementById('agent-status-label');
            const section = document.getElementById('guardian-agents-section');
            const install = document.getElementById('guardian-install');
            const list = document.getElementById('agents-list');
            if (!agents.length) {
                dot.style.background = '#555';
                label.textContent = 'No agent connected';
                install.style.display = 'block';
                section.style.display = 'none';
                return;
            }
            install.style.display = 'none';
            section.style.display = 'block';
            const anyOnline = agents.some(a => a.online);
            dot.style.background = anyOnline ? 'var(--success)' : 'var(--warning)';
            label.textContent = anyOnline
                ? `${agents.filter(a => a.online).length} agent${agents.filter(a=>a.online).length>1?'s':''} online`
                : 'Agent offline — last seen ' + new Date(agents[0].last_seen_at).toLocaleString();
            list.innerHTML = agents.map(a => {
                const since = a.last_seen_at ? new Date(a.last_seen_at).toLocaleString() : 'never';
                const paused = a.paused_by_plan === true;
                const statusColor = paused ? 'var(--warning)' : a.online ? 'var(--success)' : '#888';
                const status = paused ? '⏸ PAUSED: OVER THE PLAN AGENT LIMIT' : a.online ? '● ONLINE' : '○ OFFLINE';
                return `<div style="padding:12px 16px;background:rgba(180,74,255,0.04);border-left:3px solid ${statusColor};display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:8px;">
                    <div>
                        <strong style="color:#fff;font-family:var(--font-mono);font-size:0.85rem;">${escapeHtml(a.hostname)}</strong>
                        <span style="margin-left:10px;font-size:0.7rem;color:${statusColor};">${status}</span>${paused ? ' <a href="/app/?nav=pricing" style="margin-left:8px;font-size:0.7rem;color:var(--accent-primary);">Upgrade</a>' : ''}
                    </div>
                    <div style="font-size:0.72rem;color:#666;">${escapeHtml(a.os || '')} · v${escapeHtml(a.agent_version || '?')} · last seen ${escapeHtml(since)}</div>
                </div>`;
            }).join('');
        }

        function renderScans(scans) {
            const list = document.getElementById('scan-list');
            if (!list) return;
            if (!scans.length) { list.innerHTML = '<span style="color:#666;">No scans yet — install the Guardian agent to begin network history.</span>'; return; }

            const typeColor = { network:'var(--accent-primary)', router:'var(--warning)', dns:'var(--success)', firewall:'var(--success)', system:'var(--warning)', port:'#888', arp:'var(--critical)' };

            // Group by calendar day
            const byDay = {};
            scans.forEach(s => {
                const day = new Date(s.started_at).toLocaleDateString(undefined, { weekday:'short', month:'short', day:'numeric' });
                if (!byDay[day]) byDay[day] = [];
                byDay[day].push(s);
            });

            // Compute device count trend across all scans (chronological)
            const sorted = [...scans].sort((a,b) => new Date(a.started_at) - new Date(b.started_at));
            const trendMap = {};
            sorted.forEach((s, i) => {
                if (s.device_count == null) return;
                const prev = sorted.slice(0, i).reverse().find(x => x.device_count != null);
                if (!prev) { trendMap[s.id] = null; return; }
                trendMap[s.id] = s.device_count - prev.device_count;
            });

            list.innerHTML = Object.entries(byDay).map(([day, dayscans]) => {
                const rows = dayscans.map(s => {
                    const time = new Date(s.started_at).toLocaleTimeString([], {hour:'2-digit',minute:'2-digit'});
                    const c = typeColor[s.scan_type] || '#888';
                    const delta = trendMap[s.id];
                    let trendBadge = '';
                    if (s.device_count != null) {
                        if (delta > 0) trendBadge = `<span style="color:#ef4444;font-size:0.65rem;">+${delta} new</span>`;
                        else if (delta < 0) trendBadge = `<span style="color:#f97316;font-size:0.65rem;">${delta} dropped</span>`;
                    }
                    return `<div style="display:flex;align-items:center;gap:10px;padding:6px 0;border-bottom:1px solid rgba(255,255,255,0.04);">
                        <span style="color:#444;font-size:0.68rem;min-width:42px;">${escapeHtml(time)}</span>
                        <span style="font-family:var(--font-mono);font-size:0.68rem;color:${c};text-transform:uppercase;min-width:68px;">${escapeHtml(s.scan_type)}</span>
                        ${s.device_count != null ? `<span style="color:var(--text-secondary);font-size:0.72rem;">${s.device_count} devices</span>` : ''}
                        ${trendBadge}
                        ${s.duration_ms != null ? `<span style="color:#444;font-size:0.65rem;margin-left:auto;">${s.duration_ms}ms</span>` : ''}
                    </div>`;
                }).join('');
                return `<div style="margin-bottom:14px;">
                    <div style="font-size:0.68rem;color:#555;font-family:var(--font-mono);padding:4px 0;margin-bottom:2px;border-bottom:1px solid #1a1a1a;">${escapeHtml(day)} <span style="color:#333;">(${dayscans.length} scan${dayscans.length > 1 ? 's' : ''})</span></div>
                    ${rows}
                </div>`;
            }).join('');
        }

        function copyInstallCmd(step) {
            const el = document.getElementById(`install-cmd-${step}`);
            if (!el) return;
            navigator.clipboard.writeText(el.textContent).then(() => cliPrint(`Step ${step} command copied.`, 'var(--success)'));
        }

        function showApiBanner(msg) {
            let banner = document.getElementById('api-banner');
            if (!msg) { banner?.remove(); return; }
            if (!banner) {
                banner = document.createElement('div');
                banner.id = 'api-banner';
                banner.style.cssText = 'margin-bottom:20px;padding:15px;border-radius:4px;font-size:0.85rem;background:rgba(255,160,0,0.08);border-left:3px solid var(--warning);color:#ffb84d;';
                document.getElementById('account-dashboard')?.prepend(banner);
            }
            banner.textContent = msg;
        }

        let _deviceCache = [];

        function renderDevices(devices) {
            const list = document.getElementById('device-list');
            const count = document.getElementById('device-count');
            const stat = document.getElementById('stat-devices');
            if (!list) return;
            _deviceCache = devices;
            count.textContent = devices.length ? `(${devices.length})` : '';
            if (stat) stat.textContent = devices.length || '0';
            if (!devices.length) return;
            list.innerHTML = devices.map(d => {
                const ports = (d.open_ports || []).join(', ');
                const seen = new Date(d.last_seen_at).toLocaleString();
                const trustColor = d.trusted ? 'var(--success)' : 'var(--text-secondary)';
                const portBadge = ports ? `<span class="mono" style="font-size:0.62rem;color:#888;"> · ports: ${escapeHtml(ports)}</span>` : '';
                return `<div data-on-click="showDevice(this.dataset.arg)" data-arg="${escapeHtml(d.id)}" style="padding:12px 16px;background:rgba(180,74,255,0.04);border-left:3px solid var(--accent-primary);display:grid;grid-template-columns:1fr 1fr 1fr auto;gap:16px;align-items:center;font-size:0.8rem;cursor:pointer;border-radius:0 4px 4px 0;transition:background 0.1s;" data-on-mouseover="this.style.background='rgba(180,74,255,0.09)'" data-on-mouseout="this.style.background='rgba(180,74,255,0.04)'">
                    <div><strong style="color:#fff;">${escapeHtml(d.hostname || d.ip || d.mac)}</strong><br><span class="mono" style="font-size:0.65rem;color:${trustColor};">${escapeHtml(d.mac)}</span></div>
                    <div><span class="mono" style="color:var(--text-secondary);">${escapeHtml(d.ip || '')}</span></div>
                    <div><span style="color:var(--accent-primary);font-size:0.7rem;">${escapeHtml(d.device_type || 'unknown')}</span>${portBadge}</div>
                    <div style="font-size:0.65rem;color:#666;">${escapeHtml(seen)}</div>
                </div>`;
            }).join('');
        }

        function showDevice(id) {
            const d = _deviceCache.find(x => x.id === id);
            if (!d) return;
            const seen = new Date(d.last_seen_at).toLocaleString();
            const first = d.first_seen_at ? new Date(d.first_seen_at).toLocaleString() : '—';
            const ports = (d.open_ports || []);
            const portsHtml = ports.length
                ? ports.map(p => `<span style="font-family:var(--font-mono);font-size:0.75rem;padding:2px 8px;background:rgba(99,179,237,0.08);border:1px solid rgba(99,179,237,0.2);border-radius:3px;color:var(--accent-primary);">${escapeHtml(String(p))}</span>`).join('')
                : '<span style="color:#555;font-size:0.75rem;">No open ports detected</span>';

            // CVE alerts for this device
            const cves = window._cveAlertCache ? (window._cveAlertCache[id] || []) : [];
            const cvesHtml = cves.length
                ? cves.map(a => `<div style="display:flex;align-items:center;gap:10px;padding:5px 0;border-bottom:1px solid rgba(255,255,255,0.04);">
                    <span style="font-family:var(--font-mono);font-size:0.75rem;color:#ef4444;">${escapeHtml(a.cve_id)}</span>
                    <span style="color:#555;font-size:0.65rem;margin-left:auto;">${new Date(a.sent_at).toLocaleDateString()}</span>
                  </div>`).join('')
                : '<span style="color:#555;font-size:0.75rem;">No CVE matches</span>';

            // Incidents linked to this device
            const incs = _incidentCache.filter(i => i.device_id === id);
            const sevColor = { info: 'var(--success)', warning: 'var(--warning)', critical: 'var(--critical)' };
            const incsHtml = incs.length
                ? incs.slice(0, 20).map(inc => {
                    const c = sevColor[inc.severity] || '#aaa';
                    return `<div data-on-click="closeDeviceModal();showIncident(this.dataset.arg)" data-arg="${escapeHtml(inc.id)}" style="padding:7px 0;border-bottom:1px solid rgba(255,255,255,0.04);cursor:pointer;display:flex;align-items:center;gap:8px;">
                        <span style="font-size:0.65rem;color:${c};font-weight:700;text-transform:uppercase;">${escapeHtml(inc.severity)}</span>
                        <span style="font-size:0.78rem;color:var(--text-primary);">${escapeHtml(inc.title)}</span>
                        <span style="color:#555;font-size:0.65rem;margin-left:auto;">${new Date(inc.created_at).toLocaleDateString()}</span>
                    </div>`;
                  }).join('')
                : '<span style="color:#555;font-size:0.75rem;">No incidents linked to this device</span>';

            const trustBadge = d.trusted
                ? `<span style="font-size:0.65rem;padding:2px 8px;background:rgba(72,199,142,0.1);border:1px solid rgba(72,199,142,0.3);color:var(--success);border-radius:3px;">TRUSTED</span>`
                : `<span style="font-size:0.65rem;padding:2px 8px;background:rgba(255,255,255,0.04);border:1px solid #333;color:#555;border-radius:3px;">UNTRUSTED</span>`;

            document.getElementById('device-modal-body').innerHTML = `
                <div style="display:flex;align-items:center;gap:10px;margin-bottom:16px;flex-wrap:wrap;">
                    <span style="font-size:0.95rem;font-weight:700;color:#fff;">${escapeHtml(d.hostname || d.ip || d.mac)}</span>
                    ${trustBadge}
                    <span style="font-size:0.65rem;font-family:var(--font-mono);color:var(--accent-primary);padding:2px 8px;background:rgba(180,74,255,0.08);border:1px solid rgba(180,74,255,0.25);border-radius:3px;">${escapeHtml(d.device_type || 'unknown')}</span>
                </div>
                <div style="display:grid;grid-template-columns:1fr 1fr;gap:10px;margin-bottom:20px;font-size:0.78rem;">
                    <div><span style="color:#555;">MAC</span><br><span class="mono" style="color:var(--text-primary);">${escapeHtml(d.mac)}</span></div>
                    <div><span style="color:#555;">IP</span><br><span class="mono" style="color:var(--text-primary);">${escapeHtml(d.ip || '—')}</span></div>
                    <div><span style="color:#555;">Vendor</span><br><span style="color:var(--text-primary);">${escapeHtml(d.vendor || '—')}</span></div>
                    <div><span style="color:#555;">Last seen</span><br><span style="color:var(--text-primary);">${escapeHtml(seen)}</span></div>
                    <div><span style="color:#555;">First seen</span><br><span style="color:var(--text-primary);">${escapeHtml(first)}</span></div>
                </div>
                <div style="margin-bottom:20px;">
                    <div style="font-family:var(--font-mono);font-size:0.65rem;color:var(--text-secondary);margin-bottom:8px;">// OPEN_PORTS</div>
                    <div style="display:flex;flex-wrap:wrap;gap:6px;">${portsHtml}</div>
                </div>
                <div style="margin-bottom:20px;">
                    <div style="font-family:var(--font-mono);font-size:0.65rem;color:#ef4444;margin-bottom:8px;">// CVE_MATCHES (${cves.length})</div>
                    ${cvesHtml}
                </div>
                <div>
                    <div style="font-family:var(--font-mono);font-size:0.65rem;color:var(--warning);margin-bottom:8px;">// LINKED_INCIDENTS (${incs.length})</div>
                    ${incsHtml}
                </div>
            `;
            document.getElementById('device-modal').style.display = 'flex';
        }

        function closeDeviceModal() {
            document.getElementById('device-modal').style.display = 'none';
        }

        document.addEventListener('DOMContentLoaded', () => {
            const dm = document.getElementById('device-modal');
            if (dm) dm.addEventListener('click', function(e) { if (e.target === this) closeDeviceModal(); });
        });

        function renderIncidents(incidents) {
            const list = document.getElementById('incident-list');
            const count = document.getElementById('incident-count');
            const stat = document.getElementById('stat-incidents');
            const scanStat = document.getElementById('stat-last-scan');
            if (!list) return;
            _incidentCache = incidents;
            const open = incidents.filter(i => !i.acknowledged);
            count.textContent = incidents.length ? `(${open.length} open / ${incidents.length} total)` : '';
            if (stat) stat.textContent = open.length || '0';
            if (scanStat && incidents[0]) scanStat.textContent = new Date(incidents[0].created_at).toLocaleTimeString();
            if (!incidents.length) {
                list.innerHTML = '<span style="color:#666;">No incidents yet — install the Guardian agent to start receiving real alerts.</span>';
                return;
            }
            const sevColor = { info: 'var(--success)', warning: 'var(--warning)', critical: 'var(--critical)' };
            list.innerHTML = incidents.slice(0, 50).map(inc => {
                const ts = new Date(inc.created_at).toLocaleString();
                const c = sevColor[inc.severity] || 'var(--text-secondary)';
                const ack = inc.acknowledged
                    ? `<span style="color:#555;font-size:0.65rem;">acked</span>`
                    : `<span data-on-click="event.stopPropagation();ackIncident(this.dataset.arg)" data-arg="${escapeHtml(inc.id)}" style="color:var(--accent-primary);cursor:pointer;font-size:0.65rem;">ack</span>`;
                const hasDot = !inc.acknowledged ? `<span style="display:inline-block;width:6px;height:6px;border-radius:50%;background:${c};margin-right:6px;vertical-align:middle;"></span>` : '';
                const hasDetail = inc.detail || (inc.data && Object.keys(inc.data).length) ? `<span style="color:#444;font-size:0.6rem;margin-left:6px;">▸ details</span>` : '';
                return `<div data-on-click="showIncident(this.dataset.arg)" data-arg="${escapeHtml(inc.id)}" style="padding:8px 10px;border-bottom:1px solid rgba(255,255,255,0.05);cursor:pointer;border-radius:4px;transition:background 0.1s;" data-on-mouseover="this.style.background='rgba(255,255,255,0.03)'" data-on-mouseout="this.style.background='transparent'">
                    ${hasDot}<span style="color:#555;font-size:0.72rem;">${escapeHtml(ts)}</span>
                    &nbsp;<span style="color:${c};text-transform:uppercase;font-weight:700;font-size:0.75rem;">${escapeHtml(inc.severity)}</span>
                    &nbsp;<span style="color:var(--text-primary);">${escapeHtml(inc.title)}</span>
                    <span style="float:right;">${ack}${hasDetail}</span>
                </div>`;
            }).join('');
        }

        // ── CVE Alerts (matched against user's devices) ──────────────────
        async function loadCveAlerts() {
            const list = document.getElementById('cve-alert-list');
            const countEl = document.getElementById('cve-alert-count');
            if (!list) return;
            try {
                const data = await callApi('/v1/cve-alerts');
                const alerts = data.alerts || [];
                if (countEl) countEl.textContent = alerts.length ? `${alerts.length} total` : '';
                if (!alerts.length) {
                    list.innerHTML = '<span style="color:#666;">No CVE matches yet — the agent checks hourly.</span>';
                    return;
                }
                // Group by device (also store globally for device detail modal)
                const byDevice = {};
                for (const a of alerts) {
                    if (!byDevice[a.device_id]) byDevice[a.device_id] = [];
                    byDevice[a.device_id].push(a);
                }
                window._cveAlertCache = byDevice;
                list.innerHTML = Object.entries(byDevice).map(([deviceId, devAlerts]) => {
                    const deviceName = devAlerts[0]?.device_name || deviceId.slice(0, 8);
                    const rows = devAlerts.map(a => {
                        const ts = new Date(a.sent_at).toLocaleDateString();
                        return `<div style="padding:5px 0;border-bottom:1px solid rgba(255,255,255,0.04);display:flex;gap:10px;align-items:center;">
                            <span style="font-family:var(--font-mono);font-size:0.72rem;color:#ef4444;">${escapeHtml(a.cve_id)}</span>
                            <span style="color:#555;font-size:0.65rem;margin-left:auto;">${escapeHtml(ts)}</span>
                        </div>`;
                    }).join('');
                    const devObj = _deviceCache.find(x => x.id === deviceId);
                    const devLabel = devObj ? escapeHtml(devObj.hostname || devObj.ip || devObj.mac) : escapeHtml(deviceId.slice(0, 8));
                    const clickAttr = devObj ? `data-on-click="showDevice(this.dataset.arg)" data-arg="${escapeHtml(deviceId)}" style="cursor:pointer;"` : '';
                    return `<div ${clickAttr} style="margin-bottom:12px;background:rgba(239,68,68,0.04);border:1px solid rgba(239,68,68,0.12);border-radius:6px;padding:10px 12px;transition:background 0.1s;" data-on-mouseover="this.style.background='rgba(239,68,68,0.08)'" data-on-mouseout="this.style.background='rgba(239,68,68,0.04)'">
                        <div style="font-size:0.72rem;color:var(--text-secondary);margin-bottom:6px;font-family:var(--font-mono);">
                            <span style="color:#ef4444;">⚠</span> ${devLabel}
                            <span style="color:#555;margin-left:6px;">${devAlerts.length} CVE${devAlerts.length > 1 ? 's' : ''}</span>
                        </div>
                        ${rows}
                    </div>`;
                }).join('');
            } catch (e) {
                list.innerHTML = `<span style="color:#666;">Could not load CVE alerts.</span>`;
            }
        }

        // ── Threat Feed (CVE from NVD) ────────────────────────────────────
        const SEV_STYLE = {
            CRITICAL: 'color:#ef4444;background:rgba(239,68,68,0.08);border-color:rgba(239,68,68,0.25)',
            HIGH:     'color:#f97316;background:rgba(249,115,22,0.08);border-color:rgba(249,115,22,0.25)',
            MEDIUM:   'color:#eab308;background:rgba(234,179,8,0.08);border-color:rgba(234,179,8,0.25)',
            LOW:      'color:#22c55e;background:rgba(34,197,94,0.08);border-color:rgba(34,197,94,0.25)',
            NONE:     'color:#555;background:rgba(255,255,255,0.02);border-color:#333',
        };

        async function loadThreats() {
            const feed = document.getElementById('threat-feed');
            const errEl = document.getElementById('threat-feed-error');
            const sev = document.getElementById('threat-severity-filter')?.value || '';
            if (!feed) return;
            feed.innerHTML = '<span style="color:#555;font-size:0.82rem;">Fetching CVE data…</span>';
            errEl.style.display = 'none';
            try {
                const qs = sev ? `?severity=${sev}&limit=20` : '?limit=20';
                const [data, stats] = await Promise.all([
                    callApi(`/v1/threats${qs}`),
                    callApi('/v1/threats/stats'),
                ]);
                // Update stat badges
                const critEl = document.getElementById('threat-stat-critical');
                const highEl = document.getElementById('threat-stat-high');
                const asOf = document.getElementById('threat-as-of');
                if (critEl && stats.critical !== undefined) critEl.textContent = `${stats.critical} CRITICAL`;
                if (highEl && stats.high !== undefined) highEl.textContent = `${stats.high} HIGH`;
                if (asOf && stats.as_of) asOf.textContent = `(last 7 days · updated ${new Date(stats.as_of).toLocaleTimeString()})`;

                const cves = data.cves || [];
                if (!cves.length) {
                    feed.innerHTML = '<span style="color:#666;font-size:0.82rem;">No CVEs found for selected filter.</span>';
                    return;
                }
                feed.innerHTML = cves.map(cve => {
                    const style = SEV_STYLE[cve.severity] || SEV_STYLE.NONE;
                    const ts = new Date(cve.published).toLocaleDateString();
                    const score = cve.cvss !== null ? `CVSS ${cve.cvss.toFixed(1)}` : 'No CVSS';
                    const cwe = cve.cwe ? ` · ${escapeHtml(cve.cwe)}` : '';
                    return `<div style="padding:10px 12px;border:1px solid;border-radius:4px;${style};margin-bottom:4px;">
                        <div style="display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:6px;margin-bottom:4px;">
                            <a href="${escapeHtml(cve.url)}" target="_blank" rel="noopener" style="font-family:var(--font-mono);font-size:0.78rem;font-weight:700;color:inherit;text-decoration:none;">${escapeHtml(cve.id)}</a>
                            <span style="font-family:var(--font-mono);font-size:0.65rem;opacity:0.7;">${escapeHtml(cve.severity)} · ${escapeHtml(score)}${escapeHtml(cwe)} · ${escapeHtml(ts)}</span>
                        </div>
                        <p style="font-size:0.78rem;margin:0;opacity:0.85;line-height:1.5;">${escapeHtml(cve.description)}</p>
                    </div>`;
                }).join('');
            } catch (err) {
                feed.innerHTML = '';
                errEl.style.display = 'block';
                errEl.textContent = `CVE feed unavailable: ${err.message}`;
            }
        }
        // ─────────────────────────────────────────────────────────────────

        async function upgradeTo(plan) {
            if (!supabaseClient) {
                cliPrint('Auth offline — try again in a moment.', 'var(--warning)');
                return;
            }
            const { data: { session } } = await supabaseClient.auth.getSession();
            if (!session) {
                cliPrint('Sign in first to subscribe — your plan will auto-activate after payment.', 'var(--warning)');
                navTo('account', document.getElementById('nav-account'));
                return;
            }
            try {
                cliPrint('Redirecting to checkout…', 'var(--text-secondary)');
                const { url } = await callApi('/v1/billing/checkout', {
                    method: 'POST',
                    body: JSON.stringify({ plan }),
                });
                if (url) window.location.href = url;
            } catch (err) {
                cliPrint(`Checkout failed: ${err.message}`, 'var(--critical)');
            }
        }

        async function manageSubscription() {
            try {
                const resp = await callApi('/v1/billing/portal', { method: 'POST' });
                if (resp.url) window.location.href = resp.url;
            } catch (err) {
                cliPrint(`Portal failed: ${err.message}`, 'var(--critical)');
            }
        }

        // ─── Notifications ────────────────────────────────────────
        async function loadNotifPrefs() {
            try {
                const { preferences } = await callApi('/v1/notifications/preferences');
                const emailEl = document.getElementById('notif-email');
                const sevEl = document.getElementById('notif-severity');
                const pushEl = document.getElementById('notif-push');
                const mailPushEl = document.getElementById('notif-push-mail');
                const mentionPushEl = document.getElementById('notif-push-mention');
                if (emailEl) emailEl.checked = preferences.email_enabled !== false;
                if (sevEl) sevEl.value = preferences.email_severity || 'warning';
                if (pushEl) pushEl.checked = !!preferences.push_enabled;
                if (mailPushEl) mailPushEl.checked = preferences.mail_push_enabled !== false;
                if (mentionPushEl) mentionPushEl.checked = preferences.mention_push_enabled !== false;
            } catch (err) { console.warn('[notif] load failed', err.message); }
        }

        async function saveNotifPrefs() {
            const emailEl = document.getElementById('notif-email');
            const sevEl = document.getElementById('notif-severity');
            const pushEl = document.getElementById('notif-push');
            const mailPushEl = document.getElementById('notif-push-mail');
            const mentionPushEl = document.getElementById('notif-push-mention');
            const body = {
                email_enabled: emailEl?.checked ?? false,
                email_severity: sevEl?.value || 'warning',
                push_enabled: pushEl?.checked ?? false,
                mail_push_enabled: mailPushEl?.checked ?? true,
                mention_push_enabled: mentionPushEl?.checked ?? true,
            };
            // If push enabled, request permission + subscribe via PushManager
            if (body.push_enabled && 'serviceWorker' in navigator && 'PushManager' in window) {
                try {
                    const perm = await Notification.requestPermission();
                    if (perm !== 'granted') {
                        body.push_enabled = false;
                        if (document.getElementById('notif-push')) document.getElementById('notif-push').checked = false;
                        cliPrint('Push permission denied by browser.', 'var(--warning)');
                    } else {
                        const keyResp = await fetch(API_BASE + '/v1/notifications/vapid-public-key');
                        if (!keyResp.ok) throw new Error(`VAPID key fetch failed (${keyResp.status})`);
                        const { public_key: vapidKey } = await keyResp.json();
                        if (vapidKey) {
                            const reg = await navigator.serviceWorker.ready;
                            const sub = await reg.pushManager.subscribe({
                                userVisibleOnly: true,
                                applicationServerKey: vapidKey,
                            });
                            body.push_subscription = sub.toJSON();
                            cliPrint('Push notifications subscribed.', 'var(--success)');
                        } else {
                            cliPrint('Push enabled — VAPID keys not yet configured on server.', 'var(--warning)');
                        }
                    }
                } catch (e) { console.warn('[push] subscribe failed', e); }
            }
            // If push disabled, revoke browser subscription so push service stops delivering
            if (!body.push_enabled && 'serviceWorker' in navigator && 'PushManager' in window) {
                try {
                    const reg = await navigator.serviceWorker.ready;
                    const existing = await reg.pushManager.getSubscription();
                    if (existing) await existing.unsubscribe();
                    body.push_subscription = null;
                } catch (e) { console.warn('[push] unsubscribe failed', e); }
            }
            try {
                await callApi('/v1/notifications/preferences', { method: 'POST', body: JSON.stringify(body) });
                cliPrint('Notification preferences saved.', 'var(--success)');
            } catch (err) {
                cliPrint(`Save failed: ${err.message}`, 'var(--critical)');
            }
        }

        async function testNotif() {
            try {
                const result = await callApi('/v1/notifications/test', { method: 'POST' });
                let msg = 'Test dispatched.';
                if (result.email_sent) msg += ' Email sent ✓';
                if (result.push_sent) msg += ' Push sent ✓';
                if (result.reason) msg += ` (${result.reason})`;
                if (!result.email_sent && !result.push_sent) msg += ' (Nothing actually sent — check that Pro is active and at least one channel is enabled.)';
                cliPrint(msg, result.email_sent || result.push_sent ? 'var(--success)' : 'var(--warning)');
            } catch (err) {
                cliPrint(`Test failed: ${err.message}`, 'var(--critical)');
            }
        }

        // ─── Teams ───────────────────────────────────────────────
        async function loadTeams() {
            try {
                const [teamsResp, invitesResp] = await Promise.all([
                    callApi('/v1/teams'),
                    callApi('/v1/teams/invites'),
                ]);
                renderTeams(teamsResp.teams || []);
                renderInvites(invitesResp.invites || []);
            } catch (err) {
                if (err.message.includes('plan_required')) {
                    document.getElementById('teams-section').innerHTML = '<p style="font-size:0.85rem;color:var(--text-secondary);">Teams require the <strong>Operator</strong> plan. Members of an Operator team automatically inherit Pro features.</p>';
                } else {
                    console.warn('[teams] load failed', err.message);
                }
            }
        }

        function renderTeams(teams) {
            const list = document.getElementById('team-list');
            const target = document.getElementById('team-invite-target');
            const inviteBlock = document.getElementById('team-invite-block');
            if (!list) return;
            if (!teams.length) {
                list.innerHTML = '<span style="color:var(--text-secondary);">No teams yet — create one below to share Pro features with family or coworkers.</span>';
                if (inviteBlock) inviteBlock.style.display = 'none';
                return;
            }
            list.innerHTML = teams.map(t => {
                const role = t.is_owner ? 'owner' : t.role;
                const action = t.is_owner ? '' : ` <a data-on-click="leaveTeam(this.dataset.arg)" data-arg="${escapeHtml(String(t.id))}" style="color:var(--accent-secondary);cursor:pointer;font-size:0.7rem;">leave</a>`;
                return `<div style="padding:10px 14px; background:rgba(180,74,255,0.04); border-left:3px solid var(--accent-primary); margin-bottom:6px;"><strong>${escapeHtml(t.name)}</strong> · <span style="color:var(--text-secondary);font-size:0.7rem;">${role}</span>${action}</div>`;
            }).join('');
            const ownedTeams = teams.filter(t => t.is_owner);
            if (ownedTeams.length && target && inviteBlock) {
                target.innerHTML = ownedTeams.map(t => `<option value="${t.id}">${escapeHtml(t.name)}</option>`).join('');
                inviteBlock.style.display = '';
            } else if (inviteBlock) {
                inviteBlock.style.display = 'none';
            }
        }

        function renderInvites(invites) {
            const el = document.getElementById('team-invites');
            if (!el) return;
            if (!invites.length) { el.innerHTML = ''; return; }
            el.innerHTML = invites.map(i =>
                `<div style="padding:10px 14px; background:rgba(255,184,77,0.06); border-left:3px solid var(--warning); margin-bottom:6px; font-size:0.85rem;">
                    Invited to <strong>${escapeHtml(i.team_name)}</strong> ·
                    <a data-on-click="acceptInvite(this.dataset.arg)" data-arg="${escapeHtml(String(i.team_id))}" style="color:var(--accent-primary);cursor:pointer;">accept</a>
                </div>`
            ).join('');
        }

        async function createTeam() {
            const name = document.getElementById('team-name-input').value.trim();
            if (!name) { cliPrint('Team name required.', 'var(--warning)'); return; }
            try {
                await callApi('/v1/teams', { method: 'POST', body: JSON.stringify({ name }) });
                document.getElementById('team-name-input').value = '';
                cliPrint(`Team created: ${name}`, 'var(--success)');
                loadTeams();
            } catch (err) {
                if (err.message.includes('plan_required')) {
                    cliPrint('Creating teams requires the Operator plan.', 'var(--warning)');
                } else {
                    cliPrint(`Create failed: ${err.message}`, 'var(--critical)');
                }
            }
        }

        async function inviteToTeam() {
            const team_id = document.getElementById('team-invite-target').value;
            const email = document.getElementById('team-invite-email').value.trim();
            if (!team_id || !email) { cliPrint('Team and email required.', 'var(--warning)'); return; }
            try {
                await callApi('/v1/teams/invite', { method: 'POST', body: JSON.stringify({ team_id, email }) });
                document.getElementById('team-invite-email').value = '';
                cliPrint(`Invited ${email}.`, 'var(--success)');
            } catch (err) {
                cliPrint(`Invite failed: ${err.message}`, 'var(--critical)');
            }
        }

        async function acceptInvite(team_id) {
            try {
                await callApi('/v1/teams/accept', { method: 'POST', body: JSON.stringify({ team_id }) });
                cliPrint('Joined team.', 'var(--success)');
                loadTeams();
            } catch (err) {
                cliPrint(`Accept failed: ${err.message}`, 'var(--critical)');
            }
        }

        async function leaveTeam(team_id) {
            if (!confirm('Leave this team? You will lose any plan inheritance from it.')) return;
            try {
                await callApi('/v1/teams/leave', { method: 'DELETE', body: JSON.stringify({ team_id }) });
                cliPrint('Left team.', 'var(--success)');
                loadTeams();
            } catch (err) {
                cliPrint(`Leave failed: ${err.message}`, 'var(--critical)');
            }
        }

        // ─── AI provider settings + usage ────────────────────────
        async function loadAiUsage() {
            try {
                const u = await callApi('/v1/assistant/usage');
                const meter = document.getElementById('assistant-usage');
                if (!meter) return;
                let parts = [];
                parts.push(`Provider: <strong style="color:#fff;">${escapeHtml(u.provider)}</strong>`);
                if (u.provider === 'platform') {
                    parts.push(`Quota: <strong style="color:#fff;">${u.count}/${u.cap}</strong> queries this month`);
                    if (u.cap > 0) {
                        const pct = Math.min(100, Math.round(100 * u.count / u.cap));
                        parts.push(`<span style="color:${pct >= 90 ? 'var(--accent-secondary)' : pct >= 70 ? 'var(--warning)' : 'var(--success)'}">(${pct}%)</span>`);
                    }
                }
                if (u.byok_configured) parts.push(`BYOK: <code>…${escapeHtml(u.byok_last4 || '')}</code>`);
                if (u.ollama_url) parts.push(`Ollama: ${escapeHtml(u.ollama_url)}`);
                meter.innerHTML = parts.join(' · ');

                // Pre-fill BYOK / Ollama status lines if details panel exists
                const byokStatus = document.getElementById('byok-status');
                if (byokStatus) byokStatus.textContent = u.byok_configured ? `Active: …${u.byok_last4}` : 'Not set.';
                const wsStatus = document.getElementById('byok-workspace-status');
                if (wsStatus) wsStatus.textContent = !u.byok_configured ? '' : (u.byok_workspace_set ? 'Workspace set.' : 'No workspace set.');
                const ollStatus = document.getElementById('ollama-status');
                if (ollStatus) ollStatus.textContent = u.ollama_url ? `Active: ${u.ollama_url}` : 'Not set.';
            } catch (err) {
                console.warn('[ai] usage load failed', err.message);
            }
        }

        async function saveByok() {
            const key = document.getElementById('byok-input').value.trim();
            if (!key) { cliPrint('Paste your Anthropic key first.', 'var(--warning)'); return; }
            try {
                await callApi('/v1/assistant/byok', { method: 'POST', body: JSON.stringify({ api_key: key }) });
                document.getElementById('byok-input').value = '';
                cliPrint('BYOK saved. Future queries route through your key.', 'var(--success)');
                loadAiUsage();
            } catch (err) {
                cliPrint(`Save failed: ${err.message}`, 'var(--critical)');
            }
        }

        async function saveByokWorkspace() {
            const ws = document.getElementById('byok-workspace-input').value.trim();
            if (!/^wrkspc_[A-Za-z0-9]{8,64}$/.test(ws)) { cliPrint('Workspace IDs look like wrkspc_… (Anthropic Console → Workspaces).', 'var(--warning)'); return; }
            try {
                await callApi('/v1/assistant/byok', { method: 'POST', body: JSON.stringify({ workspace_id: ws }) });
                document.getElementById('byok-workspace-input').value = '';
                cliPrint('Workspace saved. Requests on your key now use it.', 'var(--success)');
                loadAiUsage();
            } catch (err) {
                cliPrint(`Save failed: ${err.message}`, 'var(--critical)');
            }
        }

        async function clearByokWorkspace() {
            try {
                await callApi('/v1/assistant/byok', { method: 'POST', body: JSON.stringify({ workspace_id: null }) });
                cliPrint('Workspace cleared.', 'var(--warning)');
                loadAiUsage();
            } catch (err) { cliPrint(`Clear failed: ${err.message}`, 'var(--critical)'); }
        }

        async function clearByok() {
            try {
                await callApi('/v1/assistant/byok', { method: 'POST', body: JSON.stringify({ clear: true }) });
                cliPrint('BYOK cleared. Reverted to platform AI.', 'var(--warning)');
                loadAiUsage();
            } catch (err) { cliPrint(`Clear failed: ${err.message}`, 'var(--critical)'); }
        }

        async function saveOllama() {
            const url = document.getElementById('ollama-input').value.trim();
            if (!url) { cliPrint('Paste your Ollama public URL.', 'var(--warning)'); return; }
            try {
                await callApi('/v1/assistant/ollama', { method: 'POST', body: JSON.stringify({ url }) });
                cliPrint(`Ollama saved: ${url}`, 'var(--success)');
                loadAiUsage();
            } catch (err) {
                cliPrint(`Save failed: ${err.message}`, 'var(--critical)');
            }
        }

        async function clearOllama() {
            try {
                await callApi('/v1/assistant/ollama', { method: 'POST', body: JSON.stringify({ clear: true }) });
                cliPrint('Ollama URL cleared.', 'var(--warning)');
                loadAiUsage();
            } catch (err) { cliPrint(`Clear failed: ${err.message}`, 'var(--critical)'); }
        }

        // ─── Webhooks ─────────────────────────────────────────────
        async function loadWebhooks() {
            try {
                const { webhooks } = await callApi('/v1/webhooks');
                renderWebhooks(webhooks || []);
            } catch (err) {
                if (!err.message.includes('plan_required')) console.warn('[wh] load failed', err.message);
            }
        }

        function renderWebhooks(whs) {
            const list = document.getElementById('webhooks-list');
            if (!list) return;
            const active = whs.filter(w => w.is_active);
            if (!active.length) {
                list.innerHTML = '<span style="color:var(--text-secondary); font-size:0.8rem;">No webhooks yet. Forward incidents to Slack/Discord/PagerDuty/anywhere.</span>';
                return;
            }
            list.innerHTML = active.map(w => {
                const status = w.last_status === null ? 'never called' : `last: ${w.last_status} at ${new Date(w.last_called_at).toLocaleString()}`;
                return `<div style="padding:12px 14px; background:rgba(180,74,255,0.04); border-left:3px solid var(--accent-primary); margin-bottom:8px;">
                    <div style="display:flex; justify-content:space-between; align-items:center;">
                        <div style="font-size:0.85rem;"><strong>${escapeHtml(w.label || w.url.slice(0, 40))}</strong> <span style="color:var(--text-secondary); font-size:0.7rem;">· ≥${escapeHtml(w.min_severity)}</span></div>
                        <div style="display:flex; gap:8px;">
                            <a data-on-click="testWebhook(this.dataset.arg)" data-arg="${escapeHtml(String(w.id))}" style="color:var(--accent-primary); cursor:pointer; font-size:0.7rem;">test</a>
                            <a data-on-click="deleteWebhook(this.dataset.arg)" data-arg="${escapeHtml(String(w.id))}" style="color:var(--accent-secondary); cursor:pointer; font-size:0.7rem;">delete</a>
                        </div>
                    </div>
                    <div style="font-size:0.65rem; color:var(--text-secondary); margin-top:4px;">${escapeHtml(status)}</div>
                </div>`;
            }).join('');
        }

        function fillWebhookTemplate(urlPlaceholder, label, severity, events) {
            const urlEl = document.getElementById('wh-url');
            const labelEl = document.getElementById('wh-label');
            const severityEl = document.getElementById('wh-severity');
            if (urlEl) urlEl.placeholder = urlPlaceholder;
            if (labelEl && !labelEl.value) labelEl.value = label;
            if (severityEl) severityEl.value = severity;
            if (events) {
                const incEl = document.getElementById('wh-ev-incident');
                const mailEl = document.getElementById('wh-ev-mail');
                const cveEl  = document.getElementById('wh-ev-cve');
                if (incEl)  incEl.checked  = events.includes('incident.created');
                if (mailEl) mailEl.checked = events.includes('mail.received');
                if (cveEl)  cveEl.checked  = events.includes('cve.matched');
            }
            const details = urlEl?.closest('details');
            if (details) details.open = true;
            if (urlEl) urlEl.focus();
        }

        async function createWebhook() {
            const url = document.getElementById('wh-url').value.trim();
            const label = document.getElementById('wh-label').value.trim();
            const min_severity = document.getElementById('wh-severity').value;
            if (!url) { cliPrint('URL required.', 'var(--warning)'); return; }
            const events = [];
            if (document.getElementById('wh-ev-incident')?.checked) events.push('incident.created');
            if (document.getElementById('wh-ev-mail')?.checked)     events.push('mail.received');
            if (document.getElementById('wh-ev-cve')?.checked)      events.push('cve.matched');
            if (!events.length) events.push('incident.created');
            try {
                const r = await callApi('/v1/webhooks', { method: 'POST', body: JSON.stringify({ url, label, min_severity, events }) });
                document.getElementById('wh-url').value = '';
                document.getElementById('wh-label').value = '';
                cliPrint(`Webhook added. Signing secret: ${r.signing_secret.slice(0, 16)}…`, 'var(--success)');
                loadWebhooks();
            } catch (err) {
                if (err.message.includes('plan_required')) cliPrint('Webhooks require Pro.', 'var(--warning)');
                else cliPrint(`Add failed: ${err.message}`, 'var(--critical)');
            }
        }

        async function testWebhook(id) {
            try {
                const r = await callApi('/v1/webhooks/test', { method: 'POST', body: JSON.stringify({ id }) });
                cliPrint('Test delivered', 'var(--success)');
            } catch (err) {
                cliPrint(`Test failed: ${err.message}`, 'var(--critical)');
            }
        }

        async function deleteWebhook(id) {
            if (!confirm('Delete this webhook?')) return;
            try {
                await callApi('/v1/webhooks/delete', { method: 'POST', body: JSON.stringify({ id }) });
                cliPrint('Webhook deleted.', 'var(--warning)');
                loadWebhooks();
            } catch (err) { cliPrint(`Delete failed: ${err.message}`, 'var(--critical)'); }
        }

        function scrollToReferral() {
            const el = document.getElementById('referral-block');
            if (el) el.scrollIntoView({ behavior: 'smooth', block: 'center' });
        }

        // ─── Referrals ────────────────────────────────────────────
        async function loadReferral() {
            try {
                const r = await callApi('/v1/referrals/me');
                const link = document.getElementById('referral-link');
                if (link) link.value = r.share_url || '(none)';
                const sg = document.getElementById('referral-signups'); if (sg) sg.textContent = r.signups_attributed ?? 0;
                const rw = document.getElementById('referral-rewards'); if (rw) rw.textContent = r.rewards_earned ?? 0;
                const dy = document.getElementById('referral-days'); if (dy) dy.textContent = (r.days_credited_total ?? 0) + 'd';
            } catch (err) { console.warn('[ref] load failed', err.message); }
        }

        function copyReferralLink() {
            const link = document.getElementById('referral-link');
            if (!link) return;
            link.select();
            navigator.clipboard.writeText(link.value).then(() => {
                cliPrint('Referral link copied.', 'var(--success)');
            });
        }

        async function attributeReferralIfNeeded() {
            // Run on first authenticated session if a referral code is in localStorage
            try {
                const code = localStorage.getItem('sc_referral_code');
                if (!code) return;
                const result = await callApi('/v1/referrals/claim', { method: 'POST', body: JSON.stringify({ code }) });
                if (result.ok) {
                    cliPrint(`Welcome bonus active — referrer credited.`, 'var(--success)');
                    localStorage.removeItem('sc_referral_code');
                }
            } catch (err) {
                // Silent — common reasons (already_referred, claim_window_expired) shouldn't surface
                if (err.message === 'already_referred' || err.message === 'claim_window_expired') {
                    localStorage.removeItem('sc_referral_code');
                }
            }
        }

        // ─── Audit log ────────────────────────────────────────────
        async function loadAudit() {
            try {
                const { events } = await callApi('/v1/me/audit');
                renderAudit(events || []);
            } catch (err) { console.warn('[audit] load failed', err.message); }
        }

        function renderAudit(events) {
            const list = document.getElementById('audit-list');
            if (!list) return;
            if (!events.length) {
                list.innerHTML = '<span style="color:var(--text-secondary);">No recent activity.</span>';
                return;
            }
            const labels = {
                signin: 'Signed in',
                signout: 'Signed out',
                key_rotated: 'API key rotated',
                key_revoked: 'API key revoked',
                plan_changed: 'Plan changed',
                account_deleted: 'Account scheduled for deletion',
                webhook_added: 'Webhook added',
                webhook_deleted: 'Webhook deleted',
                team_created: 'Team created',
                team_joined: 'Team joined',
                totp_enabled: '2FA enabled',
                totp_disabled: '2FA disabled',
                export_downloaded: 'Data exported',
                byok_set: 'BYOK key set',
                byok_cleared: 'BYOK key cleared',
            };
            list.innerHTML = events.slice(0, 15).map(e => {
                const ts = new Date(e.created_at).toLocaleString();
                const lbl = labels[e.event_type] || e.event_type;
                const ip = e.ip ? ` <span style="color:var(--text-secondary);font-size:0.7rem;">· ${escapeHtml(e.ip)}</span>` : '';
                return `<div>[<span style="color:var(--text-secondary);">${escapeHtml(ts)}</span>] ${escapeHtml(lbl)}${ip}</div>`;
            }).join('');
        }

        // ─── 2FA / MFA ────────────────────────────────────────────
        async function loadMfa() {
            const out = document.getElementById('mfa-status');
            if (!out) return;
            try {
                const m = await callApi('/v1/me/mfa');
                if (m.enabled) {
                    out.innerHTML = `<span style="color:var(--success);">2FA enabled</span> · ${m.factor_count} TOTP factor(s) · <a data-on-click="disable2FA()" style="color:var(--accent-secondary);cursor:pointer;font-size:0.8rem;">disable</a>`;
                } else {
                    out.innerHTML = `<span style="color:var(--text-secondary);">2FA not enabled.</span> <button data-on-click="enroll2FA()" style="margin-left:10px;padding:6px 14px;font-size:0.7rem;background:var(--accent-primary);color:#000;border:none;cursor:pointer;font-weight:700;">ENABLE 2FA</button>`;
                }
            } catch (err) { out.textContent = `(unable to load: ${err.message})`; }
        }

        async function enroll2FA() {
            if (!supabaseClient) return;
            try {
                const { data, error } = await supabaseClient.auth.mfa.enroll({ factorType: 'totp', friendlyName: 'ShadowCypher TOTP' });
                if (error) throw error;
                const totp = data.totp;
                const code = prompt(`Scan this QR or paste the secret into your TOTP app:\n\nSecret: ${totp.secret}\n\nThen enter the 6-digit code from the app:`);
                if (!code) return;
                const challenge = await supabaseClient.auth.mfa.challenge({ factorId: data.id });
                if (challenge.error) throw challenge.error;
                const verify = await supabaseClient.auth.mfa.verify({ factorId: data.id, challengeId: challenge.data.id, code });
                if (verify.error) throw verify.error;
                cliPrint('2FA enabled.', 'var(--success)');
                loadMfa();
            } catch (err) {
                cliPrint(`2FA enrollment failed: ${err.message}`, 'var(--critical)');
            }
        }

        async function disable2FA() {
            if (!supabaseClient) return;
            if (!confirm('Disable 2FA? Your account will be password-only again.')) return;
            try {
                const { data: factors, error } = await supabaseClient.auth.mfa.listFactors();
                if (error) throw error;
                const totp = (factors.totp || [])[0];
                if (!totp) { cliPrint('No factor to disable.', 'var(--warning)'); return; }
                const unenroll = await supabaseClient.auth.mfa.unenroll({ factorId: totp.id });
                if (unenroll.error) throw unenroll.error;
                cliPrint('2FA disabled.', 'var(--warning)');
                loadMfa();
            } catch (err) {
                cliPrint(`Disable failed: ${err.message}`, 'var(--critical)');
            }
        }

        // ─── Stats ────────────────────────────────────────────────
        async function loadStats() {
            try {
                const s = await callApi('/v1/me/stats');
                if (!s?.counts) return;
                const set = (id, val) => { const el = document.getElementById(id); if (el) el.textContent = val ?? '—'; };
                set('stat-devices', s.counts.devices);
                set('stat-scans', s.counts.scans);
                set('stat-incidents', s.counts.incidents);
                set('stat-open', s.counts.open_incidents);
            } catch (err) { console.warn('[stats] load failed', err.message); }
        }

        // ─── Data export ──────────────────────────────────────────
        async function exportData() {
            if (!_sessionApiKey) { cliPrint('No API key.', 'var(--warning)'); return; }
            try {
                const resp = await fetch(`${API_BASE}/v1/me/export`, {
                    headers: { Authorization: `Bearer ${_sessionApiKey}` },
                });
                if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
                const blob = await resp.blob();
                const url = URL.createObjectURL(blob);
                const a = document.createElement('a');
                a.href = url;
                a.download = `shadowcypher-export-${Date.now()}.json`;
                document.body.appendChild(a);
                a.click();
                a.remove();
                URL.revokeObjectURL(url);
                cliPrint('Export downloaded.', 'var(--success)');
            } catch (err) {
                cliPrint(`Export failed: ${err.message}`, 'var(--critical)');
            }
        }

        // ─── Onboarding wizard ────────────────────────────────────
        const ONBOARD_STEPS = [
            {
                title: "Welcome to ShadowCypher",
                desc: "Your sovereign security and communications platform — no big tech, no telemetry, no nonsense. This tour walks you through every feature. Takes about 2 minutes.",
                code: null,
                page: null,
            },
            {
                title: "Shadow Mail — your real email address",
                desc: "You own handle@shadowcypher.site. Mail sent there lands in your inbox, and once your account has an encryption key (the web app makes one when you sign in) the body is encrypted to it as it arrives and stored that way, so only your browser can open it. Mail from outside reaches our server readable before it's encrypted; mail you send to other providers goes out through Resend unencrypted; subjects and addresses aren't encrypted. Access it from the desktop app or via the API.",
                code: null,
                page: null,
            },
            {
                title: "Encrypted Chat",
                desc: "Create rooms and talk. Set a shared room password and messages are encrypted with AES-256-GCM in your browser, readable only by people with the same password; the key lives only in memory and never reaches our servers. Without a password, messages are sent and stored unencrypted, and attachments aren't encrypted yet. The lock button in a room shows which it is.",
                code: null,
                page: 'chat',
            },
            {
                title: "Guardian — Network Monitor",
                desc: "Drop the lightweight agent on any Linux/macOS machine on your LAN. It scans for devices every 10 minutes, detects new arrivals, and fires real-time alerts when something unexpected shows up.",
                code: "# One-liner install (run on the target machine):\ncurl -fsSL https://shadowcypher.site/agent/install.sh | bash\n# Then init with your API key from Account → API Key",
                page: 'guardian',
            },
            {
                title: "Privacy — Ghost Mode",
                desc: "Scan what data brokers, people-search sites, and public databases have on you, then request removals. Reduce your digital footprint so you're harder to target, track, or dox.",
                code: null,
                page: 'ghost',
            },
            {
                title: "Arsenal — Security Toolkit",
                desc: "Port scanner, CVE threat feed, OSINT lookup, password auditor, network recon tools, and more. Built for red team recon, blue team defense, and everything in between.",
                code: null,
                page: 'arsenal',
            },
            {
                title: "Your Account & API Key",
                desc: "Your sc_live_… API key authenticates the desktop app, the Guardian agent, and any direct API calls. Copy it from Account → API Key. Rotate it any time. Your plan controls rate limits and feature access.",
                code: null,
                page: 'account',
            },
            {
                title: "You're all set.",
                desc: "Start by dropping a Guardian agent on your LAN, opening a chat room, or checking your Shadow Mail inbox from the desktop app. You can relaunch this tour any time from Account → Relaunch Tour.",
                code: null,
                page: null,
            },
        ];
        let onboardIdx = 0;

        function startOnboarding() {
            if (localStorage.getItem('sc_onboard_done') === '1') return;
            onboardIdx = 0;
            renderOnboardingStep();
            document.getElementById('onboarding-overlay').style.display = 'block';
        }

        function restartOnboarding() {
            localStorage.removeItem('sc_onboard_done');
            onboardIdx = 0;
            renderOnboardingStep();
            document.getElementById('onboarding-overlay').style.display = 'block';
        }

        function renderOnboardingStep() {
            const s = ONBOARD_STEPS[onboardIdx];
            const total = ONBOARD_STEPS.length;
            document.getElementById('onboard-title').textContent = s.title;
            document.getElementById('onboard-desc').textContent = s.desc;
            const codeEl = document.getElementById('onboard-code');
            if (s.code) { codeEl.style.display = 'block'; codeEl.textContent = s.code; }
            else { codeEl.style.display = 'none'; }
            document.getElementById('onboard-pos').textContent = `${onboardIdx + 1} / ${total}`;
            document.getElementById('onboard-next').textContent = onboardIdx === total - 1 ? 'DONE ✓' : 'NEXT →';
            document.getElementById('onboard-back').style.display = onboardIdx === 0 ? 'none' : 'inline-block';
            if (s.page) {
                const navEl = document.getElementById('nav-' + s.page);
                navTo(s.page, navEl);
            }
        }

        function nextOnboarding() {
            onboardIdx++;
            if (onboardIdx >= ONBOARD_STEPS.length) { dismissOnboarding(); return; }
            renderOnboardingStep();
        }

        function prevOnboarding() {
            if (onboardIdx <= 0) return;
            onboardIdx--;
            renderOnboardingStep();
        }

        function dismissOnboarding() {
            localStorage.setItem('sc_onboard_done', '1');
            document.getElementById('onboarding-overlay').style.display = 'none';
        }

        async function deleteAccount() {
            const confirmEmail = prompt('Type your email to confirm deletion. This is permanent.');
            if (!confirmEmail) return;
            try {
                cliPrint('Deleting your account, files, mail and chat history, and cancelling any subscription…', 'var(--warning)');
                // Deletion removes every stored file as well as the database rows, so give it time.
                await callApi('/v1/me/delete', {
                    method: 'POST',
                    body: JSON.stringify({ confirm_email: confirmEmail }),
                    timeoutMs: 120000,
                });
                cliPrint('Account deleted. Goodbye.', 'var(--warning)');
                if (supabaseClient) await supabaseClient.auth.signOut();
                setTimeout(() => window.location.href = '/', 1200);
            } catch (err) {
                const msg = (err.message === 'delete_incomplete' || err.message === 'Request timed out')
                    ? "Deletion stopped part-way. Your account still exists, so run it again to finish."
                    : err.message;
                cliPrint(`Delete failed: ${msg}`, 'var(--critical)');
            }
        }

        // ─── AI assistant ────────────────────────────────────────
        async function askAssistant() {
            const input = document.getElementById('assistant-input');
            const out = document.getElementById('assistant-output');
            const btn = document.getElementById('assistant-btn');
            const question = input.value.trim();
            if (!question) return;
            btn.disabled = true; btn.textContent = '...';
            out.textContent = 'Thinking...';
            try {
                const resp = await callApi('/v1/assistant/query', { method: 'POST', body: JSON.stringify({ question }) });
                out.textContent = resp.answer || '(no response)';
                input.value = '';
            } catch (err) {
                if (err.message.includes('plan_required')) {
                    out.innerHTML = `<span style="color:var(--warning);">AI assistant requires Guardian Pro or Operator. <a data-on-click="navTo('pricing', document.getElementById('nav-pricing'))" style="color:var(--accent-primary); cursor:pointer;">See pricing →</a></span>`;
                } else if (err.message.includes('assistant_not_configured')) {
                    out.innerHTML = `<span style="color:var(--warning);">AI assistant isn't fully configured yet — site owner needs to set the Anthropic API key.</span>`;
                } else {
                    out.innerHTML = `<span style="color:var(--critical);">${escapeHtml(err.reason || err.message)}</span>`;
                }
            } finally {
                btn.disabled = false; btn.textContent = 'Ask';
            }
        }

        async function ackIncident(id) {
            try {
                await callApi(`/v1/incidents/ack?incident_id=${encodeURIComponent(id)}`, { method: 'POST' });
                cliPrint(`Incident acked.`, 'var(--success)');
                refreshGuardian();
            } catch (err) {
                cliPrint(`Ack failed: ${err.message}`, 'var(--critical)');
            }
        }

        function escapeHtml(s) {
            return String(s ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
        }

        async function rotateKey() {
            try {
                const result = await callApi('/v1/keys/rotate', { method: 'POST' });
                const keyEl = document.getElementById('api-key');
                _sessionApiKey = result.api_key;
                keyEl.innerText = result.api_key.slice(0, 12) + '…' + result.api_key.slice(-4);
                cliPrint('API key rotated. Old key now invalid.', 'var(--success)');
            } catch (err) {
                cliPrint(`Rotate failed: ${err.message}`, 'var(--critical)');
            }
        }

        // Reactive auth state listener — handles sign in, sign out, token refresh, email confirmation,
        // password recovery (PASSWORD_RECOVERY event when user lands from a Supabase reset email)
        function wireAuthState() {
            if (!supabaseClient) return;
            supabaseClient.auth.onAuthStateChange((event, session) => {
                if (event === 'PASSWORD_RECOVERY') {
                    // User clicked reset link — show the "set new password" form
                    navTo('account', document.getElementById('nav-account'));
                    toggleAuth('reset');
                    return;
                }
                if (session) {
                    updateUIForUser(session.user);
                    document.getElementById('auth-banner')?.remove();
                } else {
                    document.getElementById('account-auth').style.display = 'block';
                    document.getElementById('account-dashboard').style.display = 'none';
                    const signoutLink = document.getElementById('nav-signout');
                    if (signoutLink) signoutLink.style.display = 'none';
                    if (window._guardianTimer) { clearInterval(window._guardianTimer); window._guardianTimer = null; }
                    document.getElementById('api-banner')?.remove();
                }
            });
        }

        // One-shot bootstrap — checks active Supabase session on page load
        async function checkSession() {
            if (!supabaseClient) return;
            const { data: { session } } = await supabaseClient.auth.getSession();
            if (session) {
                updateUIForUser(session.user);
            }
        }

        function toggleAuth(view) {
            ['login', 'signup', 'forgot', 'reset'].forEach(v => {
                const el = document.getElementById(`auth-${v}`);
                if (el) el.style.display = (view === v) ? 'block' : 'none';
            });
        }

        // Legacy alias — kept so any existing references don't break
        async function handleForgotPassword() { toggleAuth('forgot'); }

        async function handlePasswordReset() {
            if (!supabaseClient) { cliPrint('Auth offline.', 'var(--warning)'); return; }
            const pw = document.getElementById('reset-password').value;
            const pw2 = document.getElementById('reset-password-confirm').value;
            if (!pw || pw.length < 6) { cliPrint('Password must be at least 6 chars.', 'var(--warning)'); return; }
            if (pw !== pw2) { cliPrint('Passwords do not match.', 'var(--critical)'); return; }
            try {
                const { data: { user } } = await supabaseClient.auth.getUser();
                const handle = user?.user_metadata?.handle;
                const supportsIdentity = handle ? (await fetchKdf(handle)) !== null : false;

                if (!supportsIdentity) {
                    const { error } = await supabaseClient.auth.updateUser({ password: pw });
                    if (error) throw error;
                } else {
                    const apiKey = await ensureApiKey(user);
                    const mine = apiKey ? await identityApi(apiKey, 'GET') : null;
                    const phraseInput = document.getElementById('reset-recovery-phrase').value.trim();

                    // Unlock with the phrase before changing anything, so a typo can't cost the key.
                    let recovered = null;
                    if (mine && phraseInput) {
                        try {
                            recovered = await ScIdentity.unlockPrivateKey(
                                mine.recovery_private_key || '', ScIdentity.normalizePhrase(phraseInput));
                        } catch {
                            throw new Error('That recovery phrase does not unlock your encryption key.');
                        }
                    }
                    if (mine && !recovered && !confirm(
                        'Continue without your recovery phrase?\n\nYou will get a new encryption key. ' +
                        'Anything encrypted to your old key will be permanently unreadable.')) {
                        return;
                    }

                    const kdf = ScIdentity.newKdfParams();
                    const secrets = await ScIdentity.deriveSecrets(pw, kdf);
                    const { error } = await supabaseClient.auth.updateUser({
                        password: secrets.loginSecret,
                        data: { ...(user.user_metadata || {}), kdf },
                    });
                    if (error) throw error;

                    if (recovered) {
                        // Same key, re-locked under the new password; the recovery copy stays as is.
                        await identityApi(apiKey, 'POST', await ScIdentity.buildBundle(recovered, secrets.kek));
                        _identityKey = recovered;
                    } else if (apiKey) {
                        const phrase = await createAndStoreIdentity(apiKey, handle, secrets.kek, Boolean(mine));
                        showRecoveryKit([], phrase);
                    }
                    document.getElementById('reset-recovery-phrase').value = '';
                }
                cliPrint('Password updated. You are signed in.', 'var(--success)');
                showAuthBanner('Password updated. Redirecting…', 'info');
                history.replaceState(null, '', window.location.pathname);
                // onAuthStateChange will surface the dashboard
                setTimeout(() => navTo('account', document.getElementById('nav-account')), 800);
            } catch (err) {
                cliPrint(`Update failed: ${err.message}`, 'var(--critical)');
                showAuthBanner(err.message, 'error');
            }
        }

        function copyKey() {
            const keyEl = document.getElementById('api-key');
            const real = keyEl?.dataset?.realKey;
            if (!real) { cliPrint('No API key available — sign in first.', 'var(--warning)'); return; }
            navigator.clipboard.writeText(real).then(() => {
                const original = keyEl.innerText;
                keyEl.innerText = 'Copied to clipboard';
                setTimeout(() => keyEl.innerText = original, 2000);
            });
        }

        // Boot
        // Register the service worker (PWA + web-push receiver)
        if ('serviceWorker' in navigator) {
            window.addEventListener('load', () => {
                navigator.serviceWorker.register('/sw.js').catch((err) => console.warn('[sw] register failed', err));
            });
        }

        window.addEventListener('load',()=>{
            // wireAuthState();  // Disabled: using JWT auth instead of Supabase
            checkSession();
            updateIndicator(document.querySelector('.nav-tab.active'));
            // Hex dump — paused when app is backgrounded
            const hex=document.getElementById('hex-dump');
            let _hexTimer=null, _swarmTimer=null;
            function _startAnimations(){
                if(!_hexTimer) _hexTimer=setInterval(()=>{let t='';for(let i=0;i<400;i++){t+=Math.floor(Math.random()*16).toString(16).toUpperCase()+' ';if(i%20===0)t+='<br>';}if(hex)hex.innerHTML=t;},800);
                const log=document.getElementById('swarm-log');
                const entries=["[GHOST] PING: {ip} → {ms}ms","[RELAY] SIGNAL_LOCK: {id}","[PULSE] VARIANCE: {var}","[SENTINEL] PEER_LINKED: {node}","[GUARD] DEVICE_OK: {dev}"];
                if(!_swarmTimer) _swarmTimer=setInterval(()=>{
                    if(!log)return;
                    const e=entries[Math.floor(Math.random()*entries.length)].replace('{ip}','192.168.1.'+Math.floor(Math.random()*255)).replace('{ms}',Math.floor(Math.random()*50)).replace('{id}','NODE_'+Math.floor(Math.random()*1000)).replace('{var}',(Math.random()).toFixed(2)).replace('{node}','SHADOW_'+Math.floor(Math.random()*99)).replace('{dev}','iPhone_'+Math.floor(Math.random()*9));
                    const d=document.createElement('div');d.style.opacity='0';d.style.transition='opacity 0.5s';d.innerHTML=e;log.prepend(d);
                    setTimeout(()=>d.style.opacity='0.8',10);
                    if(log.children.length>5)log.removeChild(log.lastChild);
                },2500);
            }
            function _stopAnimations(){
                clearInterval(_hexTimer); _hexTimer=null;
                clearInterval(_swarmTimer); _swarmTimer=null;
            }
            _startAnimations();
            document.addEventListener('visibilitychange',()=>{
                if(document.hidden){
                    _stopAnimations();
                    if(window._guardianTimer){clearInterval(window._guardianTimer);window._guardianTimer=null;}
                } else {
                    _startAnimations();
                    if(!window._guardianTimer && typeof refreshGuardian==='function'){
                        refreshGuardian();
                        window._guardianTimer=setInterval(refreshGuardian,30000);
                    }
                }
            });
        });

        // ── Incident detail modal ────────────────────────────────────────────
        let _incidentCache = [];

        function showIncident(id) {
            const inc = _incidentCache.find(i => i.id === id);
            if (!inc) return;
            const sevColor = { info: 'var(--success)', warning: 'var(--warning)', critical: 'var(--critical)' };
            const c = sevColor[inc.severity] || '#aaa';
            const ts = new Date(inc.created_at).toLocaleString();
            const ackedLine = inc.acknowledged
                ? `<span style="color:var(--success);">✓ Acknowledged ${inc.acknowledged_at ? new Date(inc.acknowledged_at).toLocaleString() : ''}</span>`
                : `<span style="color:var(--warning);">⚠ Open</span> &nbsp;<button data-on-click="ackIncident(this.dataset.arg);closeIncidentModal();" data-arg="${escapeHtml(id)}" style="font-size:0.7rem;padding:3px 10px;background:rgba(99,179,237,0.1);border:1px solid rgba(99,179,237,0.3);color:var(--accent-primary);border-radius:4px;cursor:pointer;">Acknowledge</button>`;

            let dataBlock = '';
            if (inc.data && Object.keys(inc.data).length) {
                dataBlock = `<div style="margin-top:14px;">
                    <div style="font-size:0.7rem;color:var(--text-secondary);margin-bottom:6px;">// RAW_DATA</div>
                    <pre style="background:#0a0a0a;border:1px solid #222;padding:10px;border-radius:4px;font-size:0.72rem;overflow-x:auto;color:#94a3b8;white-space:pre-wrap;">${escapeHtml(JSON.stringify(inc.data, null, 2))}</pre>
                </div>`;
            }

            document.getElementById('incident-modal-body').innerHTML = `
                <div style="display:flex;align-items:center;gap:10px;margin-bottom:16px;">
                    <span style="font-size:0.65rem;font-family:var(--font-mono);padding:3px 8px;background:${c}22;border:1px solid ${c}55;color:${c};border-radius:3px;text-transform:uppercase;letter-spacing:1px;">${escapeHtml(inc.severity)}</span>
                    <span style="font-size:0.65rem;font-family:var(--font-mono);color:var(--text-secondary);padding:3px 8px;background:rgba(255,255,255,0.04);border:1px solid #333;border-radius:3px;">${escapeHtml(inc.category)}</span>
                    <span style="font-size:0.65rem;color:#555;margin-left:auto;">${escapeHtml(ts)}</span>
                </div>
                <div style="font-size:1rem;font-weight:600;color:#fff;margin-bottom:10px;">${escapeHtml(inc.title)}</div>
                ${inc.detail ? `<div style="font-size:0.82rem;color:var(--text-secondary);line-height:1.6;margin-bottom:12px;">${escapeHtml(inc.detail)}</div>` : ''}
                <div style="font-size:0.75rem;color:var(--text-secondary);">${ackedLine}</div>
                ${dataBlock}
            `;
            document.getElementById('incident-modal').style.display = 'flex';
        }

        function closeIncidentModal() {
            document.getElementById('incident-modal').style.display = 'none';
        }

        document.addEventListener('DOMContentLoaded', function() {
            const modal = document.getElementById('incident-modal');
            if (modal) {
                modal.addEventListener('click', function(e) {
                    if (e.target === this) closeIncidentModal();
                });
            }
        });

        // ─── CHAT FUNCTIONS ────────────────────────────────────────────────────────
        // Auth: uses _sessionApiKey (set by Supabase login flow above).
        // Encryption: AES-256-GCM, key derived via PBKDF2 from a single vault
        // password entered once per session — stored in memory, never persisted.

        let _vaultKey = null;      // CryptoKey in memory only
        let _chatWs = null;
        let _currentRoom = null;
        let _currentUserId = null;
        let _onlineCount = 0;
        let _wsReconnectAttempts = 0;
        let _myNick = null;
        let _dmPartnerReadAt = null;

        // End-to-end encryption for the open room (see /js/chat-e2ee.js).
        // mode: open    — #global or a public room; optional shared room password
        //       e2ee    — DM or team room, every member has a checked key
        //       missing — DM or team room where someone has no key yet: not encrypted
        //       changed — someone's key differs from the one this device saw; sending waits
        //       invalid — a key from the server didn't check out; sending waits
        //       no_key  — this device doesn't have your own key unlocked
        //       loading
        let _roomCrypto = { mode: 'open', recipients: [], missing: [], changed: [], invalid: [] };
        const _senderKeys = new Map(); // handle -> public key, for senders no longer in the room

        function chatShowReconnectBanner(delayMs) {
            const banner = document.getElementById('chat-reconnect-banner');
            if (!banner) return;
            banner.style.display = 'block';
            const secs = Math.round(delayMs / 1000);
            const text = document.getElementById('chat-reconnect-text');
            if (text) text.textContent = secs > 1 ? `⟳ DISCONNECTED — retrying in ${secs}s…` : '⟳ RECONNECTING…';
        }

        function chatHideReconnectBanner() {
            const el = document.getElementById('chat-reconnect-banner');
            if (el) el.style.display = 'none';
        }

        function chatRequireAuth() {
            if (!_sessionApiKey) {
                navTo('account', document.getElementById('nav-account'));
                cliPrint('Sign in to use encrypted chat.', 'var(--warning)');
                return false;
            }
            return true;
        }

        async function chatApi(path, method = 'GET', body = null) {
            const opts = {
                method,
                headers: {
                    'Content-Type': 'application/json',
                    'Authorization': `Bearer ${_sessionApiKey}`
                }
            };
            if (body) opts.body = JSON.stringify(body);
            const resp = await fetch(`${API_BASE}${path}`, opts);
            if (resp.status === 401) {
                cliPrint('Chat session expired — sign in again.', 'var(--warning)');
                return null;
            }
            if (!resp.ok) {
                const err = await resp.json().catch(() => ({}));
                throw new Error(err.error || `HTTP ${resp.status}`);
            }
            return resp.json();
        }

        // ─── Vault unlock dialog ──────────────────────────────────────────────────

        function chatShowVaultUnlock() {
            if (_roomCrypto.mode !== 'open') { chatShowCryptoInfo(); return; }
            document.getElementById('chat-vault-dialog').style.display = 'flex';
            document.getElementById('chat-vault-password').value = '';
            document.getElementById('chat-vault-error').style.display = 'none';
            setTimeout(() => document.getElementById('chat-vault-password').focus(), 50);
        }

        function chatHideVaultUnlock() {
            document.getElementById('chat-vault-dialog').style.display = 'none';
        }

        function chatUpdateVaultBtn() {
            const btn = document.getElementById('chat-vault-btn');
            if (!btn) return;
            const paint = (text, title, color) => {
                btn.textContent = text;
                btn.title = title;
                btn.style.borderColor = color === 'ok' ? 'rgba(74,222,128,0.4)' : color === 'bad' ? 'rgba(255,77,77,0.5)' : 'rgba(255,184,77,0.35)';
                btn.style.color = color === 'ok' ? '#4ade80' : color === 'bad' ? '#ff6b6b' : '#ffb84d';
            };
            const c = _roomCrypto;
            if (c.mode === 'e2ee') return paint('🔒 END-TO-END ENCRYPTED', 'Only the people in this conversation can read it. Click to compare key fingerprints.', 'ok');
            if (c.mode === 'loading') return paint('… CHECKING KEYS', 'Checking encryption keys', 'warn');
            if (c.mode === 'missing') return paint('🔓 NOT ENCRYPTED', `${c.missing.map(h => '@' + h).join(', ')} ${c.missing.length > 1 ? 'have' : 'has'} no encryption key yet, so messages here are not end-to-end encrypted. Click for details.`, 'warn');
            if (c.mode === 'changed') return paint('⚠ KEY CHANGED', "Someone's encryption key changed. Click to check it before sending.", 'bad');
            if (c.mode === 'invalid') return paint('⚠ KEY PROBLEM', 'A key from the server did not check out. Sending is stopped. Click for details.', 'bad');
            if (c.mode === 'no_key') return paint('🔒 LOCKED', 'Sign out and sign in again with your password to read and send end-to-end encrypted messages here.', 'warn');
            if (_vaultKey) {
                btn.textContent = '🔒 ENCRYPTED';
                btn.title = 'Messages are encrypted with your chat password. Only people with the same password can read them. Attachments are not encrypted. Click to change the password.';
                btn.style.borderColor = 'rgba(74,222,128,0.4)';
                btn.style.color = '#4ade80';
            } else {
                btn.textContent = '🔓 NOT ENCRYPTED';
                btn.title = 'This room is open to everyone signed in, so it is not end-to-end encrypted. Click to set a password shared with the people you want to read it.';
                btn.style.borderColor = 'rgba(255,184,77,0.35)';
                btn.style.color = '#ffb84d';
            }
        }

        async function chatDeriveVaultKey(password) {
            const enc = new TextEncoder();
            const raw = await crypto.subtle.importKey('raw', enc.encode(password), { name: 'PBKDF2' }, false, ['deriveBits']);
            const salt = enc.encode('shadowcypher-chat-v1');
            const bits = await crypto.subtle.deriveBits(
                { name: 'PBKDF2', salt, hash: 'SHA-256', iterations: 150000 },
                raw, 256
            );
            _vaultKey = await crypto.subtle.importKey('raw', bits, { name: 'AES-GCM' }, false, ['encrypt', 'decrypt']);
            chatUpdateVaultBtn();
        }

        async function chatUnlockVault() {
            const pw = document.getElementById('chat-vault-password').value;
            const errEl = document.getElementById('chat-vault-error');
            if (!pw) { errEl.textContent = 'Password required'; errEl.style.display = 'block'; return; }
            const btn = document.getElementById('chat-vault-unlock-btn');
            btn.disabled = true;
            btn.textContent = 'DERIVING KEY…';
            try {
                await chatDeriveVaultKey(pw);
                chatHideVaultUnlock();
                await chatLoadRooms();
                chatLoadDms();
            } catch (e) {
                errEl.textContent = 'Key derivation failed: ' + e.message;
                errEl.style.display = 'block';
            } finally {
                btn.disabled = false;
                btn.textContent = 'UNLOCK';
            }
        }

        document.addEventListener('keydown', e => {
            if (e.key === 'Enter' && document.getElementById('chat-vault-dialog')?.style.display === 'flex') {
                chatUnlockVault();
            }
            if (e.key === 'Escape') {
                chatHideCreateRoom();
                chatHideRoomSettings();
            }
        });

        // ─── Encryption / Decryption ──────────────────────────────────────────────

        async function chatEncrypt(plaintext) {
            const nonce = crypto.getRandomValues(new Uint8Array(12));
            const enc = new TextEncoder();
            const ct = await crypto.subtle.encrypt({ name: 'AES-GCM', iv: nonce }, _vaultKey, enc.encode(plaintext));
            const b64 = buf => btoa(String.fromCharCode(...new Uint8Array(buf)));
            // Store nonce + ciphertext+tag together so we always have what we need to decrypt
            return JSON.stringify({ v: 1, ct: b64(ct), nonce: b64(nonce) });
        }

        async function chatDecrypt(content) {
            try {
                const { ct, nonce } = JSON.parse(content);
                const b64d = s => Uint8Array.from(atob(s), c => c.charCodeAt(0));
                const plain = await crypto.subtle.decrypt(
                    { name: 'AES-GCM', iv: b64d(nonce) },
                    _vaultKey,
                    b64d(ct)
                );
                return new TextDecoder().decode(plain);
            } catch {
                return '[encrypted — wrong vault password or corrupted]';
            }
        }

        function chatIsEncrypted(content) {
            try { const o = JSON.parse(content); return o.v === 1 && !!o.ct; } catch { return false; }
        }

        // ─── End-to-end encryption (DMs and team rooms) ────────────────────────────

        async function chatLoadRoomCrypto(room) {
            _roomCrypto = { mode: 'open', recipients: [], missing: [], changed: [], invalid: [] };
            if (room.room_type !== 'dm' && room.room_type !== 'team') { chatUpdateVaultBtn(); return; }
            _roomCrypto.mode = 'loading';
            chatUpdateVaultBtn();
            try {
                const data = await chatApi(`/v1/chat/keys?room=${encodeURIComponent(room.name)}`);
                if (!data || !data.encrypted) { _roomCrypto.mode = 'open'; return; }
                const prep = await ScChatE2ee.prepareRoom(data.members || [], _currentUserId, _identityKey);
                _roomCrypto = { mode: prep.status === 'ready' ? 'e2ee' : prep.status, ...prep };
                if (prep.status === 'ready') ScChatE2ee.pinRecipients(_currentUserId, prep.recipients);
            } catch (e) {
                _roomCrypto = { mode: 'invalid', recipients: [], missing: [], changed: [], invalid: [{ handle: 'keys', reason: e.message }] };
            } finally {
                chatUpdateVaultBtn();
            }
        }

        function chatShowCryptoInfo() {
            const c = _roomCrypto;
            document.getElementById('chat-crypto-panel')?.remove();
            const panel = document.createElement('div');
            panel.id = 'chat-crypto-panel';
            panel.style.cssText = 'position:fixed;inset:0;background:rgba(0,0,0,0.7);display:flex;align-items:center;justify-content:center;z-index:1000;';
            const box = document.createElement('div');
            box.style.cssText = 'background:#14101c;border:1px solid rgba(180,74,255,0.4);border-radius:8px;padding:24px;max-width:560px;width:92%;color:#ddd;font-size:0.85rem;line-height:1.5;';
            const h = document.createElement('h3');
            h.style.cssText = 'margin:0 0 12px;color:#fff;font-size:1rem;';
            const p = document.createElement('p');
            p.style.margin = '0 0 12px';
            const list = document.createElement('div');
            list.style.cssText = 'font-family:var(--font-mono);font-size:0.75rem;display:flex;flex-direction:column;gap:8px;margin-bottom:16px;';
            const line = (label, value, warn) => {
                const row = document.createElement('div');
                const b = document.createElement('div'); b.style.color = warn ? '#ff6b6b' : '#fff'; b.textContent = label;
                const v = document.createElement('div'); v.style.color = 'var(--text-secondary)'; v.textContent = value;
                row.append(b, v); list.appendChild(row);
            };
            if (c.mode === 'e2ee' || c.mode === 'changed') {
                h.textContent = c.mode === 'e2ee' ? 'End-to-end encrypted' : 'An encryption key changed';
                p.textContent = c.mode === 'e2ee'
                    ? 'Messages are encrypted on this device to each person below and signed by the sender. The server stores only ciphertext. To be sure nobody is in the middle, compare these fingerprints with each person another way (in person or on a call).'
                    : 'This can mean they reset their account or recovered it without their recovery phrase. It can also mean someone is trying to read this conversation. Check the new fingerprint with them another way before you accept it.';
                for (const r of c.recipients) {
                    const ch = c.changed.find(x => x.user_id === r.user_id);
                    line('@' + r.handle + (r.user_id === _currentUserId ? ' (you)' : '') + (ch ? ': NEW KEY' : ''), ScChatE2ee.formatFingerprint(r.fingerprint) + (ch ? '  (was ' + ScChatE2ee.formatFingerprint(ch.previous) + ')' : ''), !!ch);
                }
            } else if (c.mode === 'missing') {
                h.textContent = 'Not end-to-end encrypted';
                p.textContent = `${c.missing.map(x => '@' + x).join(', ')} ${c.missing.length > 1 ? 'have' : 'has'} no encryption key yet. A key is made the next time they sign in on the web app. Until then, messages here are stored readable by the server, as in an open room.`;
            } else if (c.mode === 'invalid') {
                h.textContent = 'A key did not check out';
                p.textContent = 'Sending is stopped so nothing goes to the wrong key.';
                for (const i of c.invalid) line('@' + i.handle, i.reason, true);
            } else if (c.mode === 'no_key') {
                h.textContent = 'Your key is locked';
                p.textContent = 'This conversation is end-to-end encrypted, and your key is unlocked only when you sign in with your password. Sign out and sign in again to read and send messages here.';
            }
            const buttons = document.createElement('div');
            buttons.style.cssText = 'display:flex;gap:8px;justify-content:flex-end;';
            const close = document.createElement('button');
            close.className = 'btn-secondary'; close.textContent = 'Close';
            close.addEventListener('click', () => panel.remove());
            if (c.mode === 'changed') {
                const accept = document.createElement('button');
                accept.className = 'btn-primary'; accept.textContent = 'I checked it: use the new key';
                accept.addEventListener('click', () => {
                    ScChatE2ee.pinRecipients(_currentUserId, c.recipients);
                    _roomCrypto = { ...c, mode: 'e2ee', changed: [] };
                    chatUpdateVaultBtn();
                    panel.remove();
                });
                buttons.append(close, accept);
            } else buttons.append(close);
            box.append(h, p, list, buttons);
            panel.appendChild(box);
            panel.addEventListener('click', e => { if (e.target === panel) panel.remove(); });
            document.body.appendChild(panel);
        }

        // Turns typed text into what is sent, for the room's mode. Throws with a
        // message for the user when it must not be sent.
        async function chatEncodeOutgoing(text) {
            const c = _roomCrypto;
            if (c.mode === 'e2ee') return ScChatE2ee.encrypt(text, c.recipients, _identityKey);
            if (c.mode === 'changed') throw new Error('An encryption key changed. Click ⚠ KEY CHANGED and check it first.');
            if (c.mode === 'invalid') throw new Error('A key did not check out, so sending is stopped. Click ⚠ KEY PROBLEM for details.');
            if (c.mode === 'no_key') throw new Error('Sign out and sign in again with your password to send end-to-end encrypted messages.');
            if (c.mode === 'loading') throw new Error('Still checking encryption keys. Try again in a moment.');
            if (c.mode === 'open' && _vaultKey) return chatEncrypt(text);
            return text;
        }

        function chatSendErrorText(code) {
            return {
                end_to_end_required: 'This conversation is end-to-end encrypted, so plain messages are refused. Reload the page and try again.',
                message_too_long: 'That message is too long (2000 characters at most).',
                content_required: 'Type a message first.',
            }[code] || code;
        }

        async function chatSenderKey(msg) {
            const r = _roomCrypto.recipients.find(x => x.user_id === msg.user_id);
            if (r) return r.key;
            const handle = String(msg.nick || '').toLowerCase();
            if (!handle) return null;
            if (_senderKeys.has(handle)) return _senderKeys.get(handle);
            try {
                const resp = await fetch(`${API_BASE}/v1/identity/lookup?handle=${encodeURIComponent(handle)}`);
                if (!resp.ok) return null;
                const data = await resp.json();
                const { key } = await ScChatE2ee.readMemberKey({ handle, fingerprint: data.fingerprint, public_key: data.public_key });
                _senderKeys.set(handle, key);
                return key;
            } catch { return null; }
        }

        async function chatShowDecrypted(el, msg) {
            const body = el.querySelector('.msg-body');
            if (!body) return;
            if (!_identityKey) { body.textContent = '[end-to-end encrypted: sign in with your password to read it]'; return; }
            try {
                const { text, verified } = await ScChatE2ee.decrypt(msg.content, _identityKey, await chatSenderKey(msg));
                body.innerHTML = chatFormatContent(escapeHtml(text));
                if (verified !== true) {
                    const warn = document.createElement('div');
                    warn.style.cssText = 'font-size:0.65rem;color:#ff6b6b;margin-top:4px;';
                    warn.textContent = verified === false
                        ? '⚠ Could not confirm this came from @' + (msg.nick || '?') + ': the signature does not match their key.'
                        : '⚠ Sender not verified: their key could not be found.';
                    body.appendChild(warn);
                }
            } catch {
                body.textContent = '[end-to-end encrypted, but not to your current key]';
            }
        }

        // ─── Room loading + messaging ─────────────────────────────────────────────

        async function chatLoadRooms() {
            if (!chatRequireAuth()) return;
            try {
                const data = await chatApi('/v1/chat/rooms');
                if (!data) return;
                const roomsDiv = document.getElementById('chat-rooms');
                roomsDiv.innerHTML = '';
                if (!data.rooms?.length) {
                    roomsDiv.innerHTML = '<div style="padding:12px;font-size:0.75rem;color:var(--text-secondary);">No rooms yet</div>';
                    return;
                }
                for (const room of data.rooms) {
                    const btn = document.createElement('button');
                    btn.style.cssText = 'width:100%;text-align:left;padding:12px;background:rgba(180,74,255,0.06);border:1px solid rgba(180,74,255,0.2);color:#fff;border-radius:4px;margin-bottom:8px;cursor:pointer;font-size:0.85rem;';
                    const topicHtml = room.topic ? `<div style="font-size:0.62rem;color:var(--text-secondary);margin-top:2px;opacity:0.8;">${escapeHtml(room.topic)}</div>` : '';
                    btn.innerHTML = `<div style="font-weight:600;">${escapeHtml(room.display_name || room.name)}</div><div style="font-size:0.65rem;color:var(--text-secondary);margin-top:2px;">#${escapeHtml(room.name)}</div>${topicHtml}`;
                    btn.onclick = () => chatSelectRoom(room);
                    roomsDiv.appendChild(btn);
                }
            } catch (e) {
                console.error('chatLoadRooms:', e);
                document.getElementById('chat-rooms').innerHTML = '<div style="padding:12px;font-size:0.75rem;color:var(--accent-secondary);">Error loading rooms</div>';
            }
        }

        function chatFormatContent(content) {
            // Render [attachment:key:filename] tokens as download links
            return content.replace(/\[attachment:([^\]:]+):([^\]]*)\]/g, (_, key, name) => {
                const url = `${API_BASE}/v1/files/${encodeURIComponent(key)}?key=${encodeURIComponent(_sessionApiKey)}`;
                const safeName = escapeHtml(name || 'file');
                return `<a href="${url}" target="_blank" rel="noopener" download="${safeName}" style="display:inline-flex;align-items:center;gap:6px;padding:4px 10px;background:rgba(180,74,255,0.12);border:1px solid rgba(180,74,255,0.3);border-radius:4px;color:var(--accent-primary);text-decoration:none;font-size:0.8rem;">📎 ${safeName}</a>`;
            });
        }

        function chatRenderMessage(msg, prepend = false) {
            const msgDiv = document.getElementById('chat-messages');
            const empty = msgDiv.querySelector('[data-empty]');
            if (empty) empty.remove();
            let content = msg.content;
            // Decrypt inline — if vault locked, show placeholder
            const e2ee = ScChatE2ee.isE2ee(content);
            if (e2ee) content = null; // decrypted below
            else if (chatIsEncrypted(content)) {
                content = _vaultKey ? null : '[encrypted with a room password: set it to read]'; // async decrypt handled below
            }
            const time = new Date(msg.created_at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
            const el = document.createElement('div');
            el.className = 'chat-msg-wrap';
            el.dataset.msgId = msg.id;
            el.dataset.msgTs = String(new Date(msg.created_at).getTime());
            el.dataset.msgNick = msg.nick || '';
            el.style.cssText = 'display:flex;gap:12px;padding:8px 0;border-bottom:1px solid rgba(180,74,255,0.1);position:relative;';
            const bodyHtml = content !== null ? chatFormatContent(escapeHtml(content)) : '…';
            el.innerHTML = `
                <div style="flex-shrink:0;">
                    <div style="width:28px;height:28px;background:var(--accent-primary);border-radius:50%;display:flex;align-items:center;justify-content:center;font-size:0.65rem;font-weight:700;color:#000;">${escapeHtml((msg.nick||'?')[0].toUpperCase())}</div>
                </div>
                <div style="flex:1;min-width:0;">
                    <div style="display:flex;gap:12px;align-items:baseline;margin-bottom:4px;">
                        <div style="font-weight:600;color:#fff;font-size:0.85rem;">${escapeHtml(msg.nick||'unknown')}</div>
                        <div style="font-size:0.65rem;color:var(--text-secondary);">${time}</div>
                    </div>
                    <div class="msg-body" style="color:var(--text-secondary);word-wrap:break-word;white-space:pre-wrap;">${bodyHtml}</div>
                    <div class="msg-reactions" data-msg-id="${msg.id}"></div>
                </div>
                <button class="msg-react-btn" title="React" data-on-click="chatToggleEmojiPicker(event,this.dataset.arg)" data-arg="${escapeHtml(String(msg.id))}">+😀</button>`;
            if (e2ee) chatShowDecrypted(el, msg);
            else if (chatIsEncrypted(msg.content) && _vaultKey) {
                chatDecrypt(msg.content).then(plain => {
                    const body = el.querySelector('.msg-body');
                    if (body) body.innerHTML = chatFormatContent(escapeHtml(plain));
                });
            }
            if (msg.reactions && Object.keys(msg.reactions).length) {
                chatRenderReactions(msg.id, msg.reactions, el);
            }
            if (prepend) msgDiv.prepend(el); else msgDiv.appendChild(el);
            if (!prepend) msgDiv.scrollTop = msgDiv.scrollHeight;
        }

        const _REACTION_EMOJIS = ['👍','❤️','😂','🔥','💀','👀'];

        function chatToggleEmojiPicker(evt, msgId) {
            evt.stopPropagation();
            // Close any existing picker
            document.querySelectorAll('.emoji-picker-panel').forEach(p => p.remove());
            const btn = evt.currentTarget;
            const panel = document.createElement('div');
            panel.className = 'emoji-picker-panel';
            for (const emoji of _REACTION_EMOJIS) {
                const eb = document.createElement('button');
                eb.textContent = emoji;
                eb.title = emoji;
                eb.onclick = (e) => {
                    e.stopPropagation();
                    chatSendReaction(msgId, emoji);
                    panel.remove();
                };
                panel.appendChild(eb);
            }
            btn.parentElement.appendChild(panel);
            const close = () => { panel.remove(); document.removeEventListener('click', close); };
            setTimeout(() => document.addEventListener('click', close), 0);
        }

        function chatSendReaction(msgId, emoji) {
            if (_chatWs?.readyState === WebSocket.OPEN) {
                _chatWs.send(JSON.stringify({ type: 'react', message_id: msgId, emoji }));
            }
        }

        function chatUpdateReadMarker() {
            if (!_myNick || !_dmPartnerReadAt) return;
            const partnerTime = new Date(_dmPartnerReadAt).getTime();
            const msgDiv = document.getElementById('chat-messages');
            if (!msgDiv) return;
            // Remove existing markers
            msgDiv.querySelectorAll('.dm-read-marker').forEach(m => m.remove());
            // Find last message I sent that partner has seen
            let lastRead = null;
            for (const el of msgDiv.querySelectorAll('.chat-msg-wrap')) {
                const ts = parseInt(el.dataset.msgTs || '0', 10);
                if (el.dataset.msgNick === _myNick && ts <= partnerTime) lastRead = el;
            }
            if (!lastRead) return;
            const marker = document.createElement('div');
            marker.className = 'dm-read-marker';
            marker.textContent = '✓✓ Read';
            marker.style.cssText = 'font-size:0.62rem;color:var(--accent-primary);text-align:right;padding:1px 0 3px;opacity:0.75;font-family:var(--font-mono);letter-spacing:0.5px;';
            lastRead.appendChild(marker);
        }

        function chatRenderReactions(msgId, reactions, container) {
            const root = container || document.querySelector(`[data-msg-id="${msgId}"]`);
            if (!root) return;
            const bar = root.querySelector(`.msg-reactions[data-msg-id="${msgId}"]`);
            if (!bar) return;
            bar.innerHTML = '';
            for (const [emoji, count] of Object.entries(reactions)) {
                if (!count) continue;
                const pill = document.createElement('button');
                pill.className = 'reaction-pill';
                pill.title = `React with ${emoji}`;
                pill.innerHTML = `${emoji} <span class="r-count">${count}</span>`;
                pill.onclick = () => chatSendReaction(msgId, emoji);
                bar.appendChild(pill);
            }
        }

        function chatConnectWs(room) {
            if (_chatWs) { try { _chatWs.close(); } catch {} }
            const wsUrl = `wss://api.shadowcypher.site/v1/chat/ws?room=${encodeURIComponent(room.name)}&key=${encodeURIComponent(_sessionApiKey)}`;
            const ws = new WebSocket(wsUrl);
            _chatWs = ws;

            ws.onopen = () => {
                _wsReconnectAttempts = 0;
                chatHideReconnectBanner();
                document.getElementById('chat-input').disabled = false;
                document.getElementById('chat-send').disabled = false;
                document.getElementById('chat-attach-btn').disabled = false;
                // Mark DM as read immediately on connect
                if (_currentRoom?.room_type === 'dm') {
                    ws.send(JSON.stringify({ type: 'read' }));
                }
            };

            ws.onmessage = async (evt) => {
                let data;
                try { data = JSON.parse(evt.data); } catch { return; }

                if (data.type === 'history') {
                    const msgDiv = document.getElementById('chat-messages');
                    msgDiv.innerHTML = '';
                    if (!data.messages?.length) {
                        const el = document.createElement('div');
                        el.dataset.empty = '1';
                        el.style.cssText = 'text-align:center;color:var(--text-secondary);font-size:0.75rem;padding:20px;';
                        el.textContent = 'No messages yet. Start the conversation!';
                        msgDiv.appendChild(el);
                    } else {
                        for (const msg of data.messages) chatRenderMessage(msg);
                    }
                } else if (data.type === 'error') {
                    showToast('Send failed: ' + chatSendErrorText(data.message), 'error');
                } else if (data.type === 'message') {
                    chatRenderMessage(data);
                } else if (data.type === 'reactions') {
                    chatRenderReactions(data.message_id, data.reactions || {});
                } else if (data.type === 'read_receipt') {
                    if (_myNick && data.nick && data.nick !== _myNick) {
                        _dmPartnerReadAt = data.last_read_at;
                        chatUpdateReadMarker();
                    }
                } else if (data.type === 'read_receipts') {
                    for (const r of (data.receipts || [])) {
                        if (_myNick && r.nick && r.nick !== _myNick) {
                            _dmPartnerReadAt = r.last_read_at;
                        }
                    }
                    chatUpdateReadMarker();
                } else if (data.type === 'presence') {
                    if (data.online) _onlineCount++; else _onlineCount = Math.max(0, _onlineCount - 1);
                    document.getElementById('chat-online-count').innerText = _onlineCount;
                }
            };

            ws.onerror = () => {
                chatLoadMessagesPoll(); // one-shot REST load while waiting for reconnect
            };

            ws.onclose = () => {
                document.getElementById('chat-input').disabled = true;
                document.getElementById('chat-send').disabled = true;
                document.getElementById('chat-attach-btn').disabled = true;
                if (_chatWs === ws && _currentRoom) {
                    const delay = Math.min(1000 * Math.pow(2, _wsReconnectAttempts), 30000);
                    _wsReconnectAttempts++;
                    chatShowReconnectBanner(delay);
                    setTimeout(() => {
                        if (_currentRoom && _chatWs === ws) chatConnectWs(_currentRoom);
                    }, delay);
                }
            };

            // Keep-alive ping every 25s
            const ping = setInterval(() => {
                if (ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify({ type: 'ping' }));
                else clearInterval(ping);
            }, 25000);
        }

        async function chatLoadMessagesPoll() {
            if (!_currentRoom) return;
            try {
                const data = await chatApi(`/v1/chat/messages?room=${encodeURIComponent(_currentRoom.name)}&limit=50`);
                if (!data) return;
                const msgDiv = document.getElementById('chat-messages');
                msgDiv.innerHTML = '';
                if (!data.messages?.length) {
                    const el = document.createElement('div');
                    el.dataset.empty = '1';
                    el.style.cssText = 'text-align:center;color:var(--text-secondary);font-size:0.75rem;padding:20px;';
                    el.textContent = 'No messages yet. Start the conversation!';
                    msgDiv.appendChild(el);
                } else {
                    for (const msg of data.messages) chatRenderMessage(msg);
                }
            } catch (e) { console.error('chatLoadMessagesPoll:', e); }
        }

        async function chatSelectRoom(room) {
            _wsReconnectAttempts = 0;
            chatHideReconnectBanner();
            _currentRoom = room;
            _dmPartnerReadAt = null;
            _onlineCount = 0;
            document.getElementById('chat-room-name').innerText = room.display_name || room.name;
            const desc = room.topic ? room.topic : `#${room.name}`;
            document.getElementById('chat-room-desc').innerText = desc;
            document.getElementById('chat-messages').innerHTML = '<div style="text-align:center;color:var(--text-secondary);font-size:0.75rem;padding:20px;">Connecting…</div>';
            document.getElementById('chat-input').disabled = true;
            document.getElementById('chat-send').disabled = true;
            document.getElementById('chat-online-count').innerText = '0';
            // Show settings gear only for rooms the current user owns
            const settingsBtn = document.getElementById('chat-room-settings-btn');
            const isOwner = room.room_type === 'public' && room.created_by && _currentUserId && room.created_by === _currentUserId;
            settingsBtn.style.display = isOwner ? 'block' : 'none';
            await chatLoadRoomCrypto(room);
            if (_currentRoom !== room) return; // another room was picked meanwhile
            chatConnectWs(room);
        }

        async function chatSendMessage() {
            if (!_currentRoom || !chatRequireAuth()) return;
            const input = document.getElementById('chat-input');
            const text = input.value.trim();
            if (!text) return;
            const btn = document.getElementById('chat-send');
            btn.disabled = true;
            btn.innerText = (_roomCrypto.mode === 'e2ee' || _vaultKey) ? 'ENCRYPTING…' : 'SENDING…';
            try {
                const content = await chatEncodeOutgoing(text);
                if (_chatWs?.readyState === WebSocket.OPEN) {
                    _chatWs.send(JSON.stringify({ type: 'message', content }));
                } else {
                    await chatApi('/v1/chat/send', 'POST', { room: _currentRoom.name, content });
                    await chatLoadMessagesPoll();
                }
                input.value = '';
            } catch (e) {
                showToast('Send failed: ' + chatSendErrorText(e.message), 'error');
            } finally {
                btn.disabled = false;
                btn.innerText = 'SEND';
                input.focus();
            }
        }

        // Send on Enter key
        document.addEventListener('DOMContentLoaded', () => {
            document.getElementById('chat-input')?.addEventListener('keydown', e => {
                if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); chatSendMessage(); }
            });
        });

        // Mark DM as read when user comes back to the tab
        document.addEventListener('visibilitychange', () => {
            if (!document.hidden && _currentRoom?.room_type === 'dm' && _chatWs?.readyState === WebSocket.OPEN) {
                _chatWs.send(JSON.stringify({ type: 'read' }));
            }
        });

        // ── Room creation ─────────────────────────────────────────────────────────

        function chatCreateRoom() {
            if (!chatRequireAuth()) return;
            document.getElementById('cr-name').value = '';
            document.getElementById('cr-display').value = '';
            document.getElementById('cr-topic').value = '';
            document.getElementById('cr-error').style.display = 'none';
            document.getElementById('cr-submit-btn').disabled = false;
            document.getElementById('cr-submit-btn').textContent = 'CREATE';
            const modal = document.getElementById('chat-create-room-modal');
            modal.style.display = 'flex';
            setTimeout(() => document.getElementById('cr-name').focus(), 50);
        }

        function chatHideCreateRoom() {
            document.getElementById('chat-create-room-modal').style.display = 'none';
        }

        async function chatSubmitCreateRoom() {
            const name    = document.getElementById('cr-name').value.trim();
            const display = document.getElementById('cr-display').value.trim();
            const topic   = document.getElementById('cr-topic').value.trim();
            const errEl   = document.getElementById('cr-error');
            const btn     = document.getElementById('cr-submit-btn');

            if (!name || name.length < 2) { errEl.textContent = 'Room ID must be at least 2 characters'; errEl.style.display = 'block'; return; }
            if (/^(global|dm|team-)/.test(name)) { errEl.textContent = 'That name is reserved'; errEl.style.display = 'block'; return; }

            btn.disabled = true; btn.textContent = 'CREATING…';
            errEl.style.display = 'none';
            try {
                const data = await chatApi('/v1/chat/rooms', 'POST', {
                    name,
                    display_name: display || `#${name}`,
                    topic: topic || undefined,
                });
                if (!data) return;
                chatHideCreateRoom();
                showToast(`Room #${name} created!`, 'success');
                await chatLoadRooms();
                if (data.room) chatSelectRoom({ ...data.room, display_name: data.room.display_name || `#${name}` });
            } catch (e) {
                const msg = e?.message || 'Failed to create room';
                errEl.textContent = msg === 'room_exists' ? 'A room with that name already exists' : msg;
                errEl.style.display = 'block';
            } finally {
                btn.disabled = false; btn.textContent = 'CREATE';
            }
        }

        // ── Room settings (owner only) ────────────────────────────────────────────

        function chatShowRoomSettings() {
            if (!_currentRoom) return;
            document.getElementById('rs-room-slug').textContent = `#${_currentRoom.name}`;
            document.getElementById('rs-display').value = _currentRoom.display_name || '';
            document.getElementById('rs-topic').value = _currentRoom.topic || '';
            document.getElementById('rs-error').style.display = 'none';
            document.getElementById('rs-submit-btn').disabled = false;
            document.getElementById('rs-submit-btn').textContent = 'SAVE';
            document.getElementById('chat-room-settings-modal').style.display = 'flex';
        }

        function chatHideRoomSettings() {
            document.getElementById('chat-room-settings-modal').style.display = 'none';
        }

        async function chatSubmitRoomSettings() {
            if (!_currentRoom) return;
            const display = document.getElementById('rs-display').value.trim();
            const topic   = document.getElementById('rs-topic').value.trim();
            const errEl   = document.getElementById('rs-error');
            const btn     = document.getElementById('rs-submit-btn');

            btn.disabled = true; btn.textContent = 'SAVING…';
            errEl.style.display = 'none';
            try {
                const data = await chatApi(`/v1/chat/rooms/${encodeURIComponent(_currentRoom.name)}`, 'PATCH', { display_name: display, topic });
                if (!data) return;
                chatHideRoomSettings();
                _currentRoom.display_name = display;
                _currentRoom.topic = topic;
                document.getElementById('chat-room-name').innerText = display || _currentRoom.name;
                document.getElementById('chat-room-desc').innerText = topic ? `${topic}` : `#${_currentRoom.name}`;
                showToast('Room updated', 'success');
                chatLoadRooms();
            } catch (e) {
                errEl.textContent = e?.message || 'Update failed';
                errEl.style.display = 'block';
            } finally {
                btn.disabled = false; btn.textContent = 'SAVE';
            }
        }

        async function chatDeleteRoom() {
            if (!_currentRoom) return;
            if (!confirm(`Delete #${_currentRoom.name}? This cannot be undone.`)) return;
            chatHideRoomSettings();
            try {
                await chatApi(`/v1/chat/rooms/${encodeURIComponent(_currentRoom.name)}`, 'DELETE');
                showToast(`#${_currentRoom.name} deleted`, 'success');
                _currentRoom = null;
                document.getElementById('chat-room-name').innerText = 'Select a room';
                document.getElementById('chat-room-desc').innerText = 'No room selected';
                document.getElementById('chat-room-settings-btn').style.display = 'none';
                if (_chatWs) { _chatWs.close(); _chatWs = null; }
                chatLoadRooms();
            } catch (e) {
                showToast(e?.message || 'Delete failed', 'error');
            }
        }

        async function chatLoadDms() {
            if (!_sessionApiKey) return;
            try {
                const data = await chatApi('/v1/chat/dm');
                if (!data) return;
                const dmsDiv = document.getElementById('chat-dms');
                if (!data.dms?.length) {
                    dmsDiv.innerHTML = '<div style="padding:12px;font-size:0.75rem;color:var(--text-secondary);">No DMs yet</div>';
                    return;
                }
                dmsDiv.innerHTML = '';
                for (const dm of data.dms) {
                    const btn = document.createElement('button');
                    btn.style.cssText = 'width:100%;text-align:left;padding:10px 12px;background:rgba(0,242,255,0.04);border:1px solid rgba(0,242,255,0.15);color:#fff;border-radius:4px;margin-bottom:6px;cursor:pointer;font-size:0.82rem;';
                    btn.innerHTML = `<div style="font-weight:600;color:#00f2ff;">${escapeHtml(dm.display_name)}</div>`;
                    btn.onclick = () => chatSelectRoom(dm);
                    dmsDiv.appendChild(btn);
                }
            } catch (e) {
                console.error('chatLoadDms:', e);
            }
        }

        async function chatOpenDm() {
            if (!chatRequireAuth()) return;
            const handle = prompt('Enter the handle of the user to message (without @):');
            if (!handle) return;
            const cleaned = handle.trim().toLowerCase().replace(/[^a-z0-9_-]/g, '');
            if (!cleaned) { showToast('Invalid handle.', 'warning'); return; }
            try {
                const data = await chatApi('/v1/chat/dm/open', 'POST', { handle: cleaned });
                if (!data?.ok) { showToast(data?.error || 'Could not open DM.', 'error'); return; }
                await chatLoadDms();
                // Auto-select the newly opened DM
                chatSelectRoom({ name: data.room, display_name: data.display, room_type: 'dm' });
            } catch (e) {
                showToast('Error: ' + e.message, 'error');
            }
        }

        async function chatHandleFileSelect(input) {
            const file = input.files?.[0];
            if (!file) return;
            input.value = '';  // reset so same file can be re-selected
            if (file.size > 10 * 1024 * 1024) { showToast('File too large (max 10 MB)', 'warning'); return; }
            if (!_currentRoom || !chatRequireAuth()) return;
            if (_roomCrypto.mode === 'e2ee' && !confirm('The file itself is not end-to-end encrypted: only its link is. The server can read the file. Send it anyway?')) return;

            const btn = document.getElementById('chat-attach-btn');
            const origText = btn.innerHTML;
            btn.disabled = true;
            btn.innerHTML = '⏳';

            try {
                const form = new FormData();
                form.append('file', file);
                const res = await fetch(API_BASE + '/v1/files/upload', {
                    method: 'POST',
                    headers: { Authorization: `Bearer ${_sessionApiKey}` },
                    body: form,
                });
                const data = await res.json();
                if (!data.ok) { showToast('Upload failed: ' + (data.error || 'unknown error'), 'error'); return; }

                // Send attachment token as a chat message
                const token = `[attachment:${data.key}:${data.name}]`;
                const content = await chatEncodeOutgoing(token);
                if (_chatWs?.readyState === WebSocket.OPEN) {
                    _chatWs.send(JSON.stringify({ type: 'message', content }));
                } else {
                    await chatApi('/v1/chat/send', 'POST', { room: _currentRoom.name, content });
                    await chatLoadMessagesPoll();
                }
            } catch (e) {
                showToast('Upload error: ' + e.message, 'error');
            } finally {
                btn.disabled = false;
                btn.innerHTML = origText;
            }
        }

        // ─── Shadow Mail ──────────────────────────────────────────────────────────

        let _mailFolder = 'inbox';  // 'inbox' | 'sent'
        let _mailMessages = [];
        let _mailSelectedId = null;
        let _mailSelected = null;

        async function mailCallApi(method, path, body) {
            const opts = { method, headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${_sessionApiKey}` } };
            if (body) opts.body = JSON.stringify(body);
            const resp = await fetch(`${API_BASE}${path}`, opts);
            if (resp.status === 401) { showToast('Session expired — sign in again.', 'warning'); return null; }
            const data = await resp.json().catch(() => ({}));
            if (!resp.ok) throw new Error(data.error || `HTTP ${resp.status}`);
            return data;
        }

        function mailFmtDate(iso) {
            if (!iso) return '';
            try {
                const d = new Date(iso);
                const now = new Date();
                if (d.toDateString() === now.toDateString()) return d.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
                return d.toLocaleDateString([], { month: 'short', day: 'numeric' });
            } catch { return ''; }
        }

        function mailSetFolder(folder) {
            _mailFolder = folder;
            ['inbox','sent'].forEach(f => {
                const btn = document.getElementById(`mail-tab-${f}`);
                if (btn) { btn.style.background = f === folder ? 'var(--accent-primary)' : 'transparent'; btn.style.color = f === folder ? '#000' : '#888'; btn.style.border = f === folder ? 'none' : '1px solid #333'; }
            });
            mailLoadList();
        }

        async function mailLoadList(q = '') {
            const list = document.getElementById('mail-list');
            if (!list) return;
            if (!_sessionApiKey) { list.innerHTML = '<div style="text-align:center;color:var(--text-secondary);font-size:0.75rem;padding:30px 16px;">Sign in to access Shadow Mail</div>'; return; }
            list.innerHTML = '<div style="text-align:center;color:#444;font-size:0.7rem;padding:20px;">Loading…</div>';
            try {
                const params = new URLSearchParams({ limit: '50' });
                if (q) params.set('q', q);
                const data = await mailCallApi('GET', `/v1/mail/inbox?${params}`);
                if (!data) return;
                let msgs = data.messages || [];
                if (_mailFolder === 'sent') msgs = msgs.filter(m => m.direction === 'outbound');
                else msgs = msgs.filter(m => m.direction === 'inbound');
                _mailMessages = msgs;

                // Update unread badge
                const unread = msgs.filter(m => !m.is_read && m.direction === 'inbound').length;
                const badge = document.getElementById('mail-unread-badge');
                if (badge) { badge.textContent = unread || ''; badge.style.display = unread ? 'inline' : 'none'; }

                if (!msgs.length) { list.innerHTML = `<div style="text-align:center;color:#444;font-size:0.72rem;padding:30px 16px;">${q ? 'No results.' : _mailFolder === 'sent' ? 'No sent messages.' : 'Inbox empty.'}</div>`; return; }
                list.innerHTML = '';
                msgs.forEach(msg => {
                    const el = document.createElement('div');
                    el.style.cssText = `padding:12px 16px;border-bottom:1px solid rgba(255,255,255,0.04);cursor:pointer;transition:background 0.1s;${_mailSelectedId === msg.id ? 'background:rgba(180,74,255,0.1);' : ''}`;
                    el.onmouseenter = () => { if (_mailSelectedId !== msg.id) el.style.background = 'rgba(180,74,255,0.04)'; };
                    el.onmouseleave = () => { if (_mailSelectedId !== msg.id) el.style.background = ''; };
                    const from = _mailFolder === 'sent' ? msg.to_addr : msg.from_addr;
                    const fromShort = from.replace(/^[^<]*<([^>]+)>$/, '$1');
                    el.innerHTML = `
                        <div style="display:flex;justify-content:space-between;align-items:baseline;gap:6px;margin-bottom:4px;">
                            <span style="font-size:0.78rem;color:${!msg.is_read && _mailFolder==='inbox'?'#fff':'#888'};font-weight:${!msg.is_read && _mailFolder==='inbox'?'600':'400'};white-space:nowrap;overflow:hidden;text-overflow:ellipsis;flex:1;">${escapeHtml(fromShort)}</span>
                            <span style="font-size:0.65rem;color:#444;flex-shrink:0;">${mailFmtDate(msg.received_at)}</span>
                        </div>
                        <div style="font-size:0.76rem;color:${!msg.is_read && _mailFolder==='inbox'?'#ddd':'#666'};white-space:nowrap;overflow:hidden;text-overflow:ellipsis;">${escapeHtml(msg.subject || '(no subject)')}</div>
                        ${!msg.is_read && _mailFolder==='inbox' ? '<span style="display:inline-block;width:6px;height:6px;background:var(--accent-primary);border-radius:50%;margin-top:4px;"></span>' : ''}
                    `;
                    el.onclick = () => mailOpenMessage(msg.id);
                    list.appendChild(el);
                });
            } catch (e) { list.innerHTML = `<div style="padding:16px;color:var(--critical);font-size:0.72rem;">${escapeHtml(e.message)}</div>`; }
        }

        function mailSearch(q) {
            clearTimeout(window._mailSearchTimer);
            window._mailSearchTimer = setTimeout(() => mailLoadList(q.trim()), 300);
        }

        async function mailOpenMessage(id) {
            _mailSelectedId = id;
            // Highlight selected row
            document.querySelectorAll('#mail-list > div').forEach(el => { el.style.background = ''; });
            const placeholder = document.getElementById('mail-reader-placeholder');
            const reader = document.getElementById('mail-reader');
            if (placeholder) placeholder.style.display = 'none';
            if (reader) reader.style.display = 'flex';
            document.getElementById('mail-reader-subject').textContent = 'Loading…';
            document.getElementById('mail-reader-from').textContent = '';
            document.getElementById('mail-reader-to').textContent = '';
            document.getElementById('mail-reader-date').textContent = '';
            document.getElementById('mail-reader-body').textContent = '';
            try {
                const msg = await mailCallApi('GET', `/v1/mail/${id}`);
                if (!msg) return;
                _mailSelected = msg;
                document.getElementById('mail-reader-subject').textContent = msg.subject || '(no subject)';
                document.getElementById('mail-reader-from').textContent = msg.from_addr || '';
                document.getElementById('mail-reader-to').textContent = msg.to_addr || '';
                document.getElementById('mail-reader-date').textContent = msg.received_at ? new Date(msg.received_at).toLocaleString() : '';
                const bodyEl = document.getElementById('mail-reader-body');
                if (msg.body_pgp) {
                    // Sealed to this account's identity key (mail_crypto.ts); only the unlocked key opens it.
                    if (!_identityKey) {
                        bodyEl.style.padding = '24px';
                        bodyEl.textContent = 'This message is encrypted to your key. Sign out and sign in again with your password to unlock your key and read it.';
                        return;
                    }
                    try {
                        const sealed = await openpgp.readMessage({ armoredMessage: msg.body_pgp });
                        const { data } = await openpgp.decrypt({ message: sealed, decryptionKeys: _identityKey });
                        const opened = JSON.parse(data);
                        msg.body_text = typeof opened.text === 'string' ? opened.text : null;
                        msg.body_html = typeof opened.html === 'string' ? opened.html : null;
                    } catch (e) {
                        bodyEl.style.padding = '24px';
                        bodyEl.textContent = 'This message is encrypted to a key this session does not hold, so it cannot be opened here.';
                        return;
                    }
                }
                if (msg.body_html) {
                    const iframe = document.createElement('iframe');
                    iframe.sandbox = '';
                    iframe.style.cssText = 'width:100%;flex:1;border:none;background:#fff;';
                    bodyEl.innerHTML = '';
                    bodyEl.style.padding = '0';
                    bodyEl.appendChild(iframe);
                    iframe.srcdoc = msg.body_html;
                } else {
                    bodyEl.style.padding = '24px';
                    bodyEl.textContent = msg.body_text || '(no body)';
                }
                // Refresh list to show as read
                const searchQ = document.getElementById('mail-search-input')?.value?.trim() || '';
                mailLoadList(searchQ);
            } catch (e) { document.getElementById('mail-reader-subject').textContent = `Error: ${e.message}`; }
        }

        function mailShowCompose() {
            if (!_sessionApiKey) { showToast('Sign in first.', 'warning'); return; }
            document.getElementById('mail-compose-to').value = '';
            document.getElementById('mail-compose-subject').value = '';
            document.getElementById('mail-compose-body').value = '';
            const modal = document.getElementById('mail-compose-modal');
            modal.style.display = 'flex';
            setTimeout(() => document.getElementById('mail-compose-to').focus(), 50);
        }

        function mailHideCompose() { document.getElementById('mail-compose-modal').style.display = 'none'; }

        async function mailSend() {
            const to      = document.getElementById('mail-compose-to').value.trim();
            const subject = document.getElementById('mail-compose-subject').value.trim();
            const text    = document.getElementById('mail-compose-body').value.trim();
            if (!to || !subject) { showToast('To and Subject are required.', 'warning'); return; }
            const btn = document.querySelector('#mail-compose-modal .btn-primary');
            btn.disabled = true; btn.textContent = 'SENDING…';
            try {
                const res = await mailCallApi('POST', '/v1/mail/send', { to, subject, text });
                if (!res) return;
                mailHideCompose();
                showToast(res.internal ? 'Delivered to their ShadowCypher inbox.' : 'Email sent.', 'success');
                if (_mailFolder === 'sent') mailLoadList();
            } catch (e) {
                showToast(e.message === 'recipient_not_found' ? `No ShadowCypher user at ${to}.` : `Send failed: ${e.message}`, 'error');
            }
            finally { btn.disabled = false; btn.textContent = 'SEND'; }
        }

        function mailReply() {
            if (!_mailSelected) return;
            document.getElementById('mail-reply-title').textContent = `// REPLY TO ${_mailSelected.from_addr}`;
            document.getElementById('mail-reply-body').value = '';
            const modal = document.getElementById('mail-reply-modal');
            modal.style.display = 'flex';
            setTimeout(() => document.getElementById('mail-reply-body').focus(), 50);
        }

        function mailHideReply() { document.getElementById('mail-reply-modal').style.display = 'none'; }

        async function mailSendReply() {
            if (!_mailSelected) return;
            const text = document.getElementById('mail-reply-body').value.trim();
            if (!text) { showToast('Reply body is required.', 'warning'); return; }
            const btn = document.querySelector('#mail-reply-modal .btn-primary');
            btn.disabled = true; btn.textContent = 'SENDING…';
            try {
                await mailCallApi('POST', `/v1/mail/${_mailSelected.id}/reply`, { text });
                mailHideReply();
                showToast('Reply sent.', 'success');
            } catch (e) { showToast(`Reply failed: ${e.message}`, 'error'); }
            finally { btn.disabled = false; btn.textContent = 'SEND REPLY'; }
        }

        async function mailDelete() {
            if (!_mailSelectedId) return;
            if (!confirm(`Delete this message?`)) return;
            try {
                await mailCallApi('DELETE', `/v1/mail/${_mailSelectedId}`);
                _mailSelectedId = null;
                _mailSelected = null;
                document.getElementById('mail-reader-placeholder').style.display = 'flex';
                document.getElementById('mail-reader').style.display = 'none';
                showToast('Message deleted.', 'success');
                mailLoadList(document.getElementById('mail-search-input')?.value?.trim() || '');
            } catch (e) { showToast(`Delete failed: ${e.message}`, 'error'); }
        }

        // Poll for unread count even when mail page isn't active
        async function mailPollUnread() {
            if (!_sessionApiKey) return;
            try {
                const data = await callApi('/v1/mail/count');
                if (!data) return;
                const badge = document.getElementById('mail-unread-badge');
                if (badge) { badge.textContent = data.unread || ''; badge.style.display = data.unread ? 'inline' : 'none'; }
            } catch { /* non-critical */ }
        }
        setInterval(mailPollUnread, 60_000);

        // ─── Chat page nav init ───────────────────────────────────────────────────

        const _origNavTo = navTo;
        window.navTo = async function(pageId, el) {
            await _origNavTo.call(this, pageId, el);
            if (pageId === 'chat') {
                if (!_sessionApiKey) {
                    cliPrint('Sign in to use encrypted chat.', 'var(--warning)');
                    await _origNavTo.call(this, 'account', document.getElementById('nav-account'));
                    return;
                }
                chatLoadRooms();
                chatLoadDms();
            }
            if (pageId === 'mail') {
                if (!_sessionApiKey) {
                    showToast('Sign in to access Shadow Mail.', 'warning');
                    await _origNavTo.call(this, 'account', document.getElementById('nav-account'));
                    return;
                }
                mailLoadList();
            }
            if (pageId === 'drive') {
                if (!_sessionApiKey) {
                    showToast('Sign in to access Shadow Drive.', 'warning');
                    await _origNavTo.call(this, 'account', document.getElementById('nav-account'));
                    return;
                }
                driveLoad();
            }
        };
    
