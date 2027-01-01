#!/usr/bin/env bash
# Does the local AI setup pick a model the PC can run, and does that model answer?
#
#   sudo shadowos/tests/ai-setup-test.sh
#
# shadowos-ai-setup once downloaded the same three models, 14 GB, onto every PC,
# and no test had ever got an answer out of one. This checks:
#
#   - the pick, on PCs with other cards and other amounts of memory. Those are
#     made up: a stand-in for Ollama reports the card, in the words Ollama
#     0.40.26 uses, and /proc/meminfo is another file;
#   - that the Ollama that is installed still reports in those words, for the
#     processor and for a card. The card is Mesa's software one;
#   - that nothing is downloaded without a yes;
#   - a real download from Ollama's library, of the smallest model there is, and
#     a real answer from it, in the setup and through SUPER+Space. It also has to
#     load onto a card through Vulkan;
#   - that switching AI off stops it, and removing it deletes the models;
#   - that Ollama, with ShadowOS's settings, does not contact anybody by itself.
#     Without them it does, and the test sees it.
#
# AI_TEST_OFFLINE=1 leaves out what needs the internet.
#
# There is no systemd in a container, so a stand-in for systemctl runs Ollama
# with the settings ShadowOS's own unit files give it.
#
# Needs root, 3 GB of space, and: ollama, ollama-vulkan, vulkan-swrast, jq,
# curl, socat, unshare.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root=$here/../profile/airootfs
SETUP=$root/usr/local/bin/shadowos-ai-setup
OVERLAY=$root/usr/local/bin/shadow-ai-overlay
UNITS=$root/etc/systemd/system/ollama.service.d
SMALL=qwen3.5:0.8b

[[ $EUID -eq 0 ]] || { echo "Run as root: sudo $0" >&2; exit 2; }
for tool in ollama jq curl socat unshare; do
    command -v "$tool" > /dev/null || { echo "Missing: $tool" >&2; exit 2; }
done
[[ -e /usr/lib/ollama/vulkan/libggml-vulkan.so ]] || { echo "Missing: ollama-vulkan" >&2; exit 2; }
curl -fsS -m 2 http://127.0.0.1:11434/api/version > /dev/null 2>&1 \
    && { echo "Ollama is running on this machine already; this test needs its port." >&2; exit 2; }

work="$(mktemp -d)"
chmod 755 "$work"
mkdir "$work/bin" "$work/fake" "$work/store"
chown ollama: "$work/store"
finish() {
    [[ -e $work/pid ]] && kill "$(cat "$work/pid")" 2> /dev/null
    [[ -n ${listener:-} ]] && kill "$listener" 2> /dev/null
    rm -rf -- "${work:?}"
}
trap finish EXIT

failures=0
pass() { echo "  ok    $1"; }
fail() { echo "  FAIL  $1"; shift; printf '        %s\n' "$@"; failures=$((failures + 1)); }
# has <what it shows> <text it has to contain> <output>
has() { if [[ $3 == *"$2"* ]]; then pass "$1"; else fail "$1" "expected: $2" "it said:" "${3//$'\n'/$'\n'        }"; fi; }
hasnt() { if [[ $3 != *"$2"* ]]; then pass "$1"; else fail "$1" "it said: $2"; fi; }

# ── The pick ─────────────────────────────────────────────────────────────────
echo "The model it picks:"
cat > "$work/fake/ollama" << 'EOF'
#!/usr/bin/env bash
# Stands in for "ollama serve": reports what the test says is there.
[[ $1 == serve ]] || exit 1
cat "$FAKE_REPORT"
echo 'time=2026-12-30T03:40:39.173Z level=INFO source=routes.go:2649 msg="vram-based default context" total_vram="0 B" default_num_ctx=4096'
exec sleep 30
EOF
chmod 755 "$work/fake/ollama"

