#!/bin/sh
# Local harness: runs the REAL debloat/swap block from boot-payload/bootstrap.sh
# against a fake device. Proves the Home/IME guards without touching the STB.
set -u
TMP=$(mktemp -d)
BLOB="$TMP/block.sh"
SRC=$(cd "$(dirname "$0")/../.." && pwd)/boot-payload/bootstrap.sh

# Extract the real code: DISABLE_PKGS=... through the swap_ime_if_ready call.
sed -n '/^DISABLE_PKGS="/,/^swap_ime_if_ready$/p' "$SRC" > "$BLOB"
[ -s "$BLOB" ] || { echo "FAIL: could not extract debloat block"; exit 1; }

LOG="$TMP/log"
: > "$LOG"
log() { echo "$*" >> "$LOG"; }
run() { "$@" >> "$LOG" 2>&1 || log "WARN: failed: $*"; }

# ---- fake device state -----------------------------------------------------
STATE="$TMP/state"; mkdir -p "$STATE"
reset_state() {
    rm -rf "$STATE"/*; mkdir -p "$STATE"
    : > "$STATE/installed"; : > "$STATE/disabled"
    : > "$STATE/home"; : > "$STATE/ime_all"; : > "$STATE/ime_default"
    : > "$STATE/ime_enabled"
    printf '%s\n' "$@" > /dev/null
}
inst()   { echo "$1" >> "$STATE/installed"; }
dis()    { echo "$1" >> "$STATE/disabled"; }
set_home(){ printf '%s\n' "$1" > "$STATE/home"; }
set_ime() { printf '%s\n' "$1" > "$STATE/ime_all"; printf '%s\n' "$1" > "$STATE/ime_enabled"; printf '%s\n' "$1/$1.LatinIME" > "$STATE/ime_default"; }
add_ime() { printf '%s\n' "$1" >> "$STATE/ime_all"; printf '%s\n' "$1" >> "$STATE/ime_enabled"; }
net_up()  { :; }

home_pkg() {
    h=$(cat "$STATE/home")
    # a disabled package no longer resolves as HOME
    grep -qx "$h" "$STATE/disabled" 2>/dev/null && return 0
    printf '%s\n' "$h"
}
ime_pkgs() {
    cat "$STATE/ime_enabled" | while read -r p; do
        [ -n "$p" ] || continue
        grep -qx "$p" "$STATE/disabled" || printf '%s\n' "$p"
    done
}
pkg_in()       { grep -qx "$1" "$STATE/installed"; }
pkg_disabled() { grep -qx "$1" "$STATE/disabled"; }
# the real wait_pkg re-reads `pm list packages` between tries; the fake device
# answers instantly, so a single check is equivalent here
wait_pkg()     { pkg_in "$1"; }
sleep()        { :; }

pm() {
    case "$1" in
        disable-user)
            p=$4
            echo "disabled $p" >> "$LOG"; dis "$p" ;;
        enable)
            p=$4
            echo "enabled $p" >> "$LOG"
            grep -vx "$p" "$STATE/disabled" > "$STATE/disabled.tmp" 2>/dev/null; mv "$STATE/disabled.tmp" "$STATE/disabled" ;;
        list) : ;;
    esac
}
cmd() { # cmd package set-home-activity --user 0 pkg/act  | resolve-activity
    case "$*" in
        *resolve-activity*)
            h=$(cat "$STATE/home")
            if [ -n "$h" ] && ! grep -qx "$h" "$STATE/disabled"; then echo "$h"; fi ;;
        *set-home-activity*)
            [ -f "$STATE/reject_home" ] && return 1
            for a in "$@"; do case "$a" in */*) printf '%s\n' "${a%%/*}" > "$STATE/home" ;; esac; done ;;
    esac
}
ime() {
    case "$1" in
        list) cat "$STATE/ime_enabled" ;;
        enable|set) : ;;
    esac
}
settings() {
    # settings get secure default_input_method
    case "$*" in *default_input_method*) cat "$STATE/ime_default" ;; esac
}
ip() { [ -f "$STATE/net" ] && echo "default via 10.0.0.1 dev wlan0"; }

fail=0
check() { # check <desc> <cond-command...>
    desc="$1"; shift
    if "$@"; then printf '  ok   %s\n' "$desc"
    else printf '  FAIL %s\n' "$desc"; fail=1; fi
}

run_case() {
    name="$1"; shift
    eval "$@"
    : > "$LOG"
    # shellcheck disable=SC1090
    . "$BLOB"
    echo "== $name"
}

# --- case 1: fresh, offline, nothing installed (the box that broke) ---------
reset_state
inst com.iwedia.ui.rjio.launcher.reliance
inst com.android.inputmethod.latin
inst com.android.app.jio.voiceassist
inst com.google.android.tungsten.setupwraith
inst com.jiostb.fti
set_home com.iwedia.ui.rjio.launcher.reliance
set_ime com.android.inputmethod.latin
run_case "fresh + offline: stock Home/IME must survive" ":"
check "stock launcher still enabled"  sh -c "! grep -qx com.iwedia.ui.rjio.launcher.reliance '$STATE/disabled'"
check "stock IME still enabled"       sh -c "! grep -qx com.android.inputmethod.latin '$STATE/disabled'"
check "setup wizard kept (no route)"  sh -c "! grep -qx com.google.android.tungsten.setupwraith '$STATE/disabled'"
check "jio voiceassist disabled"      sh -c "grep -qx com.android.app.jio.voiceassist '$STATE/disabled'"
check "Home still resolves"           sh -c "[ -n \"\$(cat '$STATE/home')\" ]"
check "log says stock Home kept"      sh -c "grep -q 'stock Home kept' '$LOG'"

