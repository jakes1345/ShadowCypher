        async function checkOne(label, url, key) {
            const t0 = performance.now();
            try {
                const resp = await fetch(url, { method: 'GET', cache: 'no-store' });
                const ms = Math.round(performance.now() - t0);
                const ok = resp.ok || (resp.status >= 200 && resp.status < 500);
                document.getElementById('dot-' + key).className = 'dot ' + (ok ? 'ok' : 'bad');
                document.getElementById('meta-' + key).textContent = `${resp.status} · ${ms}ms`;
                return ok;
            } catch {
                document.getElementById('dot-' + key).className = 'dot bad';
                document.getElementById('meta-' + key).textContent = 'unreachable';
                return false;
            }
        }
        // Stripe isn't checked: the site's CSP doesn't allow connections to it,
        // so a check would always fail. The page links to Stripe's own status.
        async function refresh() {
            const results = await Promise.all([
                checkOne('api', 'https://api.shadowcypher.site/v1/health', 'api'),
                checkOne('site', '/manifest.json', 'site'),
                checkOne('supabase', 'https://umruqwvyipylfslwwozj.supabase.co/auth/v1/health', 'supabase'),
            ]);
            const allOk = results.every(Boolean);
            document.getElementById('overall-status').innerHTML = allOk
                ? '<span style="color:var(--success);">All systems operational</span>'
                : '<span style="color:var(--accent-secondary);">Degraded — see below</span>';
            document.getElementById('last-check').textContent = new Date().toLocaleTimeString();
        }
        refresh();
        setInterval(refresh, 30000);
    