# card <name> <GiB as Ollama reports it>, and built_in <name>: Ollama's lines.
card() { echo "time=2026-12-30T03:40:39.173Z level=INFO source=types.go:32 msg=\"inference compute\" id=0 filter_id=0 library=Vulkan compute=0.0 name=Vulkan0 description=\"$1\" libdirs=ollama,vulkan driver=0.0 pci_id=0000:03:00.0 type=discrete total=\"$2 GiB\" available=\"$2 GiB\""; }
built_in() { echo "time=2026-12-30T03:40:39.100Z level=INFO source=runner.go:405 msg=\"dropping integrated GPU; to enable, set OLLAMA_IGPU_ENABLE=1\" id=0 library=Vulkan compute=0.0 name=Vulkan0 description=\"$1\" pci_id=0000:00:02.0"; }
no_card() { echo 'time=2026-12-30T03:40:38.860Z level=INFO source=types.go:50 msg="inference compute" id=cpu library=cpu compute="" name=cpu description=cpu libdirs=ollama driver="" pci_id="" type="" total="15.7 GiB" available="14.9 GiB"'; }

# pc <memory in MiB> <setup's options>: the setup on a PC with that much memory
# and the cards in $work/report.
pc() {
    local ram=$1; shift
    awk -v kb=$((ram * 1024)) '/^MemTotal:/ { print "MemTotal: " kb " kB"; next } { print }' /proc/meminfo > "$work/meminfo"
    chmod 644 "$work/report"
    FAKE_REPORT=$work/report PATH=$work/fake:$PATH unshare -m bash -c '
        mount --bind "$1" /proc/meminfo; shift; exec "$@"' _ "$work/meminfo" "$SETUP" "$@" 2>&1 < /dev/null
}
# picks <the PC> <memory in MiB> <model> <what is said about it>, cards on stdin
picks() {
    local said
    cat > "$work/report"
    said=$(pc "$2" --show)
    if [[ $said == *"  $3, "* && $said == *"$4"* ]]; then pass "$1: $3"
    else fail "$1: $3" "it said:" "${said//$'\n'/$'\n'        }"; fi
}
fits="It fits on the graphics card" cpu="It runs on the processor" both="Too big for the card alone"
picks "16 GB AMD card"              31900 gemma4:12b "$fits" < <(card "AMD Radeon RX 9060 XT (RADV GFX1200)" 15.9)
picks "12 GB NVIDIA card"           15900 gemma4:12b "$fits" < <(card "NVIDIA GeForce RTX 3060 (NVK GA106)" 12.0)
picks "10 GB card"                  15900 gemma4:12b "$fits" < <(card "NVIDIA GeForce RTX 3080 (NVK GA102)" 10.0)
picks "8 GB AMD card"               15900 qwen3.5:9b "$fits" < <(card "AMD Radeon RX 7600 (RADV NAVI33)" 8.0)
picks "8 GB Intel card"             15900 qwen3.5:9b "$fits" < <(card "Intel(R) Arc(tm) A750 Graphics (DG2)" 7.9)
picks "6 GB card"                   15900 qwen3.5:4b "$fits" < <(card "NVIDIA GeForce RTX 2060 (NVK TU106)" 6.0)
picks "4 GB card"                   15900 qwen3.5:4b "$both" < <(card "AMD Radeon RX 6500 XT (RADV NAVI24)" 4.0)
picks "graphics in the processor"   15700 qwen3.5:4b "$cpu"  < <(built_in "Intel(R) UHD Graphics 620 (KBL GT2)"; no_card)
picks "no graphics card at all"     31900 qwen3.5:4b "$cpu"  < <(no_card)
picks "8 GB of memory, no card"      7700 qwen3.5:4b "$cpu"  < <(no_card)
picks "6 GB of memory, no card"      5800 qwen3.5:2b "$cpu"  < <(no_card)
picks "a card beside built-in graphics" 31900 gemma4:12b "$fits" \
    < <(built_in "AMD Radeon Graphics (RADV RAPHAEL_MENDOCINO)"; card "AMD Radeon RX 9060 XT (RADV GFX1200)" 15.9)

card "AMD Radeon RX 9060 XT (RADV GFX1200)" 15.9 > "$work/report"
has "the card is named the way it is sold" "AMD Radeon RX 9060 XT, 16 GB" "$(pc 31900 --show)"
built_in "Intel(R) UHD Graphics 620 (KBL GT2)" > "$work/report"
has "built-in graphics are not taken for a card" "none of its own (Intel(R) UHD Graphics 620 is part of the processor)" "$(pc 15700 --show)"
no_card > "$work/report"
said=$(pc 3800 --show); rc=$?
has "with 4 GB of memory it says that is too little" "1 too little memory" "$rc $([[ $said == *"too little memory"* ]] && echo "too little memory")"
said=$(pc 15900); rc=$?
has "with nobody there to say yes, nothing is downloaded" "1 there is nobody here to ask" "$rc $(grep -o 'there is nobody here to ask' <<< "$said")"

