
// ── What LibreWolf does by itself, and Firefox does not ─────────────────────

// === Nothing is sent to Mozilla about you ===
pref("datareporting.healthreport.uploadEnabled", false);
pref("datareporting.policy.dataSubmissionEnabled", false);
pref("toolkit.telemetry.unified", false);
pref("toolkit.telemetry.archive.enabled", false);
pref("app.normandy.enabled", false);
pref("app.shield.optoutstudies.enabled", false);

// === No advertisements on the start page ===
pref("browser.newtabpage.activity-stream.feeds.section.topstories", false);
pref("browser.newtabpage.activity-stream.showSponsored", false);
pref("browser.newtabpage.activity-stream.showSponsoredTopSites", false);

// === What you type is sent when you press Enter, and not before ===
pref("browser.search.suggest.enabled", false);
pref("browser.urlbar.suggest.searches", false);
pref("browser.urlbar.speculativeConnect.enabled", false);

// === No connection you did not ask for ===
pref("network.prefetch-next", false);
pref("network.dns.disablePrefetch", true);
pref("network.http.speculative-parallel-limit", 0);
pref("beacon.enabled", false);
// Downloads are checked against the list on this machine, and not by asking
// Google about each one.
pref("browser.safebrowsing.downloads.remote.enabled", false);
pref("geo.provider.use_geoclue", false);

// === Encrypted connections only ===
// The browser asks before it opens a site that has no other.
pref("dom.security.https_only_mode", true);

// === Tracking protection ===
// Firefox's "Standard" stands for the defaults, so these make it what "Strict"
// is.
pref("privacy.trackingprotection.enabled", true);
pref("privacy.trackingprotection.socialtracking.enabled", true);
pref("privacy.trackingprotection.emailtracking.enabled", true);
pref("privacy.annotate_channels.strict_list.enabled", true);
pref("privacy.query_stripping.enabled", true);
pref("privacy.query_stripping.enabled.pbmode", true);
pref("privacy.fingerprintingProtection", true);
pref("privacy.bounceTrackingProtection.mode", 1);
pref("privacy.trackingprotection.allow_list.convenience.enabled", false);
pref("network.http.referer.disallowCrossSiteRelaxingDefault.top_navigation", true);
pref("network.http.referer.XOriginTrimmingPolicy", 2);

// === Being recognised ===
pref("privacy.resistFingerprinting", true);

// === No program for copy protection ===
pref("media.eme.enabled", false);
pref("media.gmp-widevinecdm.enabled", false);
