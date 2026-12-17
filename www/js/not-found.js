        (function () {
            var path = window.location.pathname;

            // Referral capture: /r/<code>
            var refMatch = path.match(/^\/r\/([a-zA-Z0-9]{4,16})\/?$/);
            if (refMatch) {
                var code = refMatch[1].toLowerCase();
                try {
                    localStorage.setItem('sc_referral_code', code);
                    localStorage.setItem('sc_referral_seen_at', new Date().toISOString());
                } catch (e) {}
                window.location.replace('/?ref=' + encodeURIComponent(code));
                return;
            }
        })();
    
