// ShadowOS's settings for the browser: what it adds to the ones the browser
// comes with. They count for every account on this machine, from the next time
// the browser starts, and an update of ShadowOS brings new ones.
//
// They are defaults. What you change yourself, in the browser's settings or in
// about:config, is kept in your own profile, and it wins.

// === Your address and where you are ===
// WebRTC, which video calls use, can tell a website the addresses this machine
// has, also from behind a VPN. For calls in the browser, set the first one to
// true. The two after it then still keep the addresses on your own network to
// yourself, and send the call the way everything else goes.
pref("media.peerconnection.enabled", false);
pref("media.peerconnection.ice.no_host", true);
pref("media.peerconnection.ice.default_address_only", true);
// No website is told where you are, and none may ask.
pref("geo.enabled", false);
pref("permissions.default.geo", 2);

// === Being recognised ===
// A window that fills its place on the desktop has a size hardly anybody else
// has. This rounds what websites see, with a margin around the page.
pref("privacy.resistFingerprinting.letterboxing", true);
// Drawing in 3D shows which graphics card and driver are at work, and gives
// websites a way to them. Maps and games in 3D need it: set it to false.
pref("webgl.disabled", true);
// A website is not told which other one you came from.
pref("network.http.referer.XOriginPolicy", 2);

// === Names are looked up the way the rest of the machine does ===
// That is dnscrypt-proxy on 127.0.0.1, which sends them on encrypted, and Tor
// in privacy and ghost mode. The browser's own DNS over HTTPS is off (5): set
// to a resolver of its own it would go around both, and set to use only that
// resolver (3) it finds no name at all when that resolver is not there.
pref("network.trr.mode", 5);

// === What stays on this machine ===
// LibreWolf clears cookies and its cache each time it is closed. This has it
// clear the history too, with the list of downloads; bookmarks, passwords and
// the downloaded files stay. To keep the history, set it to false. (In Firefox
// it counts once you tell it to delete cookies and site data when it is closed.)
pref("privacy.clearOnShutdown_v2.browsingHistoryAndDownloads", true);