# ── The Ollama that is installed ─────────────────────────────────────────────
echo "The Ollama that is installed ($(pacman -Q ollama 2> /dev/null || ollama --version 2>&1 | tail -n 1)):"
said=$("$SETUP" --show 2>&1)
hasnt "it says what it can work with, in words the setup understands" "Ollama did not say" "$said"
has "it finds no card here" "none that Ollama can use" "$said"
said=$(GGML_VK_VISIBLE_DEVICES=0 "$SETUP" --show 2>&1)
has "Mesa's software card, when allowed, is found through Vulkan" "Graphics card  llvmpipe, " "$said"

# ── Does it contact anybody ──────────────────────────────────────────────────
# Everything Ollama fetches goes through the proxy it is given. This one writes
# down who is asked for, and lets nothing through.
: > "$work/asked"
socat TCP-LISTEN:18080,bind=127.0.0.1,reuseaddr,fork SYSTEM:"head -n 1 >> $work/asked" 2> /dev/null &
listener=$!
settings() { sed -n 's/^Environment=//p' "$UNITS"/*.conf | tr -d '"'; }
# asks <NAME=value ...>: whom Ollama asks for in its first seconds.
asks() {
    : > "$work/asked"
    timeout 8 setpriv --reuid ollama --regid ollama --init-groups env "$@" HOME="$work/store" OLLAMA_MODELS="$work/store" OLLAMA_HOST=127.0.0.1:0 \
        HTTPS_PROXY=http://127.0.0.1:18080 ollama serve > "$work/log" 2>&1
    sed -n 's/^CONNECT \([^ ]*\).*/\1/p' "$work/asked" | sort -u | tr '\n' ' '
}
mapfile -t ours < <(settings)
echo "What Ollama contacts by itself:"
has "left alone, it asks ollama.com (so the test would see it)" "ollama.com:443" "$(asks NOTHING=1)"
asked=$(asks "${ours[@]}")
if [[ -z $asked ]]; then pass "with ShadowOS's settings, nobody"; else fail "with ShadowOS's settings, nobody" "it asked for: $asked"; fi
has "and it was running" "Listening on" "$(cat "$work/log")"
kill "$listener"; listener=""

if [[ ${AI_TEST_OFFLINE:-} == 1 ]]; then
    echo "Left out: the download and the answers (AI_TEST_OFFLINE=1)."
else

