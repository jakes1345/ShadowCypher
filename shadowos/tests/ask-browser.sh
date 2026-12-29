# Which settings are in force in the browser, asked of the browser itself. The
# files say what should be: LibreWolf reads several, one after the other, and
# one that ShadowOS had for a long time it never read at all.
#
# For boot-test-inside.sh and install-test-update.sh, which read this in. They run as
# root, and have "patience" set.
#
# LibreWolf listens on 127.0.0.1:2828 for a program that is to drive it, when it
# is started with --marionette. A message is its length, a colon, and JSON.

# browser_says <command> <parameters>: what the browser answers to that.
browser_says() {
    local message size answer LC_ALL=C
    message="[0,1,\"$1\",$2]"
    printf '%d:%s' "${#message}" "$message" >&"$browser_line" && browser_reads
}
browser_reads() {
    local size answer LC_ALL=C
    IFS= read -r -t $((60 * patience)) -d : size <&"$browser_line" && [[ $size =~ ^[0-9]+$ ]] &&
        IFS= read -r -t $((60 * patience)) -N "$size" answer <&"$browser_line" && printf '%s\n' "$answer"
}

# ask_browser <account> <JavaScript>: starts the account's browser without a
# window, the way its name starts it (in privacy mode that is in the sandbox),
# prints what the script returns, and closes it. The script is one line without
# a double quote or a backslash. "browser_program" starts it another way.
ask_browser() {
    local account=$1 script=$2 home uid started answer browser_line
    home=$(getent passwd "$account" | cut -d: -f6) uid=$(id -u "$account")
    (
        cd "$home" && exec runuser -u "$account" -- env -i HOME="$home" USER="$account" LOGNAME="$account" LANG=C.UTF-8 \
            PATH=/usr/local/bin:/usr/bin XDG_RUNTIME_DIR="/run/user/$uid" MOZ_REMOTE_ALLOW_SYSTEM_ACCESS=1 \
            "${browser_program:-librewolf}" --headless --marionette
    ) > /dev/null 2>&1 &
    started=$SECONDS
    until { exec {browser_line}<> /dev/tcp/127.0.0.1/2828; } 2> /dev/null; do
        if (( SECONDS - started > 90 * patience )); then
            echo "(the browser does not listen)"
            pkill -u "$account" -x librewolf
            return
        fi
        sleep 0.5
    done
    browser_reads > /dev/null
    browser_says WebDriver:NewSession '{"capabilities":{}}' > /dev/null
    browser_says Marionette:SetContext '{"value":"chrome"}' > /dev/null
    answer=$(browser_says WebDriver:ExecuteScript "{\"script\":\"$script\",\"args\":[]}")
    if [[ $answer == '[1,1,null,{"value":"'*'"}]' ]]; then
        answer=${answer#*'{"value":"'}
        echo "${answer%'"}]'}"
    else
        echo "(it answers: ${answer:0:300})"
    fi
    browser_says Marionette:Quit '{"flags":["eAttemptQuit"]}' > /dev/null
    exec {browser_line}>&-
    started=$SECONDS
    while pgrep -u "$account" -x librewolf > /dev/null; do
        (( SECONDS - started > 30 * patience )) && pkill -9 -u "$account" -x librewolf
        sleep 0.5
    done
}

# browser_settings <account> <setting>...: their values, in that order.
browser_settings() {
    local account=$1
    shift
    ask_browser "$account" "const p = Services.prefs; return '$*'.split(' ').map(n => ({32: () => p.getStringPref(n), 64: () => p.getIntPref(n), 128: () => p.getBoolPref(n)}[p.getPrefType(n)] || (() => 'none'))()).join(' ')"
}

# browser_visits <account> <name>: puts http://<name>.invalid/ in the history and
# in the bookmarks. browser_remembers <account> <name>: whether the visit is there or
# gone, and then whether the bookmark is. (The address itself stays for a bookmark.)
browser_places="const {PlacesUtils: p} = ChromeUtils.importESModule('resource://gre/modules/PlacesUtils.sys.mjs'); const url = 'http://NAME.invalid/';"
browser_visits() {
    ask_browser "$1" "${browser_places/NAME/$2} return p.history.insert({url, visits: [{}]}).then(() => p.bookmarks.insert({url, parentGuid: p.bookmarks.unfiledGuid})).then(() => 'done')"
}
browser_remembers() {
    ask_browser "$1" "${browser_places/NAME/$2} return Promise.all([p.history.hasVisits(url), p.bookmarks.fetch({url})]).then(all => all.map(one => one ? 'there' : 'gone').join(' '))"
}

# What ShadowOS sets, and next to it what the browser should say to it.
browser_ours="media.peerconnection.enabled media.peerconnection.ice.no_host media.peerconnection.ice.default_address_only geo.enabled permissions.default.geo privacy.resistFingerprinting.letterboxing webgl.disabled network.http.referer.XOriginPolicy network.trr.mode privacy.clearOnShutdown_v2.browsingHistoryAndDownloads"
browser_ours_are="false true true false 2 true true 2 5 true"
# What it leaves to LibreWolf, and counts on: that websites see an ordinary
# browser, that connections are encrypted, and that nothing is reported.
browser_theirs="privacy.resistFingerprinting dom.security.https_only_mode browser.contentblocking.category toolkit.telemetry.enabled toolkit.telemetry.unified app.normandy.enabled browser.search.suggest.enabled network.prefetch-next media.eme.enabled"
browser_theirs_are="true true strict false false false false false false"
