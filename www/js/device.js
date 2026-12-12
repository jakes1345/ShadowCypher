        const SUPABASE_URL = 'https://umruqwvyipylfslwwozj.supabase.co';
        const SUPABASE_ANON_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InVtcnVxd3Z5aXB5bGZzbHd3b3pqIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzcyNDY1NzYsImV4cCI6MjA5MjgyMjU3Nn0.KSjgi54wIOZ_6LSp6Bs_plmtyeOKpul8FXwQhHqwtm4';
        const API_BASE = 'https://api.shadowcypher.site';

        const supa = (typeof supabase !== 'undefined') ? supabase.createClient(SUPABASE_URL, SUPABASE_ANON_KEY) : null;

        // Pre-fill from ?code= query param
        const params = new URLSearchParams(window.location.search);
        const initialCode = params.get('code');
        if (initialCode) document.getElementById('user-code').value = initialCode.toUpperCase();

        const status = document.getElementById('status-line');
        const inp = document.getElementById('user-code');

        // Auto-uppercase + auto-insert dash
        inp.addEventListener('input', () => {
            let v = inp.value.toUpperCase().replace(/[^A-Z0-9]/g, '');
            if (v.length > 4) v = v.slice(0, 4) + '-' + v.slice(4, 8);
            inp.value = v;
        });

        async function getApiKey() {
            if (!supa) return null;
            const { data: { session } } = await supa.auth.getSession();
            if (!session) return null;
            const meta = session.user.user_metadata || {};
            return meta.api_key || null;
        }

        async function handle(action) {
            status.textContent = '';
            const code = inp.value.trim().toUpperCase();
            if (!code || code.length < 9) { status.textContent = 'Enter the full 8-character code.'; return; }

            const apiKey = await getApiKey();
            if (!apiKey) {
                status.innerHTML = '<a href="/app/?nav=account" style="color:var(--accent-primary);">Sign in first</a> to authorize.';
                return;
            }

            try {
                const resp = await fetch(API_BASE + '/v1/auth/device/authorize', {
                    method: 'POST',
                    headers: {
                        'Content-Type': 'application/json',
                        'Authorization': 'Bearer ' + apiKey,
                    },
                    body: JSON.stringify({ user_code: code, deny: action === 'deny' }),
                });
                const data = await resp.json();
                if (!resp.ok) throw new Error(data.error || 'failed');
                if (action === 'deny') {
                    status.innerHTML = '<span style="color:var(--warning);">Denied.</span> You can close this tab.';
                } else {
                    status.innerHTML = `<span style="color:var(--success);">✓ Authorized:</span> ${data.client_label || 'device'}. You can close this tab — the device will continue automatically.`;
                }
            } catch (err) {
                status.innerHTML = '<span style="color:var(--accent-secondary);">Error: ' + (err.message || 'unknown') + '</span>';
            }
        }
    