# ── A real model ─────────────────────────────────────────────────────────────
cat > "$work/bin/systemctl" << EOF
#!/usr/bin/env bash
# Stands in for systemctl: runs Ollama the way ShadowOS's unit files do.
echo "\$*" >> "$work/systemctl"
stop() { [[ -e $work/pid ]] && kill "\$(cat "$work/pid")" 2> /dev/null; rm -f "$work/pid"; sleep 1; }
case \$1 in
    show) echo "OLLAMA_MODELS=$work/store" ;;
    disable) stop ;;
    restart) stop
        mapfile -t env < <(sed -n 's/^Environment=//p' "$UNITS"/*.conf | tr -d '"')
        setsid setpriv --reuid ollama --regid ollama --init-groups env "\${env[@]}" HOME="$work/store" OLLAMA_MODELS="$work/store" ollama serve > "$work/serve.log" 2>&1 < /dev/null &
        echo \$! > "$work/pid" ;;
esac
EOF
cat > "$work/bin/wofi" << 'EOF'
#!/usr/bin/env bash
echo "What is the capital of France? One word."
EOF
cat > "$work/bin/notify-send" << EOF
#!/usr/bin/env bash
echo "\${*: -1}" >> "$work/told"
echo 1
EOF
chmod 755 "$work/bin/"*
export PATH=$work/bin:$PATH

echo "A real model ($SMALL):"
said=$("$SETUP" "$SMALL" 2>&1); rc=$?
has "it is downloaded and answers" "0 $SMALL is ready" "$rc $(grep -o "$SMALL is ready" <<< "$said")"
(( rc == 0 )) || printf '        %s\n' "$(tail -n 12 <<< "$said")"
# Which words it uses differs from run to run, and a model this small gets facts
# wrong. What counts here is that it is an answer, and that it arrives.
has "the answer to the setup's question is about firewalls" "yes" \
    "$(grep -qiE 'it says: .*(network|traffic|access|block|secur|protect)' <<< "$said" && echo yes; echo "$said")"
has "it says that the processor did it" "words a second, on the processor" "$said"
grep -E 'it says|words a second' <<< "$said" | sed 's/^/      /'
has "Ollama starts with the machine from then on" "enable ollama.service" "$(cat "$work/systemctl")"
has "Ollama answers this machine only" "Listening on 127.0.0.1:11434" "$(cat "$work/serve.log")"

env -u SHADOWOS_AI_MODEL bash "$OVERLAY" > /dev/null 2>&1
told=$(tail -n 1 "$work/told" 2> /dev/null)
if [[ -n $told && $told != *"is thinking"* && $told != *"gave no answer"* && $told != *shadowos-ai-setup* ]]; then
    pass "SUPER+Space gets an answer from it"
    echo "        Asked for the capital of France, it says: $told"
else fail "SUPER+Space gets an answer from it" "it said: $told"; fi

said=$("$SETUP" "$SMALL" 2>&1)
hasnt "a model that is here is not downloaded again" "pulling" "$said"

# Ollama counts the memory that AMX uses, in server processors from Intel, as a graphics card's.
mkdir -p "$work/amx"
cat > "$work/amx/curl" << EOF
#!/usr/bin/env bash
$(command -v curl) "\$@" | if [[ \$* == */api/ps* ]]; then jq '.models[] |= (.size_vram = (.size * 0.38 | floor))'; else cat; fi
exit "\${PIPESTATUS[0]}"
EOF
chmod 755 "$work/amx/curl"
has "what an AMX processor uses is not taken for a graphics card" "words a second, on the processor" \
    "$(PATH=$work/amx:$PATH "$SETUP" "$SMALL" 2>&1)"

# Loaded, not asked: the software card needs minutes for one sentence.
GGML_VK_VISIBLE_DEVICES=0 systemctl restart ollama.service
for _ in $(seq 1 50); do curl -fsS -m 2 http://127.0.0.1:11434/api/version > /dev/null 2>&1 && break; sleep 0.2; done
curl -fsS -m 120 -d "{\"model\": \"$SMALL\"}" http://127.0.0.1:11434/api/generate > /dev/null 2>&1
has "with a card, all of it goes onto the card, through Vulkan" "all on the card" \
    "$(curl -fsS -m 5 http://127.0.0.1:11434/api/ps | jq -r '.models[] | if .size_vram == .size and .size > 0 then "all on the card" else "\(.size_vram) of \(.size)" end')"

said=$("$SETUP" hf.co/nobody-at-all/not-a-model 2>&1); rc=$?
has "one from a stranger: it says that nobody checked it" "hf.co/nobody-at-all put it there, and ShadowOS has not checked it" "$said"
has "and one that does not exist fails" "1 Not ready" "$rc $(grep -o 'Not ready' <<< "$said")"

"$SETUP" --off > /dev/null 2>&1
if ! curl -fsS -m 3 http://127.0.0.1:11434/api/version > /dev/null 2>&1 && [[ -d $work/store/blobs ]]; then
    pass "switched off, it does not answer, and the model is still here"
else fail "switched off, it does not answer, and the model is still here"; fi
said=$("$SETUP" --remove 2>&1 < /dev/null)
if [[ -d $work/store/blobs && $said == *"nobody here to ask"* ]]; then pass "models are not deleted without a yes"
else fail "models are not deleted without a yes" "$said"; fi
said=$("$SETUP" --yes --remove 2>&1)
if [[ ! -e $work/store/blobs && ! -e $work/store/manifests && $said == *"its models are deleted"* ]]; then pass "removed, the models are gone"
else fail "removed, the models are gone" "$said"; fi
fi

echo
if (( failures )); then echo "$failures failed."; exit 1; fi
echo "All passed."
