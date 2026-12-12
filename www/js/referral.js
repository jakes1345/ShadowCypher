        // /r/<code> attribution: capture the code from the path, persist it,
        // then push the user to the landing page. The dashboard claims the
        // code on first authenticated request (POST /v1/referrals/claim).
        (function() {
            const m = window.location.pathname.match(/^\/r\/([a-z0-9]{4,16})\/?$/i);
            if (m && m[1]) {
                const code = m[1].toLowerCase();
                try {
                    localStorage.setItem('sc_referral_code', code);
                    localStorage.setItem('sc_referral_seen_at', new Date().toISOString());
                } catch (e) {}
            }
            window.location.replace('/?ref=' + encodeURIComponent((m && m[1]) || ''));
        })();
    