# --- case 2: replacements installed and active ------------------------------
reset_state
inst com.iwedia.ui.rjio.launcher.reliance
inst ca.dstudio.atvlauncher.pro
inst com.android.inputmethod.latin
inst com.google.android.inputmethod.latin
set_home ca.dstudio.atvlauncher.pro
set_ime com.google.android.inputmethod.latin
add_ime com.android.inputmethod.latin
run_case "replacements active: stock Home/IME retired" ":"
check "stock launcher disabled"        sh -c "grep -qx com.iwedia.ui.rjio.launcher.reliance '$STATE/disabled'"
check "stock keyboard disabled"        sh -c "grep -qx com.android.inputmethod.latin '$STATE/disabled'"
check "ATV Launcher still enabled"     sh -c "! grep -qx ca.dstudio.atvlauncher.pro '$STATE/disabled'"
check "Gboard still enabled"           sh -c "! grep -qx com.google.android.inputmethod.latin '$STATE/disabled'"

# --- case 3: replacement installed but Android rejects it as Home ----------
reset_state
inst com.iwedia.ui.rjio.launcher.reliance
inst ca.dstudio.atvlauncher.pro
inst com.android.inputmethod.latin
set_home com.iwedia.ui.rjio.launcher.reliance
set_ime com.android.inputmethod.latin
: > "$STATE/reject_home"
run_case "ATV installed but Home rejected: keep stock" ":"
check "stock launcher kept"            sh -c "! grep -qx com.iwedia.ui.rjio.launcher.reliance '$STATE/disabled'"
check "stock keyboard kept"            sh -c "! grep -qx com.android.inputmethod.latin '$STATE/disabled'"

# --- case 4: list pollution - the guard must refuse the live Home/IME ------
reset_state
inst com.iwedia.ui.rjio.launcher.reliance
inst com.android.inputmethod.latin
set_home com.iwedia.ui.rjio.launcher.reliance
set_ime com.android.inputmethod.latin
# a future edit that adds the stock Home/IME back to the blind list
sed 's/com.android.deskclock com.android.gallery3d com.jio.universalsetup"$/com.android.deskclock com.android.gallery3d com.jio.universalsetup com.iwedia.ui.rjio.launcher.reliance com.android.inputmethod.latin"/' \
    "$BLOB" > "$TMP/block_bad.sh"
BLOB_SAVE="$BLOB"
BLOB="$TMP/block_bad.sh"
run_case "bad list entry for live Home/IME: guarded" ":"
BLOB="$BLOB_SAVE"
check "live Home not disabled"          sh -c "! grep -qx com.iwedia.ui.rjio.launcher.reliance '$STATE/disabled'"
check "live IME not disabled"           sh -c "! grep -qx com.android.inputmethod.latin '$STATE/disabled'"
check "reported as kept"                sh -c "grep -q 'debloat kept' '$LOG'"

# --- case 5: the Home probe itself -----------------------------------------
# `cmd package resolve-activity` answers with the highest-priority filter, so on
# this firmware it reports the stock launcher (priority=2) even when ATV
# Launcher (priority=0) is the Home stored in the preferred-activities table.
# home_pkg() must follow the preferred record, otherwise the gated swap above
# can never succeed and the stock launcher is kept forever.
sed -n '/^home_pkg() {/,/^ime_pkgs() {/p' "$SRC" | sed '$d' > "$TMP/homeprobe.sh"
[ -s "$TMP/homeprobe.sh" ] || { echo "FAIL: could not extract home probe"; fail=1; }
probe() { # probe <dumpsys-output-file>
    PROBE_FILE="$1"
    (
        # shellcheck disable=SC1090
        . "$TMP/homeprobe.sh"
        dumpsys() { cat "$PROBE_FILE"; }
        cmd() { printf 'priority=2 isDefault=true\ncom.iwedia.ui.rjio.launcher.reliance/com.iwedia.ui.rjio.launcher.ui.intro.IntroActivity\n'; }
        home_pkg
    )
}
printf '%s\n' \
    'Preferred Activities User 0:' \
    '  Non-Data Actions:' \
    '      android.intent.action.MAIN:' \
    '        ff7fcf8 ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.screens.launcher.LauncherActivity' \
    '         mMatch=0x100000 mAlways=true' \
    '          Selected from:' \
    '            com.iwedia.ui.rjio.launcher.reliance/com.iwedia.ui.rjio.launcher.ui.intro.IntroActivity' \
    '            ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.screens.launcher.LauncherActivity' \
    '          Action: "android.intent.action.MAIN"' \
    '          Category: "android.intent.category.HOME"' \
    '' > "$TMP/dumpsys_pref.txt"
: > "$TMP/dumpsys_empty.txt"
got=$(probe "$TMP/dumpsys_pref.txt"); got2=$(probe "$TMP/dumpsys_empty.txt")
if [ "$got" = ca.dstudio.atvlauncher.pro ]; then printf '  ok   %s\n' "preferred Home wins over resolve-activity"
else printf '  FAIL %s (got %s)\n' "preferred Home wins over resolve-activity" "$got"; fail=1; fi
if [ "$got2" = com.iwedia.ui.rjio.launcher.reliance ]; then printf '  ok   %s\n' "no preferred record falls back to resolve-activity"
else printf '  FAIL %s (got %s)\n' "no preferred record falls back to resolve-activity" "$got2"; fail=1; fi

echo
[ "$fail" -eq 0 ] && echo "ALL GUARD TESTS PASSED" || echo "SOME GUARD TESTS FAILED"
rm -rf "$TMP"
exit "$fail"
