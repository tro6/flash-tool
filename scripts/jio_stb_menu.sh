#!/usr/bin/env bash
# =============================================================================
#  jio_stb_menu.sh — end-to-end, menu-driven setup for the Jio STB JMSB200A
#
#  Everything is driven from this one menu, in the verified safe order:
#    1. Unlock ADB (stock box)             built-in Direct Ethernet / captive lab
#    2. Unlock bootloader                  CVE-2024-31317 + U-Boot env write
#    3. Re-enable ADB after factory reset  + freeze Jio OTA
#    4. SELinux permissive                 U-Boot env via bootenv.jar
#    5. Backup stock partitions (SHA-256)  + install Magisk
#    6. Flash Magisk-patched boot          ACTIVE SLOT ONLY, size-checked
#    7. Root post-setup                    launcher, MGM, jio-fixes, debloat
#                                          Gboard, safe debloat
#    8. Voice search -> SmartTube bridge
#    9. Snappy responsiveness pack
#   10. Verify everything
#    X. Bake reset-survival payload        adb/root/module bootstrap in boot<slot>
#
#  Guardrails from AGENTS.md are enforced in code, not just documented:
#    * CVE steps refuse when ASB >= 2024-06-01
#    * CVE steps refuse when hidden_api_blacklist_exemptions != null
#    * no "adb wait-for-device" over Wi-Fi (explicit adb connect + boot poll)
#    * only boot<active_slot> is ever written, only after a 67108864-byte check
#    * relock is refused while root/Magisk is present
#    * no /sys, /proc or kernel writes anywhere
#
#  Usage:
#    ./scripts/jio_stb_menu.sh [--ip 192.168.1.182] [--serial X] [--adb PATH]
#                              [--status] [--verify]
#    ./scripts/jio_stb_menu.sh --help
# =============================================================================

set -uo pipefail

# -----------------------------------------------------------------------------
# Paths
# -----------------------------------------------------------------------------
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS_DIR="$REPO_ROOT/tools"
HK_DIR="$TOOLS_DIR/unlock-toolkit"
CONFIG_FILE="$HOME/.jio_stb_menu_target"
LOG_DIR="$REPO_ROOT/logs"
LOG_FILE=""

# Windows/Git-Bash: stop MSYS from rewriting device-side paths such as
# /data/local/tmp/x.sh into C:/Program Files/Git/data/local/tmp/x.sh
case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) export MSYS_NO_PATHCONV=1 ;;
esac

# -----------------------------------------------------------------------------
# Colours / logging
# -----------------------------------------------------------------------------
if [ -t 1 ]; then
    C_RESET=$'\033[0m'; C_RED=$'\033[0;31m'; C_GRN=$'\033[0;32m'
    C_YEL=$'\033[1;33m'; C_CYN=$'\033[0;36m'; C_BLD=$'\033[1m'
else
    C_RESET=''; C_RED=''; C_GRN=''; C_YEL=''; C_CYN=''; C_BLD=''
fi

logline() { [ -n "$LOG_FILE" ] && printf '%s\n' "$1" >>"$LOG_FILE" 2>/dev/null; return 0; }
tee_log() { if [ -n "$LOG_FILE" ]; then tee -a "$LOG_FILE"; else cat; fi; }
say()  { printf '%s\n' "$*"; logline "$*"; }
ok()   { printf '%s[+] %s%s\n' "$C_GRN" "$*" "$C_RESET"; logline "[+] $*"; }
warn() { printf '%s[!] %s%s\n' "$C_YEL" "$*" "$C_RESET"; logline "[!] $*"; }
err()  { printf '%s[x] %s%s\n' "$C_RED" "$*" "$C_RESET" >&2; logline "[x] $*"; }
info() { printf '%s[*] %s%s\n' "$C_CYN" "$*" "$C_RESET"; logline "[*] $*"; }
hr()   { printf '\n%s===== %s =====%s\n' "$C_BLD" "$*" "$C_RESET"; logline ""; logline "===== $* ====="; }

progress_bar() { # progress_bar <current> <total> [label]
    local cur="${1:-0}" total="${2:-1}" label="${3:-}"
    cur="${cur//[^0-9]/}"; [ -z "$cur" ] && cur=0
    total="${total//[^0-9]/}"; [ -z "$total" ] && total=1
    [ "$total" -le 0 ] && total=1
    [ "$cur" -gt "$total" ] && cur="$total"
    local pct=$(( cur * 100 / total ))
    local width=24
    local filled=$(( cur * width / total ))
    local empty=$(( width - filled ))
    local bar="" i
    for ((i=0; i<filled; i++)); do bar="${bar}#"; done
    for ((i=0; i<empty; i++)); do bar="${bar}-"; done
    if [ -t 1 ]; then
        printf '\r\033[K  %s[%s]%s %3d%% (%d/%d) %s' "$C_CYN" "$bar" "$C_RESET" "$pct" "$cur" "$total" "$label"
        if [ "$cur" -eq "$total" ]; then printf '\n'; fi
    else
        printf '  [%s] %3d%% (%d/%d) %s\n' "$bar" "$pct" "$cur" "$total" "$label"
    fi
}

anim_frames() { # anim_frames <delay> <color> <label> <frame1> <frame2> ...
    local delay="$1" color="$2" label="$3"
    shift 3
    if [ ! -t 1 ]; then
        return 0
    fi
    local f
    for f in "$@"; do
        printf '\r\033[K  %s%s%s  %s' "$color" "$f" "$C_RESET" "$label"
        sleep "$delay"
    done
    printf '\r\033[K'
}

anim_screwdriver() {
    anim_frames 0.12 "$C_CYN" "${1:-Working...}" \
        "o/       --+" \
        " o/     --+ " \
        "  o/   --+  " \
        "   o/--+-+  " \
        "   o|--+-*  " \
        "   o|--+-+  " \
        "   o|--+-*  "
}

anim_explosion() {
    anim_frames 0.13 "$C_YEL" "${1:-Boom!}" \
        "    .       " \
        "   (*)      " \
        "  (***)     " \
        ".*KABOOM!*." \
        "* . BOOM . *" \
        " . CLEARED! "
}

anim_rocket() {
    anim_frames 0.11 "$C_GRN" "${1:-Ready!}" \
        "|==>        " \
        "  |==>      " \
        "    |==>    " \
        "      |==>  " \
        "        |==>" \
        "       *BOOM*"
}

anim_boot_scifi() {
    [ -t 1 ] || return 0
    local cols=80 rows=24
    if command -v tput >/dev/null 2>&1; then
        cols="$(tput cols 2>/dev/null || echo 80)"
        rows="$(tput lines 2>/dev/null || echo 24)"
    fi
    cols="${cols//[^0-9]/}"; [ -z "$cols" ] && cols=80
    rows="${rows//[^0-9]/}"; [ -z "$rows" ] && rows=24

    local top_pad=$(( (rows - 18) / 2 ))
    [ "$top_pad" -lt 0 ] && top_pad=0
    local left_pad=$(( (cols - 36) / 2 ))
    [ "$left_pad" -lt 0 ] && left_pad=0
    local pad="" i j
    for ((i=0; i<left_pad; i++)); do pad="${pad} "; done

    local -a phases=(
        "INITIALIZING NEURAL CORE  "
        "SCANNING KERNEL SECTORS   "
        "BYPASSING JIO TELEMETRY   "
        "PROBING U-BOOT ENV        "
        "MOUNTING ADB + MAGISK     "
        "INJECTING ROOT PAYLOAD    "
        "CALIBRATING VOICE MATRIX  "
        "ARMING KEYLAYOUT OVERLAY  "
        "DEBLOAT ENGINES ARMED     "
        "ACCESS GRANTED // ONLINE  "
    )
    local -a eyes=("O" "@" "*" "#" "O" "@" "*" "#" "O" "#")
    local bar eye pct phase_idx filled empty

    printf '\033[2J\033[?25l'
    for i in $(seq 0 19); do
        eye="${eyes[$(( i % 10 ))]}"
        phase_idx=$(( i / 2 ))
        filled=$(( (i + 1) * 16 / 20 ))
        empty=$(( 16 - filled ))
        bar=""
        for ((j=0; j<filled; j++)); do bar="${bar}#"; done
        for ((j=0; j<empty; j++)); do bar="${bar}-"; done
        pct=$(( (i + 1) * 100 / 20 ))

        printf '\033[H'
        for ((j=0; j<top_pad; j++)); do printf '\n'; done
        printf '%s%s%s      // JMSB200A ROOT OVERRIDE //%s\n\n' "$pad" "$C_GRN" "$C_BLD" "$C_RESET"
        printf '%s%s          _.--"""""--._%s\n'        "$pad" "$C_GRN" "$C_RESET"
        printf '%s%s        .\x27             \x27.%s\n' "$pad" "$C_GRN" "$C_RESET"
        printf '%s%s       /   .-.     .-.   \\%s\n'      "$pad" "$C_GRN" "$C_RESET"
        printf '%s%s      |   /   \\   /   \\   |%s\n'    "$pad" "$C_GRN" "$C_RESET"
        printf '%s%s      |  |  %s%s%s  | |  %s%s%s  |  |%s\n' "$pad" "$C_GRN" "$C_BLD" "$eye" "$C_GRN" "$C_BLD" "$eye" "$C_GRN" "$C_RESET"
        printf '%s%s      |   \\   /   \\   /   |%s\n'    "$pad" "$C_GRN" "$C_RESET"
        printf '%s%s       \\   \x27-\x27 .-. \x27-\x27   /%s\n' "$pad" "$C_GRN" "$C_RESET"
        printf '%s%s        \x27.    /   \\    .\x27%s\n'  "$pad" "$C_GRN" "$C_RESET"
        printf '%s%s          |  \x27._._.\x27  |%s\n'   "$pad" "$C_GRN" "$C_RESET"
        printf '%s%s          |  | | | |  |%s\n'          "$pad" "$C_GRN" "$C_RESET"
        printf '%s%s          |  \x27-+-+-\x27  |%s\n'   "$pad" "$C_GRN" "$C_RESET"
        printf '%s%s           \\_________/%s\n\n'         "$pad" "$C_GRN" "$C_RESET"
        printf '%s%s  [%s] %3d%%%s\n'                     "$pad" "$C_GRN" "$bar" "$pct" "$C_RESET"
        printf '%s%s  > %s%s\n'                           "$pad" "$C_GRN" "${phases[$phase_idx]}" "$C_RESET"
        sleep 0.1
    done
    printf '\033[?25h\n'
    printf '%s%s  Press [Enter] to launch console... %s' "$pad" "$C_BLD$C_GRN" "$C_RESET"
    read -r _ || true
    printf '\033[2J\033[H'
}

init_log() {
    mkdir -p "$LOG_DIR" 2>/dev/null || true
    LOG_FILE="$LOG_DIR/menu_$(date +%Y%m%d_%H%M%S).log"
    : >"$LOG_FILE" 2>/dev/null || LOG_FILE=""
}

# -----------------------------------------------------------------------------
# Globals
# -----------------------------------------------------------------------------
ADB="${ADB:-}"
PYTHON="${PYTHON:-}"
TARGET="${TARGET:-}"
SU_ARGS=""
REF_DIR="${REF_DIR:-}"
ETH_HOST_IP="192.168.10.1"
ETH_STB_IP="192.168.10.100"
ETH_STATE_FILE="$LOG_DIR/eth_prev_state.json"
TMPDIR_LOCAL="$(mktemp -d 2>/dev/null || mktemp -d -t jiostb)"
trap 'rm -rf "$TMPDIR_LOCAL"' EXIT

# Safe-to-disable Jio packages (never the hardware/remote/settings critical ones).
DISABLE_PKGS=(
    com.jio.httpupdate
    com.jio.usbupdate
    com.jio.tr069client
    com.rjil.jio.stb.commandreceiver
    com.android.app.jio.voiceassist
    com.google.android.tungsten.setupwraith
    com.droidlogic.mictoggle
    com.jio.product.exploremyremote
    com.omni.sci
    com.jio.jiosmartsecurityserver
    com.omni.touchclient
    com.android.talkback
    com.netflix.partnertoken
    com.reverie.swalekh.abctv
    com.omni.simplesetup
    com.jio.stbwidget
    com.jio.controlcentre
    com.jio.stb.tifextn
    com.rjl.mobileremote.receiver
    com.jio.dialserver
    com.jio.stb.catv
    com.jiostb.fti
    com.media.jio.sso.stb
    com.iwedia.ui.rjio.launcher.reliance
    com.android.deskclock
    com.android.gallery3d
    com.rjil.jiobtsetting
    com.rjil.jiostbsetting
    com.jio.universalsetup
    com.jio.store
    com.jio.yt
    com.jio.screensaver
    com.jio.stb.hotellauncher
    com.jio.appoptimizer
    com.jio.backgroundscheduler
    com.jio.smartmemorymanager
    com.jio.systemstats
    com.jio.bioscopecontentservice
    com.jio.adc.aka
    com.jio.adc.embedded
    com.jio.stb.remotediagnose
    com.jio.stbadservice
    com.jio.stb.jioservice
    com.rjil.podlogservice
    com.aksys.jiogamepad
    com.teamviewer.quicksupport.addon.jio_stb
    # AOSP/Google leftovers that are idle on this box: no RAM change, less surface.
    com.google.android.marvin.talkback
    com.google.android.backdrop
    com.android.musicfx
    com.android.bluetoothmidiservice
    com.android.dynsystem
    com.android.companiondevicemanager
    com.android.sharedstoragebackup
    com.android.backupconfirm
    com.android.wallpaperbackup
    com.android.htmlviewer
)

# Must stay enabled or the BLE remote / settings stack breaks.
# Mirrors AGENTS.md section 1, docs/package_allowlist.md and the enable loop in
# magisk-module/service.sh. Never add these to DISABLE_PKGS: the jio-fixes module
# re-enables them on every boot, so the debloat would fight itself after a reboot.
# NOTE: com.jio.stb.jioservice is deliberately NOT here - it is disabled by
# magisk-module/service.sh (Jio's STB service/telemetry) and belongs in DISABLE_PKGS.
CRITICAL_PKGS=(
    com.jio.remote.btserver
    com.jio.sdk
    com.iwedia.bluetoothconnectionservice
    com.jio.doubletaphome.overlay
    com.jio.overlay.common
    com.jio.stb.bluetooth.profile.overlay
    com.jio.stb.settings.provider.overlay
    com.jio.tvsettings.overlay
)

# Curated apps: package|file|name
# file "playstore" opens that package on the TV Play Store instead of sideloading.
CURATED_APPS=(
    "ca.dstudio.atvlauncher.pro|atv_launcher_pro.apk|ATV Launcher Pro"
    "org.smarttube.stable|smarttube_stable.apk|SmartTube"
    "com.spotify.tv.android|playstore|Spotify"
    "com.amazon.amazonvideo.livingroom|playstore|Prime Video"
    "com.netflix.ninja|playstore|Netflix"
    "com.aurora.store|aurora_store.apk|Aurora Store"
    "com.tcl.browser|browsehere.apk|BrowseHere"
    "com.nuvio.tv|nuvio_tv.apk|Nuvio TV"
    "com.neilturner.aerialviews|playstore|Aerial Views"
)

# Aggressive debloat profile from the reference kit (one_click_setup.ps1).
# NOTE: disables com.jio.sdk, which the PRE-Magisk root path (sdknativeservice)
# needs. Only offered after Magisk root is confirmed.
REF_DEBLOAT_PKGS=(
    com.jio.tr069client
    com.jio.usbupdate
    com.jio.httpupdate
    com.jio.stb.rcuupdate
    com.jio.jiosmartsecurityserver
    com.rjil.jio.stb.commandreceiver
    com.jio.stb.jioservice
    com.jio.sdk
    com.jio.stbadservice
    com.jio.adc.embedded
    com.jio.adc.aka
    com.jio.profileutility
    com.jio.systemstats
    com.rjil.podlogservice
    com.jio.stb.remotediagnose
    com.jio.backgroundscheduler
    com.jio.appoptimizer
    com.jio.smartmemorymanager
    com.teamviewer.quicksupport.addon.jio_stb
    com.aksys.jiogamepad
    com.rjl.mobileremote.receiver
    com.inn.nvengineer
    com.jiostb.inactivitytimer
    com.jio.bioscopecontentservice
    com.iwedia.ui.rjio.launcher.reliance
    com.rjil.jiostbsetting
    com.jio.controlcentre
    com.jio.stbwidget
    com.android.app.jio.voiceassist
    com.jio.product.exploremyremote
    com.jiostb.fti
    com.jio.universalsetup
    com.jio.screensaver
    com.jio.store
    com.jio.yt
    com.jio.stb.catv
    com.jio.stb.hotellauncher
    com.reverie.swalekh.abctv
    com.seraphic.openinet.pre
    com.ottplay.ottplay
    com.jiotv.sonyliv
    com.zee5.aosp
    com.suntv.sunnxt
    com.hoichoi.mitv
    com.etvwin.androidtv
    com.jio.myhome.mediasharedmp
    com.jio.myjiotv
    com.jio.media.livetv
    com.jio.media.jiotvplus
    com.netflix.partnertoken
    com.omni.simplesetup
    com.omni.sci
    com.omni.touchclient
    com.android.deskclock
    com.android.gallery3d
    com.jio.dialserver
    com.media.jio.sso.stb
    com.android.printspooler
    com.android.talkback
    com.svox.pico
    com.android.camera2
    com.android.music
    com.android.cts.ctsshim
    com.android.cts.priv.ctsshim
)

# Packages re-enabled by the reference restore_stb.sh (rollback to stock Jio).
ROLLBACK_PKGS=(
    com.iwedia.ui.rjio.launcher.reliance
    com.rjil.jiostbsetting
    com.rjil.jiobtsetting
    com.jio.stb.settings.provider.overlay
    com.jio.tvsettings.overlay
    com.jio.stbwidget
    com.jio.controlcentre
    com.android.app.jio.voiceassist
    com.jio.product.exploremyremote
    com.jiostb.fti
    com.jio.universalsetup
    com.jio.screensaver
    com.jio.stb.catv
    com.jio.store
    com.jio.yt
    com.jio.stb.hotellauncher
    com.jio.tr069client
    com.jio.usbupdate
    com.jio.httpupdate
    com.jio.stb.rcuupdate
    com.jio.jiosmartsecurityserver
    com.rjil.jio.stb.commandreceiver
    com.jio.stb.jioservice
    com.jio.sdk
    com.jio.stbadservice
    com.jio.adc.embedded
    com.jio.adc.aka
    com.jio.profileutility
    com.jio.systemstats
    com.rjil.podlogservice
    com.jio.stb.remotediagnose
    com.jio.backgroundscheduler
    com.jio.appoptimizer
    com.jio.smartmemorymanager
    com.teamviewer.quicksupport.addon.jio_stb
    com.aksys.jiogamepad
    com.rjl.mobileremote.receiver
    com.inn.nvengineer
    com.jio.myhome.mediasharedmp
    com.jio.myjiotv
    com.jio.media.livetv
    com.jio.media.jiotvplus
    com.netflix.partnertoken
    com.omni.simplesetup
    com.omni.sci
    com.omni.touchclient
    com.android.deskclock
    com.android.gallery3d
    com.android.printspooler
    com.android.talkback
    com.android.dreams.basic
    com.android.camera2
    com.android.music
    com.android.cts.ctsshim
    com.android.cts.priv.ctsshim
    com.google.android.marvin.talkback
    com.google.android.backdrop
    com.android.musicfx
    com.android.bluetoothmidiservice
    com.android.dynsystem
    com.android.companiondevicemanager
    com.android.sharedstoragebackup
    com.android.backupconfirm
    com.android.wallpaperbackup
    com.android.htmlviewer
)

# -----------------------------------------------------------------------------
# Small helpers
# -----------------------------------------------------------------------------
native_path() {
    if command -v cygpath >/dev/null 2>&1; then
        cygpath -w "$1"
    else
        printf '%s' "$1"
    fi
}

ask() { # ask "prompt" [default]  -> prints ONLY the answer on stdout
    local prompt="$1" def="${2:-}" ans=""
    printf '%s' "$prompt" >&2
    if ! read -r ans; then
        printf '\n' >&2
        ans="$def"
    fi
    [ -z "$ans" ] && ans="$def"
    printf '%s' "$ans"
}

confirm_yes() { # confirm_yes "message"
    local ans=""
    printf '%s' "${1:-Type YES to continue: }" >&2
    if ! read -r ans; then
        printf '\n' >&2
        return 1
    fi
    [ "$ans" = "YES" ]
}

yn() { # yn "prompt" [default]  -> 0 = yes, 1 = no (accepts y/Y/yes/YES)
    local ans
    ans="$(ask "$1" "${2:-N}")"
    case "$ans" in
        y|Y|yes|YES|Yes|yEs) return 0 ;;
        *) return 1 ;;
    esac
}

pause() { read -r -p "Press Enter to continue..." _ || true; }

local_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        printf ''
    fi
}

# -----------------------------------------------------------------------------
# ADB plumbing
# -----------------------------------------------------------------------------
resolve_adb() {
    if [ -n "$ADB" ]; then
        if [ -f "$ADB" ] || command -v "$ADB" >/dev/null 2>&1; then
            return 0
        fi
    fi
    local c ref
    for c in \
        "$TOOLS_DIR/platform-tools/adb.exe" \
        "$TOOLS_DIR/platform-tools/adb" \
        "$TOOLS_DIR/adb.exe" \
        "$TOOLS_DIR/adb"; do
        if [ -f "$c" ]; then ADB="$c"; return 0; fi
    done
    for c in adb adb.exe; do
        if command -v "$c" >/dev/null 2>&1; then
            ADB="$(command -v "$c")"
            return 0
        fi
    done
    if ref="$(find_reference)"; then
        if [ -f "$ref/Enable DeveloperOptions/adb.exe" ]; then
            ADB="$ref/Enable DeveloperOptions/adb.exe"
            return 0
        fi
        if [ -f "$ref/Enable DeveloperOptions/adb" ]; then
            ADB="$ref/Enable DeveloperOptions/adb"
            return 0
        fi
    fi
    for c in \
        "$REPO_ROOT/../platform-tools-latest-windows/platform-tools/adb.exe" \
        "$HOME/Downloads/platform-tools-latest-windows/platform-tools/adb.exe" \
        "$HOME/Downloads/platform-tools/platform-tools/adb.exe" \
        "$HOME/platform-tools/adb.exe" \
        "$HOME/Library/Android/sdk/platform-tools/adb" \
        "/usr/local/bin/adb" "/usr/bin/adb" "/opt/homebrew/bin/adb"; do
        if [ -f "$c" ]; then ADB="$c"; return 0; fi
    done
    if [ -n "${LOCALAPPDATA:-}" ] && command -v cygpath >/dev/null 2>&1; then
        c="$(cygpath -u "$LOCALAPPDATA")/Android/Sdk/platform-tools/adb.exe"
        if [ -f "$c" ]; then ADB="$c"; return 0; fi
    fi
    if [ -t 0 ]; then
        printf 'adb not found. Full path to adb (empty to abort): '
        read -r c || true
        if [ -n "$c" ] && [ -f "$c" ]; then ADB="$c"; return 0; fi
    fi
    return 1
}

adb_t() {
    # stdin is detached on purpose: "adb shell" otherwise forwards/drains the
    # terminal input that the menu itself is reading.
    if [ -n "$TARGET" ]; then
        "$ADB" -s "$TARGET" "$@" </dev/null
    else
        "$ADB" "$@" </dev/null
    fi
}

valid_target() {
    local t="${1:-}"
    [ -n "$t" ] || return 1
    [[ "$t" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+:[0-9]+$ ]] && return 0
    [[ "$t" =~ ^[A-Za-z0-9._:-]+$ ]] && return 0
    return 1
}

connect_target() {
    if [ -n "$TARGET" ] && [[ "$TARGET" == *:* ]]; then
        if "$ADB" devices </dev/null 2>/dev/null | tr -d '\r' | grep -qE "^${TARGET}[[:space:]]+offline$"; then
            "$ADB" disconnect "$TARGET" </dev/null >/dev/null 2>&1 || true
        fi
        "$ADB" connect "$TARGET" </dev/null >/dev/null 2>&1
    fi
}

is_online() { adb_t shell true >/dev/null 2>&1; }

wait_for_adb() { # wait_for_adb [attempts]
    local i n="${1:-8}"
    local -a spin=('|' '/' '-' '\')
    for i in $(seq 1 "$n"); do
        connect_target
        if is_online; then
            [ -t 1 ] && printf '\r\033[K'
            return 0
        fi
        if [ -t 1 ]; then
            printf '\r\033[K  %s[%s]%s Connecting to %s (%d/%d)...' "$C_CYN" "${spin[$(( (i - 1) % 4 ))]}" "$C_RESET" "${TARGET:-device}" "$i" "$n"
        else
            printf '.'
        fi
        sleep 3
    done
    printf '\n'
    return 1
}

wait_for_boot() {
    local i bc
    local -a spin=('|' '/' '-' '\')
    info "Waiting for STB to reboot..."
    sleep 5
    for i in $(seq 1 60); do
        connect_target
        bc=$(adb_t shell getprop sys.boot_completed 2>/dev/null | tr -d '\r\n')
        if [ "$bc" = "1" ]; then
            [ -t 1 ] && printf '\r\033[K'
            ok "Box is back online."
            return 0
        fi
        if [ -t 1 ]; then
            printf '\r\033[K  %s[%s]%s Waiting for boot (%d/60)...' "$C_CYN" "${spin[$(( (i - 1) % 4 ))]}" "$C_RESET" "$i"
        else
            printf '.'
        fi
        sleep 3
    done
    printf '\n'
    err "Timed out waiting for the box to boot."
    return 1
}

scan_network_adb() {
    resolve_python || return 1
    local scanner="$REPO_ROOT/scripts/scan_adb.py"
    [ -f "$scanner" ] || return 1

    local out_file="$TMPDIR_LOCAL/scan_adb.out"
    : >"$out_file"
    info "Scanning local network for ADB (:5555)..." >&2
    "$PYTHON" "$(native_path "$scanner")" >"$out_file" 2> >(
        while IFS= read -r line; do
            line="${line%$'\r'}"
            case "$line" in
                PROGRESS\ *)
                    local c t
                    read -r _ c t <<<"$line"
                    progress_bar "$c" "$t" "Scanning subnet..." >&2
                    ;;
            esac
        done
    )
    tr -d '\r' <"$out_file"
}

auto_discover_and_connect() {
    # 1. Check if any device is already attached / unauthorized
    local dev_lines
    dev_lines="$("$ADB" devices </dev/null 2>/dev/null | tr -d '\r' | sed '1d' | sed '/^$/d')"
    if printf '%s\n' "$dev_lines" | grep -q "unauthorized"; then
        local unauth_id
        unauth_id="$(printf '%s\n' "$dev_lines" | awk '/unauthorized/{print $1; exit}')"
        warn "Device $unauth_id is 'unauthorized'!"
        say "Look at your TV screen, tick 'Always allow from this computer', and press OK."
        local j
        for j in $(seq 1 10); do
            progress_bar "$j" 10 "Waiting for TV authorization..."
            sleep 2
            if "$ADB" -s "$unauth_id" shell true >/dev/null 2>&1; then
                TARGET="$unauth_id"
                printf '%s\n' "$TARGET" >"$CONFIG_FILE" 2>/dev/null || true
                ok "Authorized and connected to $TARGET!"
                return 0
            fi
        done
    fi

    # 2. Scan network for :5555
    local found_ips
    found_ips="$(scan_network_adb || true)"
    local -a candidates=()
    local line
    while IFS= read -r line; do
        line="${line%$'\r'}"
        [[ "$line" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+:[0-9]+$ ]] && candidates+=("$line")
    done <<<"$found_ips"

    # Also include any already-online USB/TCP device from `adb devices`
    while IFS= read -r line; do
        local id state
        id="$(printf '%s' "$line" | awk '{print $1}')"
        state="$(printf '%s' "$line" | awk '{print $2}')"
        if [ -n "$id" ] && [ "$state" = "device" ]; then
            local dup=0 c
            for c in "${candidates[@]}"; do [ "$c" = "$id" ] && dup=1; done
            [ "$dup" -eq 0 ] && candidates+=("$id")
        fi
    done <<<"$dev_lines"

    if [ "${#candidates[@]}" -eq 0 ]; then
        warn "No ADB devices found on the local network."
        if is_windows_shell && [ -f "$ETH_STATE_FILE" ]; then
            warn "Note: Your PC Ethernet adapter is still on static $ETH_HOST_IP."
            say "If the STB is on Wi-Fi instead of Direct Ethernet, restore Ethernet to DHCP."
            case "$(ask 'Restore PC Ethernet to DHCP and re-scan? [y/N]: ' 'N')" in
                y|Y|yes|YES)
                    eth_restore_windows || true
                    auto_discover_and_connect && return 0
                    ;;
            esac
        fi
        say "Troubleshooting:"
        say "  - On a stock box, ADB is locked until you run Step 1 (Unlock ADB)."
        say "  - Make sure the STB is powered on and on the same network/cable."
        case "$(ask 'Launch Step 1 (Unlock ADB) now? [Y/n]: ' 'Y')" in
            y|Y|yes|YES)
                step_unlock_adb || return 1
                say ""
                info "ADB unlock done. The PC Ethernet port is back on DHCP."
                say "Plug the STB into your router / turn on its Wi-Fi, then press Enter to scan again."
                read -r -p "Press Enter to re-scan..." _ || true
                auto_discover_and_connect && return 0
                ;;
        esac
        return 1
    fi

    say ""
    ok "Discovered ${#candidates[@]} ADB device(s):"
    local idx=1 c model status_tag
    for c in "${candidates[@]}"; do
        [[ "$c" == *:* ]] && "$ADB" connect "$c" </dev/null >/dev/null 2>&1 || true
        if "$ADB" -s "$c" shell true >/dev/null 2>&1; then
            model="$("$ADB" -s "$c" shell getprop ro.product.model 2>/dev/null | tr -d '\r\n')"
            status_tag="${C_GRN}online${C_RESET} (${model:-Android})"
        else
            status_tag="${C_YEL}needs TV auth / offline${C_RESET}"
        fi
        printf '  [%d] %-22s %b\n' "$idx" "$c" "$status_tag"
        idx=$((idx + 1))
    done

    local pick=1
    if [ "${#candidates[@]}" -gt 1 ]; then
        pick="$(ask "Connect to which device? [1-${#candidates[@]}, default 1]: " "1")"
    else
        case "$(ask "Connect to ${candidates[0]}? [Y/n]: " 'Y')" in
            y|Y|yes|YES) pick=1 ;;
            *) return 1 ;;
        esac
    fi

    if [[ "$pick" =~ ^[0-9]+$ ]] && [ "$pick" -ge 1 ] && [ "$pick" -le "${#candidates[@]}" ]; then
        TARGET="${candidates[$((pick - 1))]}"
        SU_ARGS=""
        printf '%s\n' "$TARGET" >"$CONFIG_FILE" 2>/dev/null || true
        if wait_for_adb 4; then
            ok "Connected to $TARGET."
            return 0
        fi
    fi
    return 1
}

require_device() {
    if [ -z "$ADB" ]; then
        resolve_adb || {
            err "adb not found. Place platform-tools next to this repo or pass --adb PATH."
            return 1
        }
    fi
    if is_online; then return 0; fi
    warn "No ADB device at ${TARGET:-<default>}; trying to reconnect..."
    if wait_for_adb 3; then return 0; fi
    auto_discover_and_connect && return 0
    err "Still no ADB connection."
    return 1
}

dev_getprop() { adb_t shell "getprop $1" 2>/dev/null | tr -d '\r\n'; }
dev_shell() { adb_t shell "$@" 2>/dev/null | tr -d '\r'; }

pkg_installed() {
    adb_t shell "pm list packages" 2>/dev/null | tr -d '\r' | grep -qxF "package:$1"
}

pkg_disabled() {
    adb_t shell "pm list packages -d" 2>/dev/null | tr -d '\r' | grep -qxF "package:$1"
}

# Installed at all (enabled or disabled)?
pkg_present() {
    adb_t shell "pm list packages" 2>/dev/null | tr -d '\r' | grep -qxF "package:$1"
}

# Not running / not reachable: disabled OR not installed at all (e.g. hidden by
# a Magisk .replace or removed with pm uninstall). Used by the verifier so a
# debloated package that is gone counts as "as expected", not as a failure.
pkg_not_active() {
    pkg_disabled "$1" && return 0
    pkg_present "$1" && return 1
    return 0
}

# com.google.android.youtube.tv is the real YouTube TV app on a stock box, but on a
# finished box it is the ATV SmartTube bridge stub (AGENTS.md section 4). Never
# uninstall/disable it once the bridge component is present.
is_youtube_bridge() {
    adb_t shell "dumpsys package com.google.android.youtube.tv" 2>/dev/null \
        | tr -d '\r' | grep -q "amazonsmartyoutubetv"
}

install_apk_if_needed() { # install_apk_if_needed <pkg> <release-filename> <label>
    local pkg="$1" asset="$2" label="${3:-$1}" apk="" rc=0
    if pkg_installed "$pkg"; then
        ok "$label ($pkg) is already installed."
        case "$(ask "Re-install/update $label? [y/N]: " 'N')" in
            y|Y|yes|YES) ;;
            *) return 0 ;;
        esac
    fi
    apk="$(find_tool "$(basename "$asset")")"
    [ -z "$apk" ] && { apk="$(ensure_asset "$asset")" || apk=""; }
    if [ -z "$apk" ] || [ ! -f "$apk" ]; then
        warn "$label package could not be downloaded."
        return 1
    fi
    info "Installing $label ($(basename "$apk"))..."
    adb_t install -r "$(native_path "$apk")" 2>&1 | tr -d '\r' | tail -n 3
    rc=${PIPESTATUS[0]}
    if [ "$rc" -ne 0 ] || ! pkg_installed "$pkg"; then
        err "$label install failed (rc=$rc)."
        return 1
    fi
    return 0
}

push_file() { # push_file <local> <remote>
    local src dst rc
    src="$(native_path "$1")"
    dst="$2"
    if [ ! -f "$1" ]; then
        err "Missing local file: $1"
        return 1
    fi
    info "pushing $(basename "$1") -> $dst"
    if [ -n "$TARGET" ]; then
        "$ADB" -s "$TARGET" push "$src" "$dst" </dev/null 2>&1 | tee_log
    else
        "$ADB" push "$src" "$dst" </dev/null 2>&1 | tee_log
    fi
    rc=${PIPESTATUS[0]}
    return "$rc"
}

# -----------------------------------------------------------------------------
# Root plumbing
# -----------------------------------------------------------------------------
detect_su_style() {
    if [ -n "$SU_ARGS" ]; then return 0; fi
    if adb_t shell "su -M -c true" >/dev/null 2>&1; then
        SU_ARGS="-M -c"
        return 0
    fi
    if adb_t shell "su -c true" >/dev/null 2>&1; then
        SU_ARGS="-c"
        return 0
    fi
    err "su is not available (Magisk missing, or 'Shell' not granted root in Magisk)."
    return 1
}

require_root() {
    local out
    while true; do
        if detect_su_style; then
            info "Checking root (allow the Magisk prompt on the TV if it appears)..."
            out=$(adb_t shell "su $SU_ARGS id" 2>&1 | tr -d '\r')
            case "$out" in
                *uid=0*)
                    ok "Root OK: $out"
                    return 0
                    ;;
            esac
        fi
        err "Root not available: ${out:-su denied or missing}"
        if pkg_installed com.topjohnwu.magisk; then
            warn "Magisk IS installed. On the TV: Magisk -> Superuser -> 'Show system apps' -> toggle Shell ON."
            adb_t shell "monkey -p com.topjohnwu.magisk -c android.intent.category.LAUNCHER 1" >/dev/null 2>&1 || true
            case "$(ask 'Retry root check now? [Y/n]: ' 'Y')" in
                y|Y|yes|YES) SU_ARGS=""; continue ;;
                *) return 1 ;;
            esac
        else
            warn "Magisk is not installed yet — run Step 5 (Backup + Magisk) and Step 6 (Flash boot) first."
            return 1
        fi
    done
}

ensure_rootshell() {
    local jar="$HK_DIR/rootshell2.jar"
    if [ ! -f "$jar" ]; then
        err "Missing $jar"
        return 1
    fi
    if ! adb_t shell "service check com.jio.sdk.sdknativeservice" 2>/dev/null | grep -q found; then
        warn "com.jio.sdk.sdknativeservice is not running (needed for pre-Magisk root)."
        warn "Try: adb -s ${TARGET:-<device>} shell pm enable com.jio.sdk  then reboot."
        return 1
    fi
    adb_t push "$(native_path "$jar")" /data/local/tmp/rootshell2.jar >/dev/null 2>&1 || {
        err "Failed to push rootshell2.jar"
        return 1
    }
    return 0
}

# Run a command as root through the sdknativeservice exploit (pre-Magisk).
rootshell() { # rootshell "command without single quotes"
    adb_t shell "CLASSPATH=/data/local/tmp/rootshell2.jar /system/bin/app_process / RootShell2 -c '$1'" 2>&1 | tr -d '\r'
}

# Push a local shell script and run it as root as ONE token.
# (adb shell strips inner quotes; inline "su -c 'a; b'" silently runs only 'a'.)
run_root_script() { # run_root_script <local file> <remote name>
    local localf="$1" remote="/data/local/tmp/$2" rc
    detect_su_style || return 1
    adb_t push "$(native_path "$localf")" "$remote" >/dev/null 2>&1 || {
        err "Failed to push $2"
        return 1
    }
    adb_t shell "chmod 755 $remote" >/dev/null 2>&1
    adb_t shell "su $SU_ARGS $remote" 2>&1 | tee -a "$LOG_FILE" | tr -d '\r'
    rc=${PIPESTATUS[0]}
    adb_t shell "rm -f $remote" >/dev/null 2>&1
    return $rc
}

# -----------------------------------------------------------------------------
# BootEnv / CVE-2024-31317
# -----------------------------------------------------------------------------
preflight_gate() {
    local asb asb_int hid
    asb="$(dev_getprop ro.build.version.security_patch)"
    asb_int="$(printf '%s' "$asb" | tr -cd '0-9')"
    if [ -n "$asb_int" ] && [ "$asb_int" -ge 20240601 ] 2>/dev/null; then
        err "Security patch level is $asb (>= 2024-06-01)."
        err "CVE-2024-31317 is patched on this firmware — refusing to continue."
        return 1
    fi
    hid="$(adb_t shell 'settings get global hidden_api_blacklist_exemptions' 2>/dev/null | tr -d '\r\n')"
    if [ "$hid" != "null" ]; then
        err "hidden_api_blacklist_exemptions is not null: ${hid:-<empty>}"
        warn "Clean it first or the next boot will loop:"
        warn "  adb -s ${TARGET:-<device>} shell settings delete global hidden_api_blacklist_exemptions"
        return 1
    fi
    return 0
}

invoke_bootenv() { # invoke_bootenv "BootEnv arguments"
    local args="$1" jar b64 cmd payload rem
    jar="$HK_DIR/bootenv.jar"
    if [ ! -f "$jar" ]; then
        err "Missing $jar (tools/unlock-toolkit)."
        return 1
    fi
    preflight_gate || return 1

    b64="$(base64 <"$jar" | tr -d '\n')"
    cmd="echo $b64 | base64 -d > /cache/be.jar && CLASSPATH=/cache/be.jar:/vendor/framework/droidlogic.jar /system/bin/app_process / BootEnv $args"
    payload="$(printf 'LClass1;->method1(\n14\n--runtime-args\n--setuid=1000\n--setgid=1000\n--setgroups=1000\n--runtime-flags=43267\n--target-sdk-version=29\n--nice-name=bootenv31317\n--invoke-with\n%s ;\n--app-data-dir=/data/user/0/com.android.tv.settings\n--seinfo=platform:system_app:targetSdkVersion=29:complete\n--package-name=com.android.tv.settings\nandroid.app.ActivityThread' "$cmd")"

    info "Injecting CVE-2024-31317 payload (one shot per boot)..."
    adb_t shell "logcat -c" >/dev/null 2>&1
    adb_t shell "settings put global hidden_api_blacklist_exemptions '$payload'" >/dev/null 2>&1
    adb_t shell "am force-stop com.android.tv.settings" >/dev/null 2>&1
    sleep 1
    adb_t shell "am start -n com.android.tv.settings/.MainSettings" >/dev/null 2>&1
    sleep 2

    adb_t shell "settings delete global hidden_api_blacklist_exemptions" >/dev/null 2>&1
    rem="$(adb_t shell 'settings get global hidden_api_blacklist_exemptions' 2>/dev/null | tr -d '\r\n')"
    if [ "$rem" != "null" ]; then
        adb_t shell "settings delete global hidden_api_blacklist_exemptions" >/dev/null 2>&1
        rem="$(adb_t shell 'settings get global hidden_api_blacklist_exemptions' 2>/dev/null | tr -d '\r\n')"
    fi
    if [ "$rem" != "null" ]; then
        err "CRITICAL: hidden_api_blacklist_exemptions is still '$rem'."
        err "Do NOT reboot. Clear it manually first."
        return 1
    fi
    ok "Payload cleaned (null). Waiting for BootEnv to run..."
    sleep 10
    adb_t shell "logcat -d | grep BootEnv" 2>/dev/null | tr -d '\r'
    return 0
}

# -----------------------------------------------------------------------------
# Tool discovery
# -----------------------------------------------------------------------------
find_tool() { find "$TOOLS_DIR" -maxdepth 1 -iname "$1" 2>/dev/null | head -n 1; }

# -----------------------------------------------------------------------------
# Release-hosted assets
# The big APKs/zips are not committed. A step downloads a file only at the
# moment it is about to install it, into tools/, and reuses a non-empty local
# copy after that. No checksum is computed. Spotify and Aerial Views are
# installed from the Play Store on the TV, not from this release.
# Override the mirror with ASSET_BASE_URL=... if needed.
# -----------------------------------------------------------------------------
ASSET_BASE_URL="${ASSET_BASE_URL:-https://github.com/tro6/flash-tool/releases/download/v1.0.0}"

is_release_asset() {
    case "$1" in
        atv_launcher_pro.apk|ATV_SYTV_Bridge.apk|aurora_store.apk|browsehere.apk|\
        com.google.android.inputmethod.latin.apkm|com.google.android.katniss.apkm|\
        Magisk-v31.1.apk|MaterialFiles-v1.7.5.apk|MGM-MindTheGapps-11.0.0-arm-ATV.zip|\
        nuvio_tv.apk|smarttube_stable.apk|tvkeys.apk)
            return 0 ;;
        *) return 1 ;;
    esac
}

ensure_asset() { # ensure_asset <filename> -> prints the local path (messages on stderr)
    local file="$1" dest="$TOOLS_DIR/$1" url
    if [ -f "$dest" ] && [ -s "$dest" ]; then
        printf '%s' "$dest"
        return 0
    fi
    if ! is_release_asset "$file"; then
        err "Not on the release page: $file" >&2
        return 1
    fi

    mkdir -p "$TOOLS_DIR" 2>/dev/null || true
    url="$ASSET_BASE_URL/$file"
    info "Downloading $file ..." >&2
    rm -f "$dest.part" 2>/dev/null || true
    if command -v curl >/dev/null 2>&1; then
        ( cd "$TOOLS_DIR" && curl -fL --retry 3 --retry-delay 2 --connect-timeout 20 -o "$file.part" "$url" ) >&2 || {
            rm -f "$dest.part" 2>/dev/null || true
            err "Download failed: $url" >&2
            return 1
        }
    elif command -v wget >/dev/null 2>&1; then
        ( cd "$TOOLS_DIR" && wget -O "$file.part" "$url" ) >&2 || {
            rm -f "$dest.part" 2>/dev/null || true
            err "Download failed: $url" >&2
            return 1
        }
    elif is_windows_shell; then
        ( cd "$TOOLS_DIR" && powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass \
            -Command "Invoke-WebRequest -UseBasicParsing -Uri '$url' -OutFile '$file.part'" ) >&2 || {
            rm -f "$dest.part" 2>/dev/null || true
            err "Download failed: $url" >&2
            return 1
        }
    else
        err "Neither curl nor wget is available; cannot download $file" >&2
        return 1
    fi

    if [ ! -s "$dest.part" ]; then
        err "Download of $file was empty." >&2
        rm -f "$dest.part" 2>/dev/null || true
        return 1
    fi
    mv -f "$dest.part" "$dest" || return 1
    ok "$file downloaded." >&2
    printf '%s' "$dest"
}

# -----------------------------------------------------------------------------
# jio-fixes.zip is built from magisk-module/ instead of being committed: the
# sources live in the repo, the ~25 MB zip does not. Rebuild whenever any module
# file is newer than the local zip.
# -----------------------------------------------------------------------------
JIO_FIXES_SRC="$REPO_ROOT/magisk-module"
JIO_FIXES_ZIP="$TOOLS_DIR/jio-fixes.zip"

zip_dir() { # zip_dir <srcdir> <outzip> -> 0 on success
    local src="$1" out="$2"
    if command -v zip >/dev/null 2>&1; then
        ( cd "$src" && zip -qr "$out" . ) >&2 && return 0
        return 1
    fi
    if resolve_python; then
        "$PYTHON" - "$(native_path "$src")" "$(native_path "$out")" <<'PY' >&2
import os, sys, zipfile
src, out = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for root, _dirs, files in os.walk(src):
        for name in files:
            path = os.path.join(root, name)
            rel = os.path.relpath(path, src).replace("\\", "/")
            info = zipfile.ZipInfo.from_file(path, rel)
            if name == "update-binary" or rel.endswith((".sh", ".prop")):
                info.external_attr = (0o100755 << 16)
            with open(path, "rb") as fh:
                z.writestr(info, fh.read(), zipfile.ZIP_DEFLATED)
PY
        return $?
    fi
    if command -v powershell.exe >/dev/null 2>&1; then
        powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "
Add-Type -AssemblyName System.IO.Compression.FileSystem
\$src='$(native_path "$src")'; \$out='$(native_path "$out")'
if (Test-Path \$out) { Remove-Item -Force \$out }
[System.IO.Compression.ZipFile]::CreateFromDirectory(\$src, \$out, 'Optimal', \$false)
" >&2 && return 0
    fi
    err "Need zip, Python 3 or PowerShell to build jio-fixes.zip" >&2
    return 1
}

jio_fixes_stale() { # 0 when the zip is missing or older than the module sources
    [ -f "$JIO_FIXES_ZIP" ] || return 0
    [ -d "$JIO_FIXES_SRC" ] || return 1
    [ -n "$(find "$JIO_FIXES_SRC" -type f -newer "$JIO_FIXES_ZIP" 2>/dev/null | head -n 1)" ]
}

ensure_jio_fixes_zip() { # ensure_jio_fixes_zip -> prints the local zip path
    if ! jio_fixes_stale; then
        printf '%s' "$JIO_FIXES_ZIP"
        return 0
    fi
    if [ ! -d "$JIO_FIXES_SRC" ]; then
        err "Missing $JIO_FIXES_SRC and no local jio-fixes.zip to fall back on." >&2
        return 1
    fi

    mkdir -p "$TOOLS_DIR" 2>/dev/null || true
    info "Building jio-fixes.zip from magisk-module/ ..." >&2
    rm -f "$JIO_FIXES_ZIP.part" 2>/dev/null || true
    if ! zip_dir "$JIO_FIXES_SRC" "$JIO_FIXES_ZIP.part"; then
        rm -f "$JIO_FIXES_ZIP.part" 2>/dev/null || true
        err "Could not build jio-fixes.zip" >&2
        return 1
    fi

    # A Magisk module must have module.prop and the installer at the zip root.
    local listing=""
    if command -v unzip >/dev/null 2>&1; then
        listing="$(unzip -Z1 "$JIO_FIXES_ZIP.part" 2>/dev/null | tr -d '\r')"
    elif resolve_python; then
        listing="$("$PYTHON" -c 'import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    print("\n".join(z.namelist()))' "$(native_path "$JIO_FIXES_ZIP.part")" 2>/dev/null | tr -d '\r')"
    fi
    if [ -n "$listing" ]; then
        case "$listing" in
            *module.prop*) ;;
            *) err "Built jio-fixes.zip has no module.prop — refusing to use it." >&2
               rm -f "$JIO_FIXES_ZIP.part"; return 1 ;;
        esac
        case "$listing" in
            *META-INF/com/google/android/update-binary*) ;;
            *) err "Built jio-fixes.zip has no META-INF installer — refusing to use it." >&2
               rm -f "$JIO_FIXES_ZIP.part"; return 1 ;;
        esac
    fi

    mv -f "$JIO_FIXES_ZIP.part" "$JIO_FIXES_ZIP" || return 1
    ok "jio-fixes.zip built from source ($(wc -c <"$JIO_FIXES_ZIP" | tr -d ' ') bytes)" >&2
    printf '%s' "$JIO_FIXES_ZIP"
}

install_pkg_bundle() { # install_pkg_bundle <path.apk|path.apkm>
    local pkg_file="$1"
    [ -f "$pkg_file" ] || return 1
    case "$pkg_file" in
        *.apkm|*.APKM)
            local apkm_dir rc
            apkm_dir="$(mktemp -d "$TMPDIR_LOCAL/apkm.XXXXXX")"
            if command -v unzip >/dev/null 2>&1; then
                unzip -q -o "$pkg_file" '*.apk' -d "$apkm_dir" 2>/dev/null || true
            elif resolve_python; then
                "$PYTHON" -c 'import zipfile, sys
with zipfile.ZipFile(sys.argv[1]) as z:
    for n in z.namelist():
        if n.lower().endswith(".apk") and "/" not in n:
            z.extract(n, sys.argv[2])' "$(native_path "$pkg_file")" "$(native_path "$apkm_dir")" 2>/dev/null || true
            else
                err "Need unzip or Python 3 to extract $(basename "$pkg_file")."
                rm -rf "$apkm_dir"
                return 1
            fi
            local -a split_apks=()
            local f
            for f in "$apkm_dir"/*.apk; do
                [ -f "$f" ] && split_apks+=("$(native_path "$f")")
            done
            if [ "${#split_apks[@]}" -eq 0 ]; then
                err "No .apk splits found inside $(basename "$pkg_file")."
                rm -rf "$apkm_dir"
                return 1
            fi
            adb_t install-multiple -r "${split_apks[@]}" 2>&1 | tr -d '\r' | tail -n 2
            rc=${PIPESTATUS[0]}
            rm -rf "$apkm_dir"
            return "$rc"
            ;;
        *)
            adb_t install -r "$(native_path "$pkg_file")" 2>&1 | tr -d '\r' | tail -n 2
            return "${PIPESTATUS[0]}"
            ;;
    esac
}

# Google Keyboard (Gboard). An installed copy is left alone unless the operator
# asks for a re-install. The release file is downloaded only in that case, or
# when Gboard is missing. Play Store is the fallback when the download fails.
install_gboard() { # install_gboard -> 0 when Gboard ends up installed
    local apk=""
    apk="$(find_tool '*inputmethod.latin*.apkm')"
    [ -z "$apk" ] && apk="$(find_tool '*inputmethod.latin*.apk')"
    [ -z "$apk" ] && apk="$(find_tool '*gboard*.apk*')"
    [ -z "$apk" ] && apk="$(find_tool '*latinime*.apk*')"
    [ -z "$apk" ] && apk="$(find_tool '*keyboard*.apk*')"

    if pkg_installed com.google.android.inputmethod.latin; then
        ok "Gboard is already installed (re-install only on request)."
        if yn 'Re-install the Gboard package from the release? [y/N]: ' 'N'; then
            apk="$(ensure_asset com.google.android.inputmethod.latin.apkm)" || apk=""
            if [ -n "$apk" ]; then
                info "Installing $(basename "$apk")..."
                install_pkg_bundle "$apk" || warn "Gboard re-install failed."
            else
                warn "Gboard package could not be downloaded — keeping the installed one."
            fi
        else
            info "Keeping the installed Gboard APK — only enabling it."
        fi
    else
        [ -z "$apk" ] && { apk="$(ensure_asset com.google.android.inputmethod.latin.apkm)" || apk=""; }
        if [ -n "$apk" ]; then
            info "Installing Gboard ($(basename "$apk"))..."
            install_pkg_bundle "$apk" || warn "Gboard install failed."
        fi
    fi

    if ! pkg_installed com.google.android.inputmethod.latin; then
        warn "Gboard is not installed — opening Play Store on the TV."
        adb_t shell "am start -a android.intent.action.VIEW -d 'market://details?id=com.google.android.inputmethod.latin'" >/dev/null 2>&1 || true
        read -r -p "Install Gboard on the TV, then press Enter to continue... " _ || true
        if ! pkg_installed com.google.android.inputmethod.latin; then
            warn "Gboard is still not installed — skipping IME activation."
            return 1
        fi
    fi

    adb_t shell "pm enable com.google.android.inputmethod.latin" >/dev/null 2>&1 || true
    adb_t shell "settings put secure show_ime_with_hard_keyboard 1" >/dev/null 2>&1
    adb_t shell "ime enable com.google.android.inputmethod.latin/com.android.inputmethod.latin.LatinIME" >/dev/null 2>&1
    adb_t shell "ime set com.google.android.inputmethod.latin/com.android.inputmethod.latin.LatinIME" >/dev/null 2>&1
    ok "Gboard enabled and set as default IME."
    return 0
}

# SmartTube is what the voice bridge forwards to (the bridge itself has zero
# permissions and cannot play anything). Idempotent.
install_smarttube() { # install_smarttube
    local st out
    if pkg_installed org.smarttube.stable || pkg_installed org.smarttube.beta; then
        ok "SmartTube is already installed."
        return 0
    fi
    st="$(ensure_asset smarttube_stable.apk)" || { err "SmartTube package could not be downloaded."; return 1; }
    info "Installing SmartTube ($(basename "$st"))..."
    out="$(adb_t install -r "$(native_path "$st")" 2>&1 | tr -d '\r')"
    printf '%s\n' "$out" | tail -n 2
    case "$out" in
        *Success*) ok "SmartTube installed."; return 0 ;;
        *) err "SmartTube install failed."; return 1 ;;
    esac
}

# Core behaviour on this box: the REAL YouTube TV app is removed and replaced, in
# place, by the ATV SmartTube bridge under the SAME package name
# (com.google.android.youtube.tv). Result: real YouTube does not exist, the bridge
# does, and `katniss` voice results land in SmartTube. Used by Step 7 (debloat) and
# re-runnable from Step 8. Pass "force" to replace an already-present bridge.
ensure_youtube_bridge() { # ensure_youtube_bridge [force] -> 0 when the bridge is installed
    local force="${1:-0}" bridge out
    if is_youtube_bridge && [ "$force" -eq 0 ]; then
        ok "com.google.android.youtube.tv is already the ATV SmartTube bridge."
        return 0
    fi
    bridge="$(ensure_asset ATV_SYTV_Bridge.apk)" || { err "Bridge package could not be downloaded."; return 1; }
    install_smarttube || warn "SmartTube missing — the bridge cannot forward anything yet."
    if pkg_installed com.google.android.youtube.tv; then
        if is_youtube_bridge; then
            info "Removing the old bridge build before re-installing it..."
        else
            info "Uninstalling the real YouTube TV app (it must not survive the swap)..."
        fi
        adb_t shell "pm uninstall --user 0 com.google.android.youtube.tv" >/dev/null 2>&1 || true
        if pkg_installed com.google.android.youtube.tv; then
            adb_t uninstall com.google.android.youtube.tv >/dev/null 2>&1 || true
        fi
        if pkg_installed com.google.android.youtube.tv; then
            err "com.google.android.youtube.tv is still installed — cannot place the bridge."
            warn "It is most likely a system/priv-app copy: hide it with a jio-fixes .replace, then retry."
            return 1
        fi
    fi
    info "Installing ATV_SYTV_Bridge.apk as com.google.android.youtube.tv..."
    out="$(adb_t install -r "$(native_path "$bridge")" 2>&1 | tr -d '\r')"
    printf '%s\n' "$out" | tail -n 2
    case "$out" in
        *Success*)
            ok "ATV SmartTube bridge installed — real YouTube TV is gone, voice search routes to SmartTube."
            return 0
            ;;
        *)
            err "Bridge install failed."
            warn "If it complains about signatures, a YouTube TV copy is still on the box; remove it and retry."
            return 1
            ;;
    esac
}

find_launcher() {
    local c
    for c in \
        "$TOOLS_DIR/atv_launcher_pro.apk" \
        "$REPO_ROOT/atv_launcher_pro.apk" \
        "$REPO_ROOT/../STB-Comprehensive-Guide-main/atv_launcher_pro.apk" \
        "$HOME/Downloads/atv_launcher_pro.apk"; do
        if [ -f "$c" ]; then printf '%s' "$c"; return 0; fi
    done
    return 1
}

find_lab() {
    local d
    for d in \
        "$REPO_ROOT/../captive-lab" \
        "$HOME/Downloads/captive-lab" \
        "$REPO_ROOT/../sideload-jiostb-main" \
        "$REPO_ROOT/../jiostb" \
        "$HOME/Downloads/sideload-jiostb-main" \
        "$HOME/Downloads/jiostb" \
        "$HOME/jiostb"; do
        if [ -d "$d" ]; then printf '%s' "$d"; return 0; fi
    done
    return 1
}

# STB-Comprehensive-Guide kit: TR-069 unlock tooling, curated APKs, rollback.
find_reference() {
    local d
    if [ -n "$REF_DIR" ] && [ -d "$REF_DIR" ]; then
        printf '%s' "$REF_DIR"
        return 0
    fi
    for d in \
        "$REPO_ROOT/../STB-Comprehensive-Guide-main/STB-Comprehensive-Guide-main" \
        "$REPO_ROOT/../STB-Comprehensive-Guide-main" \
        "$HOME/Downloads/STB-Comprehensive-Guide-main/STB-Comprehensive-Guide-main" \
        "$HOME/Downloads/STB-Comprehensive-Guide-main" \
        "$HOME/STB-Comprehensive-Guide-main"; do
        if [ -f "$d/deploy_stb.sh" ] || [ -f "$d/one_click_setup.bat" ]; then
            printf '%s' "$d"
            return 0
        fi
    done
    return 1
}

launch_windows() { # launch_windows <file>
    case "$(uname -s 2>/dev/null)" in
        MINGW*|MSYS*|CYGWIN*) ;;
        *) return 1 ;;
    esac
    command -v cmd >/dev/null 2>&1 || return 1
    cmd /c start "" "$(native_path "$1")" >/dev/null 2>&1
}

# =============================================================================
# STEP 1 — status / pre-flight
# =============================================================================
step_status() {
    hr "STB STATUS & SAFETY PRE-FLIGHT"
    require_device || return 1

    local p v
    for p in ro.product.model ro.build.display.id ro.build.version.security_patch \
             ro.boot.slot_suffix ro.boot.vbmeta.device_state ro.boot.verifiedbootstate; do
        v="$(dev_getprop "$p")"
        printf '  %-34s: %s\n' "$p" "${v:-<empty>}"
    done
    printf '  %-34s: %s\n' "SELinux" "$(dev_shell getenforce)"
    printf '  %-34s: %s\n' "hidden_api_blacklist_exemptions" \
        "$(adb_t shell 'settings get global hidden_api_blacklist_exemptions' 2>/dev/null | tr -d '\r\n')"
    printf '  %-34s: %s\n' "Root (su -c id)" "$(adb_t shell 'su -c id' 2>/dev/null | tr -d '\r')"
    printf '  %-34s: %s\n' "Magisk" "$(adb_t shell 'su -c magisk -v' 2>/dev/null | tr -d '\r')"

    say ""
    info "Safety pre-flight:"
    local asb asb_int hid
    asb="$(dev_getprop ro.build.version.security_patch)"
    asb_int="$(printf '%s' "$asb" | tr -cd '0-9')"
    if [ -n "$asb_int" ] && [ "$asb_int" -ge 20240601 ] 2>/dev/null; then
        warn "ASB $asb is >= 2024-06-01 — the bootloader unlock CVE will NOT work."
    else
        ok "ASB $asb is below 2024-06-01 — CVE-2024-31317 should work."
    fi
    hid="$(adb_t shell 'settings get global hidden_api_blacklist_exemptions' 2>/dev/null | tr -d '\r\n')"
    if [ "$hid" = "null" ]; then
        ok "hidden_api_blacklist_exemptions is null (safe)."
    else
        err "hidden_api_blacklist_exemptions is '$hid' — clear it before rebooting."
    fi
    if [ "$(dev_getprop ro.boot.vbmeta.device_state)" = "unlocked" ]; then
        ok "Bootloader is unlocked."
    else
        warn "Bootloader is still locked."
    fi
    return 0
}

# =============================================================================
# STEP 2 — target selection
# =============================================================================
step_choose_target() {
    hr "CONNECT / SCAN NETWORK FOR STB"
    resolve_adb || { err "adb not found."; return 1; }
    say "adb: $ADB"
    say ""
    say "Currently attached:"
    "$ADB" devices </dev/null | sed 's/^/  /'
    say ""
    say "  [1] Auto-scan local network for STB (:5555)"
    say "  [2] Enter IP or USB serial manually (current: ${TARGET:-none})"
    say "  [0] Cancel"
    local m
    m="$(ask 'Select [1]: ' '1')"
    case "$m" in
        1)
            auto_discover_and_connect && return 0
            return 1
            ;;
        2)
            local t
            t="$(ask 'Target IP or serial: ' '')"
            if [ -n "$t" ]; then
                if [[ "$t" == *:* ]] || [[ "$t" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
                    if [[ "$t" != *:* ]]; then t="${t}:5555"; fi
                fi
                TARGET="$t"
                SU_ARGS=""
                printf '%s\n' "$TARGET" >"$CONFIG_FILE" 2>/dev/null
            fi
            if wait_for_adb 5; then
                ok "Connected to $TARGET"
                return 0
            fi
            err "Could not connect to ${TARGET:-<default>}."
            auto_discover_and_connect && return 0
            return 1
            ;;
        *) return 1 ;;
    esac
}

# =============================================================================
# STEP 3 — unlock ADB on a stock box (Direct Ethernet built-in + Wi-Fi lab)
# =============================================================================
resolve_python() {
    if [ -n "$PYTHON" ] && "$PYTHON" -c 'import sys' >/dev/null 2>&1; then
        return 0
    fi
    local c
    for c in python3 python; do
        if command -v "$c" >/dev/null 2>&1 && "$c" -c 'import sys' >/dev/null 2>&1; then
            PYTHON="$(command -v "$c")"
            return 0
        fi
    done
    if command -v py >/dev/null 2>&1 && py -3 -c 'import sys' >/dev/null 2>&1; then
        PYTHON="$(py -3 -c 'import sys; print(sys.executable)' 2>/dev/null | tr -d '\r\n')"
        [ -n "$PYTHON" ] && return 0
    fi
    return 1
}

is_windows_shell() {
    case "$(uname -s 2>/dev/null)" in
        MINGW*|MSYS*|CYGWIN*) return 0 ;;
        *) return 1 ;;
    esac
}

eth_restore_windows() {
    local ps_script="$REPO_ROOT/scripts/eth_net.ps1"
    [ -f "$ps_script" ] || { err "Missing $ps_script"; return 1; }
    info "Restoring PC Ethernet to DHCP and turning Windows Firewall back on..."
    powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass \
        -File "$(native_path "$ps_script")" -Action restore \
        -StateFile "$(native_path "$ETH_STATE_FILE")"
}

eth_unlock_run() {
    hr "DIRECT ETHERNET ADB UNLOCK (built-in)"
    resolve_adb || { err "adb not found."; return 1; }
    resolve_python || { err "Python 3 not found. Install Python 3 and retry."; return 1; }
    command -v docker >/dev/null 2>&1 || {
        err "Docker not found. Install Docker Desktop (Windows) or Docker Engine."
        return 1
    }

    local tls_dir="$HK_DIR/tls"
    local stage1="$HK_DIR/stage1.sh"
    local dhcp_dns_py="$REPO_ROOT/scripts/eth_dhcp_dns.py"
    local ps_script="$REPO_ROOT/scripts/eth_net.ps1"

    [ -f "$tls_dir/docker-compose.yml" ] || { err "Missing $tls_dir/docker-compose.yml"; return 1; }
    [ -f "$tls_dir/pass_front.py" ]      || { err "Missing $tls_dir/pass_front.py"; return 1; }
    [ -f "$stage1" ]                     || { err "Missing $stage1"; return 1; }
    [ -f "$dhcp_dns_py" ]                || { err "Missing $dhcp_dns_py"; return 1; }

    if ! docker info >/dev/null 2>&1; then
        warn "Docker daemon is not running. Start Docker Desktop, then press Enter."
        read -r -p "Press Enter once Docker is ready (or Ctrl+C to cancel)... " _ || return 1
        docker info >/dev/null 2>&1 || { err "Docker is still not running."; return 1; }
    fi

    if ! "$PYTHON" -c "from Crypto.Cipher import AES" >/dev/null 2>&1; then
        warn "Python package 'pycryptodome' is required for pass_front.py."
        case "$(ask 'Install pycryptodome now via pip? [Y/n]: ' 'Y')" in
            y|Y|yes|YES)
                "$PYTHON" -m pip install pycryptodome || { err "pip install pycryptodome failed."; return 1; }
                ;;
            *)
                err "Cannot continue without pycryptodome."
                return 1
                ;;
        esac
    fi

    cat <<EOF
Direct Ethernet setup (no router or external kit needed):
  1. Unplug any router/internet cable from the Jio STB and turn off STB Wi-Fi
     (or unplug its router) so the STB has NO internet access.
  2. Connect an Ethernet cable directly between this PC's LAN port and the STB.
  3. This tool will temporarily set your PC Ethernet port to $ETH_HOST_IP/24,
     run a local DHCP + DNS server (acs.oss.jio.com -> $ETH_HOST_IP), start
     GenieACS + pass_front.py, and lease $ETH_STB_IP to the STB.
EOF

    if is_windows_shell; then
        [ -f "$ps_script" ] || { err "Missing $ps_script"; return 1; }
        local raw_list
        raw_list="$(powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "$(native_path "$ps_script")" -Action list 2>/dev/null | tr -d '\r')"
        if [ -z "$raw_list" ]; then
            err "No Ethernet adapter detected. Plug in a USB/PCIe Ethernet adapter and retry."
            return 1
        fi

        local -a adapters=()
        local line idx=1
        say ""
        say "Detected Ethernet adapters:"
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            local name status speed desc
            IFS='|' read -r name status speed desc <<<"$line"
            adapters+=("$name")
            printf '  [%d] %-20s %-14s %-10s %s\n' "$idx" "$name" "($status)" "$speed" "$desc"
            idx=$((idx + 1))
        done <<<"$raw_list"

        local chosen_adapter="${adapters[0]}"
        if [ "${#adapters[@]}" -gt 1 ]; then
            local pick
            pick="$(ask "Select Ethernet adapter [1-${#adapters[@]}, default 1]: " "1")"
            if [[ "$pick" =~ ^[0-9]+$ ]] && [ "$pick" -ge 1 ] && [ "$pick" -le "${#adapters[@]}" ]; then
                chosen_adapter="${adapters[$((pick - 1))]}"
            fi
        else
            case "$(ask "Use Ethernet adapter '$chosen_adapter'? [Y/n]: " 'Y')" in
                y|Y|yes|YES) ;;
                *) return 1 ;;
            esac
        fi

        info "Configuring '$chosen_adapter' -> $ETH_HOST_IP/24 (UAC prompt may appear)..."
        powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass \
            -File "$(native_path "$ps_script")" -Action setup \
            -Adapter "$chosen_adapter" -Ip "$ETH_HOST_IP" \
            -StateFile "$(native_path "$ETH_STATE_FILE")" || {
            err "Failed to configure Ethernet adapter '$chosen_adapter'."
            [ -f "$LOG_DIR/eth_net.log" ] && tail -n 10 "$LOG_DIR/eth_net.log"
            return 1
        }
        ok "Ethernet adapter '$chosen_adapter' set to $ETH_HOST_IP/24."
    else
        warn "Non-Windows host detected: ensure your Ethernet interface has IP $ETH_HOST_IP/24"
        warn "and UDP ports 53, 67 + TCP ports 8443, 9443 are open."
        read -r -p "Press Enter once the interface is configured... " _ || return 1
    fi

    info "Starting GenieACS + MongoDB containers..."
    docker compose -f "$(native_path "$tls_dir/docker-compose.yml")" up -d || {
        err "docker compose up -d failed."
        return 1
    }

    info "Waiting for GenieACS NBI on 127.0.0.1:7557..."
    local i=0 ready=0
    while [ $i -lt 30 ]; do
        if "$PYTHON" -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:7557/devices', timeout=2)" >/dev/null 2>&1; then
            ready=1
            break
        fi
        sleep 1
        i=$((i + 1))
    done
    [ "$ready" -eq 1 ] || { err "GenieACS NBI did not become ready on :7557."; return 1; }
    ok "GenieACS is ready."

    mkdir -p "$LOG_DIR" 2>/dev/null || true
    local dhcp_log="$LOG_DIR/eth_dhcp_dns.log"
    : >"$dhcp_log" 2>/dev/null || true
    info "Starting built-in DHCP + DNS server (log: $dhcp_log)..."
    "$PYTHON" "$(native_path "$dhcp_dns_py")" --host-ip "$ETH_HOST_IP" --stb-ip "$ETH_STB_IP" >"$dhcp_log" 2>&1 &
    local dhcp_pid=$!
    sleep 1
    if ! kill -0 "$dhcp_pid" 2>/dev/null; then
        err "DHCP/DNS server failed to start. Log:"
        cat "$dhcp_log" 2>/dev/null || true
        return 1
    fi
    ok "DHCP + DNS server running (pid $dhcp_pid)."

    # Start pass_front.py if port 8443 is not already listening
    local pf_pid=""
    local pf_log="$tls_dir/pass_front.log"
    if "$PYTHON" -c "import socket; s=socket.socket(); s.settimeout(0.5); s.connect(('127.0.0.1',8443)); s.close()" >/dev/null 2>&1; then
        ok "pass_front.py is already listening on :8443."
    else
        info "Starting pass_front.py (TLS front-end on :8443/:9443)..."
        "$PYTHON" "$(native_path "$tls_dir/pass_front.py")" >>"$(native_path "$pf_log")" 2>&1 &
        pf_pid=$!
        sleep 1
        if ! kill -0 "$pf_pid" 2>/dev/null; then
            err "pass_front.py failed to start. Check $pf_log"
            kill "$dhcp_pid" 2>/dev/null || true
            return 1
        fi
        ok "pass_front.py running (pid $pf_pid)."
    fi

    local pf_start_bytes=0
    [ -f "$pf_log" ] && pf_start_bytes=$(wc -c <"$pf_log" 2>/dev/null | tr -d ' \r\n' || echo 0)
    local start_epoch
    start_epoch=$(date +%s 2>/dev/null || echo 0)

    # Build PATH shim so stage1.sh resolves our python3 and adb reliably on Windows
    local shim_dir="$TMPDIR_LOCAL/eth_bin"
    mkdir -p "$shim_dir"
    cat >"$shim_dir/python3" <<SHIM
#!/bin/sh
exec "$PYTHON" "\$@"
SHIM
    cat >"$shim_dir/adb" <<SHIM
#!/bin/sh
exec "$ADB" "\$@"
SHIM
    chmod +x "$shim_dir/python3" "$shim_dir/adb" 2>/dev/null || true

    say ""
    warn "NOW POWER-CYCLE / REBOOT THE JIO STB (unplug power and plug it back in)."
    info "Tracking Ethernet unlock milestones (Ctrl+C to abort):"
    say "  [ ] 1. STB leases $ETH_STB_IP via DHCP"
    say "  [ ] 2. STB resolves acs.oss.jio.com -> $ETH_HOST_IP"
    say "  [ ] 3. STB sends CWMP Inform to GenieACS"
    say ""

    local dhcp_seen=0 dns_seen=0 acs_seen=0 waited=0
    while true; do
        if [ "$dhcp_seen" -eq 0 ] && grep -q "-> ACK $ETH_STB_IP" "$dhcp_log" 2>/dev/null; then
            dhcp_seen=1
            local ack_line
            ack_line="$(grep "-> ACK $ETH_STB_IP" "$dhcp_log" | tail -n 1)"
            ok "1/3 DHCP confirmed: $ack_line"
        fi
        if [ "$dns_seen" -eq 0 ] && grep -q "A acs.oss.jio.com -> $ETH_HOST_IP" "$dhcp_log" 2>/dev/null; then
            dns_seen=1
            ok "2/3 DNS spoof confirmed: acs.oss.jio.com -> $ETH_HOST_IP"
        fi
        if [ "$acs_seen" -eq 0 ]; then
            if "$PYTHON" - "$start_epoch" <<'PY' >/dev/null 2>&1
import sys, json, urllib.request, datetime
start_ts = int(sys.argv[1]) - 5
data = json.loads(urllib.request.urlopen("http://127.0.0.1:7557/devices", timeout=2).read())
for d in data:
    li = d.get("_lastInform")
    if not li:
        continue
    dt = datetime.datetime.fromisoformat(li.replace("Z", "+00:00"))
    if dt.timestamp() >= start_ts:
        sys.exit(0)
sys.exit(1)
PY
            then
                acs_seen=1
                ok "3/3 ACS Inform confirmed: STB registered in GenieACS!"
            fi
        fi

        if [ "$dhcp_seen" -eq 1 ] && [ "$dns_seen" -eq 1 ] && [ "$acs_seen" -eq 1 ]; then
            break
        fi
        # If the STB already had its 192.168.10.100 lease cached from an earlier run,
        # DNS + ACS Inform from that IP already proves connectivity — no need to wait for renewal.
        if [ "$dhcp_seen" -eq 0 ] && [ "$dns_seen" -eq 1 ] && [ "$acs_seen" -eq 1 ]; then
            if grep -q "\] \[DNS\] $ETH_STB_IP A " "$dhcp_log" 2>/dev/null; then
                dhcp_seen=1
                ok "1/3 IP confirmed: STB already using $ETH_STB_IP (cached lease)."
                break
            fi
        fi

        sleep 1
        waited=$((waited + 1))
        if [ $((waited % 15)) -eq 0 ]; then
            info "Still waiting (${waited}s)... [DHCP=$dhcp_seen DNS=$dns_seen ACS=$acs_seen]"
        fi
        if [ "$waited" -ge 180 ]; then
            warn "Timed out after 180s [DHCP=$dhcp_seen DNS=$dns_seen ACS=$acs_seen]."
            case "$(ask 'Keep waiting another 180s? [Y/n]: ' 'Y')" in
                y|Y|yes|YES) waited=0 ;;
                *) break ;;
            esac
        fi
    done

    say ""
    if [ "$dhcp_seen" -eq 1 ] && [ "$dns_seen" -eq 1 ] && [ "$acs_seen" -eq 1 ]; then
        ok "All 3 milestones confirmed (IP=$ETH_STB_IP, DNS spoofed, ACS Inform received)."
    else
        warn "Not all milestones confirmed yet [DHCP=$dhcp_seen DNS=$dns_seen ACS=$acs_seen]."
    fi

    local go
    go="$(ask 'Proceed with TR-069 + ADB unlock? [Y/n]: ' 'Y')"
    case "$go" in
        y|Y|yes|YES) ;;
        *)
            if kill -0 "$dhcp_pid" 2>/dev/null; then
                kill "$dhcp_pid" 2>/dev/null || true
                wait "$dhcp_pid" 2>/dev/null || true
                info "Stopped built-in DHCP + DNS server."
            fi
            if [ -n "$pf_pid" ] && kill -0 "$pf_pid" 2>/dev/null; then
                kill "$pf_pid" 2>/dev/null || true
                wait "$pf_pid" 2>/dev/null || true
                info "Stopped pass_front.py."
            fi
            if is_windows_shell && [ -f "$ETH_STATE_FILE" ]; then
                case "$(ask 'Restore PC Ethernet adapter & firewall now? [Y/n]: ' 'Y')" in
                    y|Y|yes|YES) eth_restore_windows || true ;;
                esac
            fi
            return 1
            ;;
    esac

    local rc=0
    PATH="$shim_dir:$PATH" bash "$stage1" --stb-ip "$ETH_STB_IP" || rc=$?

    if kill -0 "$dhcp_pid" 2>/dev/null; then
        kill "$dhcp_pid" 2>/dev/null || true
        wait "$dhcp_pid" 2>/dev/null || true
        info "Stopped built-in DHCP + DNS server."
    fi
    if [ -n "$pf_pid" ] && kill -0 "$pf_pid" 2>/dev/null; then
        kill "$pf_pid" 2>/dev/null || true
        wait "$pf_pid" 2>/dev/null || true
        info "Stopped pass_front.py."
    fi

    if [ "$rc" -eq 0 ]; then
        local restored=0
        if is_windows_shell && [ -f "$ETH_STATE_FILE" ]; then
            info "ADB unlock finished — restoring PC Ethernet to DHCP and turning Windows Firewall back on..."
            if eth_restore_windows; then
                restored=1
                ok "PC Ethernet adapter is back on DHCP; firewall profiles are enabled again."
            else
                warn "Could not restore the PC Ethernet adapter automatically."
                warn "Use Step 1 -> [3] (Restore PC Ethernet adapter to DHCP) or restore it from Windows."
            fi
        fi

        if [ "$restored" -eq 1 ]; then
            # The direct-link address (192.168.10.100) is gone once the PC is back on DHCP.
            TARGET=""
            rm -f "$CONFIG_FILE" 2>/dev/null || true
            ok "ADB unlocked over Direct Ethernet!"
            say "If the TV shows 'Allow USB debugging?', tick 'Always allow from this computer' -> OK."
            say "Now put the STB back on your normal network (router / Wi-Fi)."
            say "Step 2+ will auto-discover it on :5555 — no static IP is needed any more."
        else
            TARGET="${ETH_STB_IP}:5555"
            printf '%s\n' "$TARGET" >"$CONFIG_FILE" 2>/dev/null || true
            ok "ADB unlocked over Direct Ethernet! Target set to $TARGET."
            say "If the TV shows 'Allow USB debugging?', tick 'Always allow from this computer' -> OK."
            say "Keep the Ethernet cable connected (and PC at $ETH_HOST_IP) while running the next menu steps,"
            say "or restore your PC Ethernet adapter to DHCP anytime from Step 1 / on exit."
        fi
        return 0
    fi

    err "Direct Ethernet unlock did not complete (exit $rc). Check $dhcp_log and $tls_dir/pass_front.log."
    if is_windows_shell && [ -f "$ETH_STATE_FILE" ]; then
        case "$(ask 'Restore PC Ethernet to DHCP and re-enable the firewall now? [Y/n]: ' 'Y')" in
            y|Y|yes|YES) eth_restore_windows || warn "Could not restore Ethernet adapter automatically." ;;
        esac
    fi
    return 1
}

step_unlock_adb_external() {
    local ref
    ref="$(find_reference || true)"

    cat <<'EOF'
External / Wi-Fi captive lab options:

  A) Reference kit (one_click_setup.bat)
  B) External captive-lab kit (UNLOCK_ADB_WIFI.bat / stage1.sh)

Both need: STB off the internet until the unlocker finishes, and
"Always allow from this computer" accepted on the TV.
EOF

    if [ -n "$ref" ]; then
        say ""
        ok "Reference kit: $ref"
        if [ -f "$ref/one_click_setup.bat" ]; then
            say "  Auto unlock: $ref/one_click_setup.bat  -> [1] FULL AUTOMATED SETUP"
            if yn 'Launch one_click_setup.bat now? [y/N]: ' 'N'; then
                launch_windows "$ref/one_click_setup.bat" || warn "Run it manually."
            fi
        fi
        if [ -f "$ref/Enable DeveloperOptions/stage1.sh" ]; then
            say "  Manual kit : $ref/Enable DeveloperOptions (stage1.sh + tls/)"
        fi
        say ""
        warn "Heads-up: one_click_setup also deploys apps and debloats, which can"
        warn "disable com.jio.sdk. The PRE-Magisk root path needs it, so if you"
        warn "plan to root, re-enable it before Step 5:"
        warn "  adb -s <device> shell pm enable com.jio.sdk   (then reboot)"
    fi

    local lab bat
    if lab="$(find_lab)"; then
        say ""
        ok "Found the captive lab at: $lab"
        for bat in "$lab/UNLOCK_ADB_WIFI.bat" "$lab/UNLOCK_ADB_ETHERNET.bat" "$lab/1CLICK_POST_ADB_SETUP.bat"; do
            [ -f "$bat" ] && say "  - $bat"
        done
        [ -f "$lab/stage1.sh" ] && say "  - $lab/stage1.sh"
        if [ -f "$lab/UNLOCK_ADB_WIFI.bat" ]; then
            if yn 'Launch UNLOCK_ADB_WIFI.bat now? [y/N]: ' 'N'; then
                launch_windows "$lab/UNLOCK_ADB_WIFI.bat" || warn "Could not launch it; run it manually."
            fi
        fi
    else
        say ""
        warn "No external captive-lab kit was found locally."
        warn "Place one in ../captive-lab, ../jiostb or ~/Downloads, or use the built-in"
        warn "Direct Ethernet unlock (Step 1 -> [1]) which needs no external kit."
    fi

    say ""
    local ip
    ip="$(ask "Box IP (default ${TARGET:-192.168.1.182:5555}): " '')"
    if [ -n "$ip" ]; then
        if [[ "$ip" != *:* ]]; then ip="${ip}:5555"; fi
        TARGET="$ip"
        printf '%s\n' "$TARGET" >"$CONFIG_FILE" 2>/dev/null
    elif [ -z "$TARGET" ]; then
        TARGET="192.168.1.182:5555"
    fi

    say ""
    info "Waiting for ADB on $TARGET ..."
    if wait_for_adb 20; then
        ok "ADB is up."
        say "If the TV asked, tick 'Always allow from this computer'."
        return 0
    fi
    err "ADB did not come up."
    warn "Checklist: lab container running, pass_front.py running, DNS redirect active,"
    warn "box rebooted, and 'Allow USB debugging' accepted on the TV."
    return 1
}

step_unlock_adb() {
    hr "STEP 1 — UNLOCK ADB (stock box)"
    resolve_adb || { err "adb not found."; return 1; }

    if is_online; then
        ok "ADB is already working on ${TARGET:-<default>}."
        if is_windows_shell && [ -f "$ETH_STATE_FILE" ]; then
            info "Restoring PC Ethernet to DHCP and turning Windows Firewall back on..."
            eth_restore_windows || warn "Could not restore the PC Ethernet adapter automatically."
        fi
        return 0
    fi

    say "Choose ADB unlock method:"
    say "  [1] Direct Ethernet (built-in, recommended — PC <-> STB LAN cable)"
    if find_lab >/dev/null 2>&1; then
        say "  [2] External / Wi-Fi captive lab (external kit or reference kit)"
    fi
    if is_windows_shell && [ -f "$ETH_STATE_FILE" ]; then
        say "  [3] Restore PC Ethernet adapter to DHCP"
    fi
    say "  [0] Cancel"
    local m
    m="$(ask 'Select [1]: ' '1')"
    case "$m" in
        1) eth_unlock_run ;;
        2) step_unlock_adb_external ;;
        3) is_windows_shell && eth_restore_windows ;;
        0) return 1 ;;
        *) warn "Invalid choice."; return 1 ;;
    esac
}

# =============================================================================
# STEP 4 — unlock bootloader
# =============================================================================
step_unlock_bootloader() {
    hr "STEP 2 — UNLOCK BOOTLOADER + FACTORY RESET"
    require_device || return 1

    err "This writes the U-Boot env: lock 10101000 -> 10100000 (unlocked)."
    warn "It requires a FACTORY RESET on the next boot (all data is wiped)."
    warn "ADB will be OFF afterwards until you re-run the ADB unlocker."
    warn "Have a USB keyboard ready to navigate recovery."
    say ""
    confirm_yes "Type YES to unlock the bootloader: " || { warn "Cancelled."; return 1; }

    invoke_bootenv "set lock 10100000 && CLASSPATH=/cache/be.jar:/vendor/framework/droidlogic.jar /system/bin/app_process / BootEnv read lock" || return 1

    say ""
    if yn 'Reboot to recovery now to factory reset? [Y/n]: ' 'Y'; then
        info "Rebooting to recovery..."
        adb_t reboot recovery >/dev/null 2>&1 || true
        say ""
        say "On the TV with the USB keyboard:"
        say "  Wipe data/factory reset  ->  Reboot system now"
        say ""
        say "Then come back and run Step 3 (re-enable ADB + freeze OTA)."
    else
        say "Not rebooting. Run: adb -s ${TARGET:-<device>} reboot recovery"
    fi
    return 0
}

# =============================================================================
# STEP 5 — re-enable ADB after reset + freeze OTA
# =============================================================================
step_post_reset() {
    hr "STEP 3 — RE-ENABLE ADB AFTER RESET + FREEZE JIO OTA"
    resolve_adb || { err "adb not found."; return 1; }

    local did_builtin=0
    if ! is_online; then
        warn "The box is factory-reset, so ADB is off again."
        say "Choose how to re-enable ADB:"
        say "  [1] Direct Ethernet (built-in, recommended)"
        if find_lab >/dev/null 2>&1; then
            say "  [2] External / Wi-Fi captive lab (external kit)"
        fi
        say "  [3] I already re-enabled ADB — just connect"
        local pm
        pm="$(ask 'Select [1]: ' '1')"
        if [ "$pm" = "1" ]; then
            eth_unlock_run || return 1
            did_builtin=1
        fi
    fi

    if [ "$did_builtin" -eq 0 ]; then
        local lab
        if lab="$(find_lab)"; then
            ok "Unlocker lab: $lab"
            if [ -f "$lab/1CLICK_POST_ADB_SETUP.bat" ]; then
                if yn 'Launch 1CLICK_POST_ADB_SETUP.bat now? [y/N]: ' 'N'; then
                    launch_windows "$lab/1CLICK_POST_ADB_SETUP.bat" || warn "Launch it manually."
                fi
            elif [ -f "$lab/post_adb_setup.py" ]; then
                say "Run: python3 \"$lab/post_adb_setup.py\""
            fi
        else
            warn "post_adb_setup / 1CLICK_POST_ADB_SETUP not found locally."
        fi
    fi

    say ""
    local ip
    ip="$(ask "Box IP (default ${TARGET:-192.168.1.182:5555}): " '')"
    if [ -n "$ip" ]; then
        if [[ "$ip" != *:* ]]; then ip="${ip}:5555"; fi
        TARGET="$ip"
        printf '%s\n' "$TARGET" >"$CONFIG_FILE" 2>/dev/null
    fi

    if wait_for_adb 20; then
        ok "ADB is back."
        say ""
        say "Freezing Jio OTA so the box can never update ADB/root away..."
        for pkg in com.jio.httpupdate com.jio.usbupdate com.rjil.jio.stb.commandreceiver; do
            adb_t shell pm disable-user --user 0 "$pkg" >/dev/null 2>&1 || true
            adb_t shell am force-stop "$pkg" >/dev/null 2>&1 || true
        done
        ok "Jio OTA updaters frozen."
        return 0
    fi
    err "ADB not reachable yet. Re-run the ADB unlocker, then try again."
    return 1
}

# =============================================================================
# STEP 6 — SELinux permissive
# =============================================================================
step_selinux() {
    hr "STEP 4 — SET SELINUX PERMISSIVE"
    require_device || return 1

    if [ "$(dev_shell getenforce)" = "Permissive" ]; then
        ok "SELinux is already Permissive."
        return 0
    fi

    warn "Run this only AFTER the factory reset (and after ADB is back)."
    confirm_yes "Type YES to set EnableSelinux=permissive: " || { warn "Cancelled."; return 1; }

    invoke_bootenv "set EnableSelinux permissive && CLASSPATH=/cache/be.jar:/vendor/framework/droidlogic.jar /system/bin/app_process / BootEnv read EnableSelinux" || return 1

    info "Rebooting so SELinux takes effect..."
    adb_t reboot >/dev/null 2>&1 || true
    wait_for_boot || return 1
    local se
    se="$(dev_shell getenforce)"
    if [ "$se" = "Permissive" ]; then
        ok "SELinux is now Permissive."
        return 0
    fi
    err "SELinux is '$se' (expected Permissive)."
    return 1
}

# =============================================================================
# STEP 7 — backup + Magisk install
# =============================================================================
step_backup_magisk() {
    hr "STEP 5 — BACKUP STOCK PARTITIONS + INSTALL MAGISK"
    require_device || return 1

    if [ "$(dev_shell getenforce)" != "Permissive" ]; then
        err "SELinux must be Permissive before pulling partitions."
        err "Run Step 4 first."
        return 1
    fi
    ensure_rootshell || return 1

    local fw slot bak
    fw="$(dev_getprop ro.build.display.id | sed 's/[^A-Za-z0-9._-]/_/g')"
    slot="$(dev_getprop ro.boot.slot_suffix)"
    [ -z "$slot" ] && slot="_a"
    bak="$REPO_ROOT/backups/backup_${fw}_$(date +%Y%m%d_%H%M%S)"
    mkdir -p "$bak"
    info "Active slot: $slot"
    info "Backup folder: $bak"

    cat >"$TMPDIR_LOCAL/jio_backup.sh" <<'EOS'
#!/system/bin/sh
set -e
for p in boot_a boot_b vbmeta_a vbmeta_b env; do
  dd if=/dev/block/by-name/$p of=/data/local/tmp/bak_$p.img bs=4096 2>/dev/null
done
chmod 644 /data/local/tmp/bak_*.img
sha256sum /data/local/tmp/bak_*.img > /data/local/tmp/bak_hashes.txt
cat /data/local/tmp/bak_hashes.txt
EOS
    adb_t push "$(native_path "$TMPDIR_LOCAL/jio_backup.sh")" /data/local/tmp/jio_backup.sh >/dev/null 2>&1 || {
        err "Failed to push backup script."
        return 1
    }
    adb_t shell "chmod 755 /data/local/tmp/jio_backup.sh" >/dev/null 2>&1

    info "Dumping boot_a, boot_b, vbmeta_a, vbmeta_b, env as root..."
    local remote_hashes
    remote_hashes="$(rootshell 'sh /data/local/tmp/jio_backup.sh')"
    if ! printf '%s' "$remote_hashes" | grep -q 'bak_boot_a'; then
        err "Backup script did not produce hashes:"
        printf '%s\n' "$remote_hashes"
        return 1
    fi

    local part lh rh localf
    for part in boot_a boot_b vbmeta_a vbmeta_b env; do
        localf="$bak/$part.img"
        if ! adb_t pull "/data/local/tmp/bak_${part}.img" "$(native_path "$localf")" >/dev/null 2>&1; then
            err "Failed to pull $part"
            continue
        fi
        lh="$(local_sha256 "$localf")"
        rh="$(printf '%s\n' "$remote_hashes" | awk -v f="bak_${part}.img" '$2 ~ f {print $1; exit}')"
        if [ -n "$rh" ] && [ "$lh" = "$rh" ]; then
            ok "$part  $(wc -c <"$localf" | tr -d ' ') bytes  sha256 OK"
        else
            err "$part SHA-256 mismatch (local=${lh:-?} remote=${rh:-?})"
        fi
    done
    adb_t shell "rm -f /data/local/tmp/bak_*.img /data/local/tmp/bak_hashes.txt /data/local/tmp/jio_backup.sh" >/dev/null 2>&1

    local boot_img="$bak/boot${slot}.img"
    if [ -f "$boot_img" ]; then
        local sz
        sz="$(wc -c <"$boot_img" | tr -d ' ')"
        if [ "$sz" = "67108864" ]; then
            ok "Active-slot boot image is 67108864 bytes (expected)."
        else
            warn "boot${slot}.img is $sz bytes (expected 67108864). Do not patch it blindly."
        fi
        adb_t shell "mkdir -p /sdcard/Download" >/dev/null 2>&1
        push_file "$boot_img" /sdcard/Download/boot_stock.img || return 1
        ok "Pushed to /sdcard/Download/boot_stock.img"
    else
        err "boot${slot}.img missing from the backup — stopping."
        return 1
    fi

    install_apk_if_needed "com.topjohnwu.magisk" "Magisk-v31.1.apk" "Magisk" || true
    if install_apk_if_needed "me.zhanghai.android.files" "MaterialFiles-v1.7.5.apk" "Material Files"; then
        adb_t shell "pm grant me.zhanghai.android.files android.permission.READ_EXTERNAL_STORAGE" >/dev/null 2>&1
        adb_t shell "pm grant me.zhanghai.android.files android.permission.WRITE_EXTERNAL_STORAGE" >/dev/null 2>&1
        adb_t shell "appops set me.zhanghai.android.files MANAGE_EXTERNAL_STORAGE allow" >/dev/null 2>&1
    fi

    adb_t shell "pm grant com.topjohnwu.magisk android.permission.READ_EXTERNAL_STORAGE" >/dev/null 2>&1
    adb_t shell "appops set com.topjohnwu.magisk MANAGE_EXTERNAL_STORAGE allow" >/dev/null 2>&1
    adb_t shell "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Download/boot_stock.img" >/dev/null 2>&1
    adb_t shell "monkey -p com.topjohnwu.magisk -c android.intent.category.LAUNCHER 1" >/dev/null 2>&1

    say ""
    ok "Backups verified in $bak"
    say "Next, on the TV:"
    say "  Magisk -> Install -> Select and Patch a File -> Download/boot_stock.img"
    say "Then run Step 6 to flash the patched image to boot${slot}."
    return 0
}

# =============================================================================
# STEP 8 — flash patched boot
# =============================================================================
step_flash_boot() {
    hr "STEP 6 — VERIFY & FLASH MAGISK-PATCHED BOOT"
    require_device || return 1
    ensure_rootshell || return 1

    local slot
    slot="$(dev_getprop ro.boot.slot_suffix)"
    [ -z "$slot" ] && slot="_a"

    local patched count
    patched="$(adb_t shell "ls -1 /sdcard/Download/magisk_patched-*.img 2>/dev/null" 2>/dev/null | tr -d '\r' | sed '/^$/d')"
    count="$(printf '%s\n' "$patched" | sed '/^$/d' | wc -l | tr -d ' ')"
    if [ "$count" -eq 0 ]; then
        err "No /sdcard/Download/magisk_patched-*.img found."
        say "Patch it first: Magisk -> Install -> Select and Patch a File."
        return 1
    fi
    if [ "$count" -gt 1 ]; then
        warn "Multiple patched images found:"
        local i=0 line
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            i=$((i + 1))
            printf '  %d) %s\n' "$i" "$line"
        done <<EOF
$patched
EOF
        local pick
        pick="$(ask "Pick one [1-$count]: " '1')"
        patched="$(printf '%s\n' "$patched" | sed -n "${pick}p")"
        [ -n "$patched" ] || { err "Invalid choice."; return 1; }
    fi

    local size
    size="$(adb_t shell "stat -c %s '$patched'" 2>/dev/null | tr -d '\r\n')"
    if [ "$size" != "67108864" ]; then
        err "Patched image is ${size:-unknown} bytes, expected 67108864."
        err "Refusing to flash. Re-patch boot_stock.img in Magisk."
        return 1
    fi

    local src_hash
    src_hash="$(adb_t shell "sha256sum '$patched'" 2>/dev/null | awk '{print $1}')"
    say ""
    say "  image : $patched"
    say "  size  : $size bytes"
    say "  sha256: ${src_hash:-?}"
    say "  target: /dev/block/by-name/boot${slot}  (ACTIVE slot only)"
    say ""
    confirm_yes "Type YES to write boot${slot}: " || { warn "Cancelled."; return 1; }

    info "Flashing..."
    rootshell "dd if=$patched of=/dev/block/by-name/boot${slot} bs=4096 && sync" | tail -n 3

    info "Verifying written partition..."
    local dst_hash
    dst_hash="$(rootshell "sha256sum /dev/block/by-name/boot${slot}" | awk '{print $1}')"
    if [ -n "$src_hash" ] && [ "$src_hash" = "$dst_hash" ]; then
        ok "Partition SHA-256 matches the patched image."
    else
        err "Read-back hash differs (image=${src_hash:-?} partition=${dst_hash:-?})."
        warn "Do NOT reboot repeatedly. Restore boot${slot} from backups/backup_*/ and retry."
        return 1
    fi

    info "Rebooting..."
    adb_t reboot >/dev/null 2>&1 || true
    wait_for_boot || return 1

    adb_t shell "monkey -p com.topjohnwu.magisk -c android.intent.category.LAUNCHER 1" >/dev/null 2>&1
    say ""
    warn "On the TV: Magisk -> Superuser -> enable 'Show system apps' and turn Shell ON."
    case "$(ask 'Once Shell is ON, verify root (su -c id) now? [Y/n]: ' 'Y')" in
        y|Y|yes|YES)
            SU_ARGS=""
            require_root || warn "You can retry root check in Step 7."
            ;;
    esac
    return 0
}

# =============================================================================
# STEP 8b — bake the reset-survival payload into the active boot slot
# =============================================================================
# A factory reset formats /data and /cache only. The bootloader unlock and the
# SELinux permissive flag live in the `env` partition and the Magisk ramdisk
# lives in boot_<slot>, so all three survive a wipe untouched. Everything else
# does not: the Magisk app, magisk.db (root grants), every module, adb_keys and
# all settings are in /data, and ADB comes back OFF - so the box needs the Step 1
# captive-portal dance again just to get a shell.
#
# This bakes a payload into the active slot's Magisk ramdisk (overlay.d, the
# documented mechanism: magiskinit concatenates overlay.d/*.rc after init.rc and
# copies overlay.d/sbin/* into its tmpfs). On the first boot after a wipe it
# re-establishes adb_enabled + :5555, this PC's adb key, permanent root for the
# adb shell uid, the provisioning flags, and reinstalls jio-fixes + the Magisk
# app once. Every step is idempotent, so it is harmless on a healthy box.
#
# The work itself is scripts/bake_adb_boot.ps1: it dumps the slot, injects,
# repacks, round-trip verifies, pulls a signed-off backup, and only then writes.
step_bake_boot() {
    hr "STEP 8b — BAKE THE RESET-SURVIVAL PAYLOAD INTO boot_<slot>"
    require_device || return 1

    local slot
    slot="$(dev_getprop ro.boot.slot_suffix)"
    [ -z "$slot" ] && slot="_a"

    say "What a factory reset destroys, and what survives:"
    say "  survives : bootloader unlock (env), SELinux permissive (env),"
    say "             Magisk in boot${slot}"
    say "  destroyed: Magisk app, root grants, all modules, adb_keys, all settings,"
    say "             and ADB comes back OFF"
    say ""
    say "Baking the payload makes the first boot after a wipe:"
    say "  * turn ADB back on at :5555            (no Step 1 captive portal)"
    say "  * pre-authorise this PC's adb key      (no on-screen prompt)"
    say "  * grant the adb shell permanent root   (no Magisk app, no tap)"
    say "  * skip the setup/provisioning gate"
    say "  * reinstall jio-fixes and the Magisk app once"
    say ""
    say "  target : /dev/block/by-name/boot${slot}  (ACTIVE slot only)"
    say "  backup : backups/bake_adb_boot/ is written before anything is flashed"
    say ""
    warn "Security: this PC then gets promptless root on the box over the LAN."
    warn "Use it on a trusted network only, and undo with bake_adb_boot.ps1 -Revert."
    say ""
    warn "Not verified by a real factory reset yet: do one throwaway reset before"
    warn "relying on it."
    say ""

    local ps="$REPO_ROOT/scripts/bake_adb_boot.ps1"
    [ -f "$ps" ] || { err "Missing scripts/bake_adb_boot.ps1"; return 1; }
    if ! command -v powershell.exe >/dev/null 2>&1; then
        err "This step drives Windows PowerShell (it repacks the boot image on the PC)."
        err "Run it by hand: powershell -ExecutionPolicy Bypass -File scripts\\bake_adb_boot.ps1"
        return 1
    fi

    require_root || return 1

    local -a psargs
    psargs=(-NoLogo -NoProfile -ExecutionPolicy Bypass -File "$(native_path "$ps")")
    if [ -n "${TARGET:-}" ]; then
        psargs+=(-Device "$TARGET")
    fi

    say "Preparing the patched image first; it writes nothing until you type"
    say "'flash' at the prompt below."
    say ""
    local rc
    powershell.exe "${psargs[@]}"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        err "Payload bake did not finish (exit $rc)."
        warn "If the log above does not say FLASH_DONE, boot${slot} was not modified."
        return 1
    fi

    ok "Survival payload baked into boot${slot}."
    say "It is re-asserted on every boot. Check it after a reboot with:"
    say "  adb shell cat /data/local/tmp/boot_payload.log"
    return 0
}

# =============================================================================
# STEP 9 — root post-setup
# =============================================================================
step_post_setup() {
    hr "STEP 7 — ROOT POST-SETUP (Launcher + Debloat + GApps + Fixes)"
    require_device || return 1
    require_root || return 1

    say "Choose setup mode:"
    say "  [1] Recommended (install all defaults + safe debloat)"
    say "  [2] Custom (pick what to install & debloat individually)"
    say "  [0] Cancel"
    local setup_mode
    setup_mode="$(ask 'Select [1]: ' '1')"
    case "$setup_mode" in
        0) return 0 ;;
        1|2) ;;
        *) warn "Invalid choice; using Recommended."; setup_mode="1" ;;
    esac

    local do_launcher=1 do_mgm=1 do_jiofixes=1 do_keylayout=1 do_katniss=1 do_gboard=1
    local do_youtube=1
    local debloat_mode="all"
    if [ "$setup_mode" = "2" ]; then
        say ""
        info "Custom Install Selection:"
        case "$(ask '  Install & configure Launcher (ATV Launcher Pro)? [Y/n]: ' 'Y')" in n|N|no|NO) do_launcher=0 ;; esac
        case "$(ask '  Install Magisk module MGM (MindTheGapps)? [Y/n]: ' 'Y')" in n|N|no|NO) do_mgm=0 ;; esac
        case "$(ask '  Install Magisk module jio-fixes? [Y/n]: ' 'Y')" in n|N|no|NO) do_jiofixes=0 ;; esac
        case "$(ask '  Map remote voice key (217/582) -> Google Assistant? [Y/n]: ' 'Y')" in n|N|no|NO) do_keylayout=0 ;; esac
        case "$(ask '  Install & configure Google App for TV (Katniss)? [Y/n]: ' 'Y')" in n|N|no|NO) do_katniss=0 ;; esac
        case "$(ask '  Install & set Gboard as default keyboard? [Y/n]: ' 'Y')" in n|N|no|NO) do_gboard=0 ;; esac
        case "$(ask '  Replace real YouTube TV with the ATV SmartTube bridge? [Y/n]: ' 'Y')" in n|N|no|NO) do_youtube=0 ;; esac
        say ""
        info "Custom Debloat Selection:"
        say "  [1] Debloat all recommended Jio bloatware (safe list)"
        say "  [2] Choose each package individually"
        say "  [3] Skip debloat"
        case "$(ask 'Select [1]: ' '1')" in
            2) debloat_mode="pick" ;;
            3) debloat_mode="skip" ;;
            *) debloat_mode="all" ;;
        esac
    fi

    # 1. Install ATV Launcher Pro (or another launcher) & set as Home immediately
    if [ "$do_launcher" -eq 1 ]; then
    anim_screwdriver "Checking Home launcher..."
    local launcher
    launcher="$(find_launcher || true)"
    if [ -z "$launcher" ] && ! pkg_installed ca.dstudio.atvlauncher.pro; then
        launcher="$(ensure_asset atv_launcher_pro.apk || true)"
    fi
    if pkg_installed ca.dstudio.atvlauncher.pro; then
        ok "ATV Launcher Pro is already installed on the box."
        if [ -n "$launcher" ]; then
            if yn 'Re-install ATV Launcher Pro APK? [y/N]: ' 'N'; then
                info "Installing $(basename "$launcher")..."
                local lr_out
                lr_out="$(adb_t install -r "$(native_path "$launcher")" 2>&1 | tr -d '\r')"
                printf '%s\n' "$lr_out" | tail -n 2
                case "$lr_out" in
                    *Success*) ok "ATV Launcher Pro re-installed." ;;
                    *) warn "Re-install failed; keeping the copy already on the box." ;;
                esac
            else
                info "Keeping the installed APK — nothing was re-installed."
            fi
        fi
    elif [ -n "$launcher" ]; then
        info "Installing launcher $(basename "$launcher")..."
        local l_out
        l_out="$(adb_t install -r "$(native_path "$launcher")" 2>&1 | tr -d '\r')"
        printf '%s\n' "$l_out" | tail -n 2
        case "$l_out" in
            *Success*) ok "ATV Launcher Pro installed." ;;
            *) warn "Launcher install failed — pick one of the options below." ;;
        esac
    elif pkg_installed ca.dstudio.atvlauncher.free; then
        ok "ATV Launcher Free is already installed on the box."
    elif pkg_installed com.spocky.projengmenu; then
        ok "Projectivy Launcher is already installed on the box."
    else
        warn "atv_launcher_pro.apk not found in tools/ (and no 3rd-party launcher is installed)."
        warn "jio-fixes HIDES the Jio launcher — without another launcher you get no Home."
        while true; do
            say ""
            say "Install a launcher now:"
            say "  [1] Enter / drag-and-drop path to a launcher .apk on this PC"
            say "  [2] Open Play Store on TV to install ATV Launcher Free"
            say "  [3] Continue without installing a launcher"
            say "  [0] Cancel Step 7"
            local lm
            lm="$(ask 'Select [1]: ' '1')"
            case "$lm" in
                1)
                    local apk_path
                    apk_path="$(ask 'Path to launcher .apk: ' '')"
                    apk_path="${apk_path%\"}"
                    apk_path="${apk_path#\"}"
                    if [ -n "$apk_path" ] && [ -f "$apk_path" ]; then
                        info "Installing $(basename "$apk_path")..."
                        if adb_t install -r "$(native_path "$apk_path")" 2>&1 | tr -d '\r' | tee_log | grep -q "Success"; then
                            ok "Launcher APK installed."
                            break
                        else
                            err "APK install failed."
                        fi
                    else
                        err "File not found: ${apk_path:-<empty>}"
                    fi
                    ;;
                2)
                    info "Opening ATV Launcher Free in Play Store on the TV..."
                    adb_t shell "am start -a android.intent.action.VIEW -d 'market://details?id=ca.dstudio.atvlauncher.free'" >/dev/null 2>&1 || true
                    read -r -p "Install it on the TV, then press Enter to continue... " _ || true
                    if pkg_installed ca.dstudio.atvlauncher.free || pkg_installed ca.dstudio.atvlauncher.pro; then
                        ok "Launcher detected on the box."
                        break
                    else
                        warn "Launcher not detected yet."
                    fi
                    ;;
                3)
                    warn "Continuing without installing a launcher."
                    break
                    ;;
                0)
                    return 1
                    ;;
                *)
                    warn "Invalid choice."
                    ;;
            esac
        done
    fi

    # Make the installed launcher the default Home. Only print "set as Home"
    # when it actually had to change; an operator answering "no" to the
    # re-install prompt above must not see a bogus "set" message.
    local cur_home
    cur_home="$(adb_t shell "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME" 2>/dev/null | tr -d '\r' | tail -n 1)"
    if pkg_installed ca.dstudio.atvlauncher.pro; then
        adb_t shell "pm grant ca.dstudio.atvlauncher.pro android.permission.READ_EXTERNAL_STORAGE" >/dev/null 2>&1
        adb_t shell "pm grant ca.dstudio.atvlauncher.pro android.permission.WRITE_EXTERNAL_STORAGE" >/dev/null 2>&1
        adb_t shell "appops set ca.dstudio.atvlauncher.pro MANAGE_EXTERNAL_STORAGE allow" >/dev/null 2>&1
        adb_t shell "cmd notification allow_listener ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.notifications.LauncherNotificationListenerService" >/dev/null 2>&1
        case "$cur_home" in
            *ca.dstudio.atvlauncher.pro*)
                ok "ATV Launcher Pro is already the default Home (permissions refreshed)."
                ;;
            *)
                info "Setting ATV Launcher Pro as Home..."
                adb_t shell "cmd package set-home-activity ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.screens.launcher.LauncherActivity" >/dev/null 2>&1
                ok "ATV Launcher Pro set as the default Home."
                ;;
        esac
    elif pkg_installed ca.dstudio.atvlauncher.free; then
        adb_t shell "pm grant ca.dstudio.atvlauncher.free android.permission.READ_EXTERNAL_STORAGE" >/dev/null 2>&1
        adb_t shell "pm grant ca.dstudio.atvlauncher.free android.permission.WRITE_EXTERNAL_STORAGE" >/dev/null 2>&1
        case "$cur_home" in
            *ca.dstudio.atvlauncher.free*)
                ok "ATV Launcher Free is already the default Home."
                ;;
            *)
                info "Setting ATV Launcher Free as Home..."
                adb_t shell "cmd package set-home-activity ca.dstudio.atvlauncher.free/ca.dstudio.atvlauncher.screens.launcher.LauncherActivity" >/dev/null 2>&1
                ok "ATV Launcher Free set as the default Home."
                ;;
        esac
    elif pkg_installed com.spocky.projengmenu; then
        case "$cur_home" in
            *projengmenu*)
                ok "Projectivy Launcher is already the default Home."
                ;;
            *)
                info "Setting Projectivy Launcher as Home..."
                adb_t shell "cmd package set-home-activity com.spocky.projengmenu/.ui.home.HomeActivity" >/dev/null 2>&1
                ok "Projectivy Launcher set as the default Home."
                ;;
        esac
    fi
    else
        info "Skipping launcher setup."
    fi

    # 2. Debloat Jio Launcher + Jio bloatware right away (with progress bar)
    local p
    # Never strip the only Home or the only keyboard: a box with no launcher
    # boots to a black screen and a box with no IME cannot be typed into.
    # Resolve both live and refuse to disable whatever currently provides them.
    local home_pkg ime_pkg ime_list ime_n
    home_pkg="$(adb_t shell "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME" 2>/dev/null | tr -d '\r' | tail -n 1 | cut -d/ -f1)"
    ime_pkg="$(adb_t shell "settings get secure default_input_method" 2>/dev/null | tr -d '\r' | cut -d/ -f1)"
    ime_list="$(adb_t shell "ime list -s" 2>/dev/null | tr -d '\r' | cut -d/ -f1 | sort -u | tr '\n' ' ')"
    ime_n="$(printf '%s\n' "$ime_list" | tr ' ' '\n' | grep -c .)"
    keep_home_ime() {
        local kp="$1"
        [ -n "$home_pkg" ] && [ "$kp" = "$home_pkg" ] && return 0
        case " $ime_list " in
            *" $kp "*) ;;
            *) return 1 ;;
        esac
        [ "$kp" = "$ime_pkg" ] && return 0
        [ "$ime_n" -le 1 ] && return 0
        return 1
    }
    if [ "$debloat_mode" = "skip" ]; then
        info "Skipping debloat."
    elif [ "$debloat_mode" = "pick" ]; then
        local -a debloat_list=("${DISABLE_PKGS[@]}" com.jio.stb.launcher com.jio.launcher)
        local disabled_count=0
        info "Select packages to disable (safe disabled-user mode):"
        for p in "${debloat_list[@]}"; do
            case "$(ask "  Disable $p? [y/N]: " 'N')" in
                y|Y|yes|YES)
                    if keep_home_ime "$p"; then
                        warn "$p is the current Home/keyboard - keeping it."
                        continue
                    fi
                    adb_t shell "su $SU_ARGS 'pm disable-user --user 0 $p >/dev/null 2>&1 || true'" >/dev/null 2>&1
                    if pkg_disabled "$p"; then
                        disabled_count=$((disabled_count + 1))
                        ok "Disabled $p"
                    else
                        warn "$p was not disabled (not installed, or protected)."
                    fi
                    ;;
            esac
        done
        for p in com.jio.media.livetv com.jio.media.jiotvplus; do
            if pkg_installed "$p"; then
                case "$(ask "  Uninstall $p? [y/N]: " 'N')" in
                    y|Y|yes|YES)
                        adb_t shell "pm uninstall --user 0 $p >/dev/null 2>&1 || pm uninstall $p >/dev/null 2>&1 || true" >/dev/null 2>&1
                        if pkg_installed "$p"; then
                            warn "$p could not be uninstalled (system app?)."
                        else
                            disabled_count=$((disabled_count + 1))
                            ok "Uninstalled $p"
                        fi
                        ;;
                esac
            fi
        done
        [ "$disabled_count" -gt 0 ] && anim_explosion "Selected bloatware vaporized!"
        ok "Custom debloat complete ($disabled_count package(s) processed)."
    else
        local -a debloat_list=("${DISABLE_PKGS[@]}" com.jio.stb.launcher com.jio.launcher)
        local total_d=${#debloat_list[@]} idx_d=0 disabled_ok=0 absent_d=0 failed_d=""
        local installed_all
        installed_all="$(adb_t shell "pm list packages" 2>/dev/null | tr -d '\r')"
        info "Debloating Jio Launcher & $total_d Jio packages (safe disabled-user mode)..."
        for p in "${debloat_list[@]}"; do
            idx_d=$((idx_d + 1))
            # Don't count (or waste an adb round-trip on) packages this firmware
            # doesn't ship at all.
            if ! printf '%s\n' "$installed_all" | grep -qxF "package:$p"; then
                absent_d=$((absent_d + 1))
                progress_bar "$idx_d" "$total_d" "$p (not installed)"
                continue
            fi
            if keep_home_ime "$p"; then
                progress_bar "$idx_d" "$total_d" "$p (Home/keyboard in use)"
                continue
            fi
            adb_t shell "su $SU_ARGS 'pm disable-user --user 0 $p >/dev/null 2>&1 || true'" >/dev/null 2>&1
            if pkg_disabled "$p"; then
                disabled_ok=$((disabled_ok + 1))
            else
                failed_d="$failed_d $p"
            fi
            progress_bar "$idx_d" "$total_d" "$p"
        done
        for p in com.jio.media.livetv com.jio.media.jiotvplus; do
            if pkg_installed "$p"; then
                adb_t shell "pm uninstall --user 0 $p >/dev/null 2>&1 || pm uninstall $p >/dev/null 2>&1 || true" >/dev/null 2>&1
                pkg_installed "$p" && warn "$p could not be uninstalled (system app?)."
            fi
        done
        anim_explosion "Jio bloatware vaporized!"
        ok "Jio Launcher & bloatware debloated ($disabled_ok disabled, $absent_d not installed)."
        [ -n "$failed_d" ] && warn "Could not disable:$failed_d"
    fi

    # 2b. YouTube -> ATV SmartTube bridge (independent of the debloat choice).
    # The real YouTube TV app is uninstalled and replaced, in place, by
    # tools/ATV_SYTV_Bridge.apk under the same package name, so katniss voice
    # results open SmartTube. End state: no real YouTube, bridge present.
    if [ "$do_youtube" -eq 1 ]; then
        anim_screwdriver "Swapping YouTube for the SmartTube bridge..."
        if is_youtube_bridge; then
            ok "com.google.android.youtube.tv is already the ATV SmartTube bridge — nothing to swap."
            install_smarttube || warn "SmartTube is missing, so the bridge has nowhere to forward yet."
        elif pkg_installed com.google.android.youtube.tv; then
            if [ "$debloat_mode" = "pick" ] && ! yn '  Replace the real YouTube TV app with the bridge? [Y/n]: ' 'Y'; then
                warn "Kept the real YouTube TV app — the phone-style voice bridge will NOT work."
            else
                ensure_youtube_bridge || warn "YouTube -> bridge swap failed; see the messages above."
            fi
        else
            if yn '  Real YouTube is absent — install the ATV SmartTube bridge anyway? [Y/n]: ' 'Y'; then
                ensure_youtube_bridge || warn "Bridge install failed; see the messages above."
            fi
        fi
    else
        info "Skipping the YouTube -> SmartTube bridge swap."
    fi

    local mgm jio need_mgm=0 need_jio=0 modules_changed=0
    mgm="$(find_tool 'MGM*.zip')"
    jio="$JIO_FIXES_ZIP"

    if [ "$do_mgm" -eq 0 ]; then
        info "Skipping MGM (MindTheGapps)."
    elif adb_t shell "su $SU_ARGS '[ -f /data/adb/modules/MGM/module.prop ] || [ -f /data/adb/modules_update/MGM/module.prop ]'" >/dev/null 2>&1; then
        ok "Magisk module MGM is already installed."
        case "$(ask 'Re-flash MGM.zip (~157 MB)? [y/N]: ' 'N')" in
            y|Y|yes|YES) need_mgm=1 ;;
        esac
    else
        need_mgm=1
    fi

    if [ "$need_mgm" -eq 1 ] && [ -z "$mgm" ]; then
        mgm="$(ensure_asset MGM-MindTheGapps-11.0.0-arm-ATV.zip)" || {
            warn "MGM (MindTheGapps) could not be downloaded — skipping GApps."
            need_mgm=0
        }
    fi

    if [ "$do_jiofixes" -eq 0 ]; then
        info "Skipping jio-fixes module."
    elif ! jio="$(ensure_jio_fixes_zip)"; then
        err "jio-fixes.zip could not be built — skipping the module."
        return 1
    elif adb_t shell "su $SU_ARGS '[ -f /data/adb/modules/jio-fixes/module.prop ] || [ -f /data/adb/modules_update/jio-fixes/module.prop ]'" >/dev/null 2>&1; then
        ok "Magisk module jio-fixes is already installed."
        case "$(ask 'Re-flash jio-fixes.zip? [y/N]: ' 'N')" in
            y|Y|yes|YES) need_jio=1 ;;
        esac
    else
        need_jio=1
    fi

    if [ "$need_mgm" -eq 1 ] || [ "$need_jio" -eq 1 ]; then
        if [ "$need_mgm" -eq 1 ]; then
            warn "MGM is ~157 MB; pushing to /sdcard/MGM.zip..."
            push_file "$mgm" /sdcard/MGM.zip || return 1
        fi
        if [ "$need_jio" -eq 1 ]; then
            push_file "$jio" /sdcard/jio-fixes.zip || return 1
        fi

        # Only the modules that were actually requested are flashed: a leftover
        # /sdcard/MGM.zip from an earlier run must not sneak back in.
        local mods_to_install=""
        [ "$need_mgm" -eq 1 ] && mods_to_install="$mods_to_install /sdcard/MGM.zip"
        [ "$need_jio" -eq 1 ] && mods_to_install="$mods_to_install /sdcard/jio-fixes.zip"
        cat >"$TMPDIR_LOCAL/install_modules.sh" <<EOS
#!/system/bin/sh
M=\$(command -v magisk || echo /data/adb/magisk/magisk)
for z in $mods_to_install; do
  echo "--- \$z ---"
  "\$M" --install-module "\$z" || echo "INSTALL-FAILED: \$z"
done
EOS
        info "Installing Magisk modules (staged, applied on reboot)..."
        local mod_out
        mod_out="$(run_root_script "$TMPDIR_LOCAL/install_modules.sh" jio_install_modules.sh 2>&1)"
        printf '%s\n' "$mod_out" | tail -n 8
        case "$mod_out" in
            *INSTALL-FAILED*)
                warn "At least one module failed to install — not rebooting automatically."
                ;;
            *)
                modules_changed=1
                ;;
        esac
    fi

    # Hide JioRcuUpdate and keep it out of the module's pm enable loop.
    cat >"$TMPDIR_LOCAL/rcu_hide.sh" <<'EOS'
#!/system/bin/sh
n=0
for base in /data/adb/modules_update/jio-fixes /data/adb/modules/jio-fixes; do
  [ -d "$base" ] || continue
  d="$base/system/priv-app/JioRcuUpdate"
  mkdir -p "$d"
  touch "$d/.replace"
  if [ -f "$base/service.sh" ]; then
    sed -i '/com\.jio\.stb\.rcuupdate/d' "$base/service.sh"
  fi
  n=$((n + 1))
done
if [ "$n" -eq 0 ]; then echo "rcu-hide-no-module"; else echo "rcu-hide-done:$n"; fi
EOS
    info "Hiding JioRcuUpdate via .replace..."
    local rcu_out
    rcu_out="$(run_root_script "$TMPDIR_LOCAL/rcu_hide.sh" jio_rcu_hide.sh 2>&1)"
    case "$rcu_out" in
        *rcu-hide-done*) ok "JioRcuUpdate hidden via .replace (module service.sh patched)." ;;
        *) warn "jio-fixes module not found on the box — JioRcuUpdate was NOT hidden." ;;
    esac

    # Apply BLE remote keylayouts (key 217/582 VOICE_ASSIST -> ASSIST) into jio-fixes module
    if [ "$do_keylayout" -eq 1 ]; then
    anim_screwdriver "Patching BLE remote voice key..."
    local kl="$TOOLS_DIR/Vendor_057a_Product_00ad.kl"
    info "Installing BLE remote keylayouts (key 217/582 -> ASSIST)..."
    if [ -f "$kl" ]; then
        push_file "$kl" /data/local/tmp/Vendor_057a_Product_00ad.kl >/dev/null || true
    fi
    cat >"$TMPDIR_LOCAL/kl_fix.sh" <<'EOS'
#!/system/bin/sh
n=0
for base in /data/adb/modules_update/jio-fixes /data/adb/modules/jio-fixes; do
  [ -d "$base" ] || continue
  d="$base/system/usr/keylayout"
  mkdir -p "$d"
  if [ -f /data/local/tmp/Vendor_057a_Product_00ad.kl ]; then
    cp /data/local/tmp/Vendor_057a_Product_00ad.kl "$d/Vendor_057a_Product_00ad.kl"
    chmod 0644 "$d/Vendor_057a_Product_00ad.kl"
    chown 0:0 "$d/Vendor_057a_Product_00ad.kl"
  fi
  for syskl in /system/usr/keylayout/Vendor_057a_Product_*.kl; do
    [ -f "$syskl" ] || continue
    name="$(basename "$syskl")"
    [ -f "$d/$name" ] || cp "$syskl" "$d/$name"
    sed -i 's/VOICE_ASSIST/ASSIST/g' "$d/$name"
    chmod 0644 "$d/$name"
    chown 0:0 "$d/$name"
  done
  n=$((n + 1))
done
rm -f /data/local/tmp/Vendor_057a_Product_00ad.kl
if [ "$n" -eq 0 ]; then echo "kl-no-module"; else echo "kl-fix-done:$n"; fi
EOS
    local kl_out
    kl_out="$(run_root_script "$TMPDIR_LOCAL/kl_fix.sh" jio_kl_fix.sh 2>&1)"
    case "$kl_out" in
        *kl-fix-done*) ok "Key mapping (VOICE_ASSIST -> ASSIST for Vendor_057a remotes) staged." ;;
        *) warn "jio-fixes module not found on the box — keylayout was NOT staged." ;;
    esac
    else
        info "Skipping BLE remote keylayout mapping."
    fi

    # Ensure Google App for Android TV (Katniss) is installed/enabled & wired for ASSIST
    if [ "$do_katniss" -eq 1 ]; then
    anim_screwdriver "Configuring Google Assistant (Katniss)..."
    local katniss_apk="" want_katniss=0
    if pkg_installed com.google.android.katniss; then
        ok "Google App for TV (Katniss) is already installed."
        if yn 'Re-install Google App for TV package? [y/N]: ' 'N'; then
            want_katniss=1
        else
            info "Keeping the installed Katniss APK — only its settings are refreshed."
        fi
    else
        want_katniss=1
    fi
    if [ "$want_katniss" -eq 1 ]; then
        katniss_apk="$(find_tool '*katniss*.apkm')"
        [ -z "$katniss_apk" ] && katniss_apk="$(find_tool '*katniss*.apk')"
        [ -z "$katniss_apk" ] && { katniss_apk="$(ensure_asset com.google.android.katniss.apkm)" || katniss_apk=""; }
    fi
    if [ "$want_katniss" -eq 1 ] && [ -n "$katniss_apk" ]; then
        info "Installing Google App for TV ($(basename "$katniss_apk"))..."
        install_pkg_bundle "$katniss_apk"
    elif [ "$want_katniss" -eq 1 ]; then
        warn "Google App for TV (com.google.android.katniss) not installed; opening Play Store on TV..."
        adb_t shell "am start -a android.intent.action.VIEW -d 'market://details?id=com.google.android.katniss'" >/dev/null 2>&1 || true
        read -r -p "Install Google App for Android TV on the TV, then press Enter to continue... " _ || true
    fi
    if pkg_installed com.google.android.katniss; then
        adb_t shell "pm enable com.google.android.katniss" >/dev/null 2>&1 || true
        adb_t shell "pm grant com.google.android.katniss android.permission.RECORD_AUDIO" >/dev/null 2>&1 || true
        adb_t shell "settings put secure voice_interaction_service com.google.android.katniss/.search.serviceapi.KatnissVoiceInteractionService" >/dev/null 2>&1
        adb_t shell "settings put secure assistant com.google.android.katniss/.search.serviceapi.KatnissVoiceInteractionService" >/dev/null 2>&1
        adb_t shell "settings put secure voice_recognition_service com.google.android.katniss/com.google.android.apps.tvsearch.voice.recognition.KatnissRecognitionService" >/dev/null 2>&1
        ok "Google App for TV (Katniss) enabled & mapped as Google Assistant."
    fi
    else
        info "Skipping Google App for TV (Katniss)."
    fi

    # Google Keyboard (Gboard)
    if [ "$do_gboard" -eq 1 ]; then
        anim_screwdriver "Setting up Gboard..."
        info "Keyboard / IME (Gboard)..."
        install_gboard || true
    else
        info "Skipping Gboard setup."
    fi

    adb_t shell "rm -f /sdcard/MGM.zip /sdcard/jio-fixes.zip /sdcard/Download/boot_stock.img" >/dev/null 2>&1

    # Single reboot prompt, at the very end (a mid-flow reboot used to cut the
    # remaining configuration in half).
    say ""
    if [ "$modules_changed" -eq 1 ]; then
        info "Magisk modules were staged — a reboot is required to activate them."
        if yn 'Reboot now? [Y/n]: ' 'Y'; then
            adb_t reboot >/dev/null 2>&1 || true
            wait_for_boot || return 1
        else
            warn "Not rebooting. The staged modules/keylayout will NOT be active until you reboot."
        fi
    elif yn 'Reboot now to apply keylayout/.replace changes? [y/N]: ' 'N'; then
        adb_t reboot >/dev/null 2>&1 || true
        wait_for_boot || return 1
    fi

    say ""
    anim_rocket "Step 7 complete!"
    ok "Post-setup done."
    return 0
}

# =============================================================================
# STEP 10 — voice search -> SmartTube bridge
# =============================================================================
step_voice_bridge() {
    hr "STEP 8 — VOICE SEARCH -> SMARTTUBE BRIDGE"
    require_device || return 1

    install_smarttube || return 1

    if is_youtube_bridge; then
        ok "ATV SmartTube Bridge is already installed."
        if yn 'Re-install ATV_SYTV_Bridge.apk? [y/N]: ' 'N'; then
            ensure_youtube_bridge force || return 1
        fi
    else
        info "Replacing the real YouTube TV app with the bridge (same package name)..."
        ensure_youtube_bridge force || return 1
    fi

    info "Testing forwarding (expect SmartTube BrowseActivity)..."
    adb_t shell "am start -a android.intent.action.VIEW -d https://www.youtube.com -p com.google.android.youtube.tv" >/dev/null 2>&1
    sleep 3
    local resumed
    resumed="$(adb_t shell "dumpsys activity activities | grep mResumedActivity" 2>/dev/null | tr -d '\r' | head -n 2)"
    printf '%s\n' "$resumed" | sed 's/^/  /'
    case "$resumed" in
        *smarttube*|*smartyoutubetv*) ok "Voice bridge forwards to SmartTube." ;;
        *) warn "Could not confirm the hand-off. Try: say 'youtube <query>' into the remote." ;;
    esac

    say ""
    say "Tip: hide the extra YouTube tile in ATV Launcher Pro -> gear -> Hidden Apps."
    say "Never disable or uninstall com.google.android.youtube.tv — that IS the bridge."
    return 0
}

# =============================================================================
# STEP 11 — snappy pack
# =============================================================================
snappy_revert_pack() { # snappy_revert_pack <module dir>
    local mod="$1"
    adb_t shell "mkdir -p /data/local/tmp/snappy_stage" >/dev/null 2>&1
    push_file "$mod/uninstall.sh" /data/local/tmp/snappy_stage/uninstall.sh >/dev/null || return 1
    cat >"$TMPDIR_LOCAL/snappy_revert.sh" <<'EOS'
#!/system/bin/sh
sh /data/local/tmp/snappy_stage/uninstall.sh
rm -rf /data/adb/modules/snappy /data/local/tmp/snappy_stage
echo "snappy-reverted"
EOS
    run_root_script "$TMPDIR_LOCAL/snappy_revert.sh" snappy_revert.sh | tail -n 3
    ok "Reverted. Reboot once to restore the freezer state."
    return 0
}

step_snappy() {
    hr "STEP 9 — SNAPPY RESPONSIVENESS PACK"
    require_device || return 1
    require_root || return 1

    local mod="$REPO_ROOT/magisk-module-snappy"
    if [ ! -d "$mod" ]; then
        err "Missing $mod"
        return 1
    fi

    say ""
    say "Current state:"
    printf '  %-14s: %s / %s / %s\n' "animations" \
        "$(dev_shell settings get global window_animation_scale)" \
        "$(dev_shell settings get global transition_animation_scale)" \
        "$(dev_shell settings get global animator_duration_scale)"
    printf '  %-14s: %s\n' "freezer" "$(dev_shell settings get global cached_apps_freezer)"

    local installed=0
    if adb_t shell "su $SU_ARGS '[ -f /data/adb/modules/snappy/module.prop ]'" >/dev/null 2>&1; then
        installed=1
    fi

    if [ "$installed" -eq 1 ]; then
        ok "The snappy module is already installed — nothing is re-applied unless you ask."
        if ! yn 'Re-apply the snappy pack anyway? [y/N]: ' 'N'; then
            if yn 'Revert the snappy pack instead? [y/N]: ' 'N'; then
                snappy_revert_pack "$mod" && return 0
                return 1
            fi
            info "Snappy left unchanged."
            return 0
        fi
    else
        info "Snappy is not installed yet — installing it now."
    fi

    local skip=0
    if yn 'Skip the one-shot AOT compile? [y/N]: ' 'N'; then
        skip=1
    fi

    adb_t shell "rm -rf /data/local/tmp/snappy_stage; mkdir -p /data/local/tmp/snappy_stage" >/dev/null 2>&1
    local f
    for f in module.prop service.sh uninstall.sh; do
        adb_t push "$(native_path "$mod/$f")" "/data/local/tmp/snappy_stage/$f" >/dev/null 2>&1 || {
            err "Failed to push $f"
            return 1
        }
    done

    if [ "$skip" = "1" ]; then
        adb_t shell "su $SU_ARGS 'touch /data/adb/snappy_aot_v1'" >/dev/null 2>&1
    fi

    cat >"$TMPDIR_LOCAL/snappy_apply.sh" <<'EOS'
#!/system/bin/sh
STAGE=/data/local/tmp/snappy_stage
MOD=/data/adb/modules/snappy
rm -rf "$MOD"
mkdir -p "$MOD"
cp "$STAGE/module.prop" "$STAGE/service.sh" "$STAGE/uninstall.sh" "$MOD/"
chown -R 0:0 "$MOD"
chmod 644 "$MOD/module.prop"
chmod 755 "$MOD/service.sh" "$MOD/uninstall.sh"
SNAPPY_NOW=1 sh "$MOD/service.sh"
echo "--- log ---"
cat /data/local/tmp/snappy.log 2>/dev/null | tail -n 15
EOS
    info "Installing module and applying it now..."
    local apply_out="$TMPDIR_LOCAL/snappy_apply.out"
    run_root_script "$TMPDIR_LOCAL/snappy_apply.sh" snappy_apply.sh >"$apply_out" 2>&1 &
    local apid=$!
    local pos=0 dir=1 width=20 start_ts
    start_ts=$(date +%s)
    while kill -0 "$apid" 2>/dev/null; do
        if [ -t 1 ]; then
            local bar="" j elapsed
            elapsed=$(( $(date +%s) - start_ts ))
            for ((j=0; j<width; j++)); do
                if [ "$j" -ge "$pos" ] && [ "$j" -lt $((pos + 4)) ]; then
                    bar="${bar}#"
                else
                    bar="${bar}-"
                fi
            done
            printf '\r\033[K  %s[%s]%s Applying snappy pack... (%ds)' "$C_CYN" "$bar" "$C_RESET" "$elapsed"
            pos=$((pos + dir))
            if [ "$pos" -ge $((width - 4)) ]; then dir=-1; elif [ "$pos" -le 0 ]; then dir=1; fi
        fi
        sleep 0.15
    done
    wait "$apid" || true
    if [ -t 1 ]; then
        printf '\r\033[K  %s[####################]%s Done (%ds)\n' "$C_GRN" "$C_RESET" "$(( $(date +%s) - start_ts ))"
    fi
    tail -n 20 "$apply_out"
    rm -f "$apply_out"

    say ""
    say "After:"
    printf '  %-14s: %s / %s / %s\n' "animations" \
        "$(dev_shell settings get global window_animation_scale)" \
        "$(dev_shell settings get global transition_animation_scale)" \
        "$(dev_shell settings get global animator_duration_scale)"
    printf '  %-14s: %s\n' "freezer" "$(dev_shell settings get global cached_apps_freezer)"
    say ""
    ok "Snappy applied. Reboot once to activate the cached-app freezer."
    return 0
}

# =============================================================================
# CURATED APPS + PRIVACY PACK (optional reference kit)
# =============================================================================
require_reference() {
    if [ -n "$REF_DIR" ] && [ -d "$REF_DIR" ]; then return 0; fi
    if REF_DIR="$(find_reference)"; then return 0; fi
    err "Optional reference kit not found."
    warn "Set REF_DIR=/path/to/kit or place the kit folder next to this repo."
    return 1
}

offer_play_store_app() { # offer_play_store_app <pkg> <label>
    local pkg="$1" name="$2"
    if pkg_installed "$pkg"; then
        ok "$name already installed"
        return 0
    fi
    if ! yn "  Open $name in the Play Store on the TV? [Y/n]: " 'Y'; then
        info "Skipped $name."
        return 0
    fi
    info "Opening $name in the Play Store..."
    adb_t shell "am start -a android.intent.action.VIEW -d 'market://details?id=$pkg'" >/dev/null 2>&1 || true
    read -r -p "Install $name on the TV, then press Enter to continue... " _ || true
    if pkg_installed "$pkg"; then
        ok "$name installed."
    else
        warn "$name is still not installed."
    fi
    return 0
}

install_curated_apps() {
    local entry pkg file name src
    say "Each missing app is offered on its own. Nothing is downloaded until you say yes."
    say "Spotify, Prime Video, Netflix and Aerial Views open in the Play Store on the TV."
    for entry in "${CURATED_APPS[@]}"; do
        IFS='|' read -r pkg file name <<<"$entry"
        if [ "$file" = "playstore" ]; then
            offer_play_store_app "$pkg" "$name"
            continue
        fi
        if pkg_installed "$pkg"; then
            ok "$name already installed"
            continue
        fi
        src=""
        if [ -f "$TOOLS_DIR/$file" ]; then
            src="$TOOLS_DIR/$file"
        elif [ -n "$REF_DIR" ] && [ -f "$REF_DIR/$file" ]; then
            src="$REF_DIR/$file"
        elif is_release_asset "$file"; then
            if yn "  Download and install $name? [Y/n]: " 'Y'; then
                src="$(ensure_asset "$file" || true)"
            else
                info "Skipped $name."
                continue
            fi
        else
            warn "$name is not on the release page — put $file in tools/ to install it."
            continue
        fi
        if [ -z "$src" ]; then
            warn "$file could not be downloaded — skipping $name"
            continue
        fi
        info "Installing $name..."
        install_pkg_bundle "$src"
    done
    return 0
}

grant_curated_perms() {
    info "Granting launcher / Aurora permissions..."
    adb_t shell "pm grant ca.dstudio.atvlauncher.pro android.permission.WRITE_SECURE_SETTINGS" >/dev/null 2>&1
    adb_t shell "pm grant ca.dstudio.atvlauncher.pro android.permission.ACCESS_FINE_LOCATION" >/dev/null 2>&1
    adb_t shell "pm grant ca.dstudio.atvlauncher.pro android.permission.ACCESS_COARSE_LOCATION" >/dev/null 2>&1
    adb_t shell "appops set ca.dstudio.atvlauncher.pro MANAGE_EXTERNAL_STORAGE allow" >/dev/null 2>&1
    adb_t shell "appops set ca.dstudio.atvlauncher.pro LEGACY_STORAGE allow" >/dev/null 2>&1
    adb_t shell "appops set com.aurora.store MANAGE_EXTERNAL_STORAGE allow" >/dev/null 2>&1
    adb_t shell "appops set com.aurora.store REQUEST_INSTALL_PACKAGES allow" >/dev/null 2>&1
    ok "Permissions applied (missing apps are simply skipped by Android)."
}

apply_privacy_pack() {
    info "NTP priority + captive portal off..."
    adb_t shell "settings put global ntp_server_list time.google.com,in.pool.ntp.org,ntp.jioblaze.net" >/dev/null 2>&1
    adb_t shell "settings put global ntp_server time.google.com" >/dev/null 2>&1
    adb_t shell "settings put global ntp_timeout 5000" >/dev/null 2>&1
    adb_t shell "settings put global captive_portal_mode 0" >/dev/null 2>&1
    adb_t shell "settings put global captive_portal_detection_enabled 0" >/dev/null 2>&1
    info "Private DNS automatic mode (avoids hard-failing internet checks when a DoT host is unreachable)..."
    adb_t shell "settings put global private_dns_mode opportunistic" >/dev/null 2>&1
    adb_t shell "settings delete global private_dns_specifier" >/dev/null 2>&1
    ok "Private DNS -> Automatic; NTP -> time.google.com."
}

apply_rename() {
    info "Renaming the public device identity to 'Android TV'..."
    adb_t shell "settings put global device_name 'Android TV'" >/dev/null 2>&1
    adb_t shell "settings put secure bluetooth_name 'Android TV'" >/dev/null 2>&1
    adb_t shell "settings put global net.hostname 'Android-TV'" >/dev/null 2>&1
    adb_t shell "settings put global wifi_p2p_device_name 'Android TV'" >/dev/null 2>&1
    adb_t shell "settings put global synced_device_name 'Android TV'" >/dev/null 2>&1
    ok "Device name set to 'Android TV' (hostname Android-TV)."
}

restore_launcher_profile() {
    local b=""
    if [ -f "$TOOLS_DIR/backup.atvl" ]; then
        b="$TOOLS_DIR/backup.atvl"
    elif [ -n "$REF_DIR" ] && [ -f "$REF_DIR/backup.atvl" ]; then
        b="$REF_DIR/backup.atvl"
    fi
    if [ -z "$b" ]; then
        warn "backup.atvl not found in tools/ — skipping launcher profile restore."
        return 0
    fi
    if ! pkg_installed ca.dstudio.atvlauncher.pro; then
        warn "ATV Launcher Pro is not installed — install it first (sub-option 1)."
        return 1
    fi
    adb_t shell "mkdir -p /sdcard/Download" >/dev/null 2>&1
    push_file "$b" /sdcard/backup.atvl || return 1
    info "Restoring profile and confirming with DPAD keys..."
    adb_t shell "am start -a android.intent.action.VIEW -d 'file:///sdcard/backup.atvl' -t 'application/zip' ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.backup.ui.OpenBackupActivity" >/dev/null 2>&1
    sleep 2
    adb_t shell "input keyevent 20; sleep 0.2; input keyevent 20; sleep 0.2; input keyevent 20; sleep 0.2; input keyevent 22; sleep 0.2; input keyevent 23" >/dev/null 2>&1
    sleep 2
    adb_t shell "cmd package set-home-activity --user 0 ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.screens.launcher.LauncherActivity" >/dev/null 2>&1
    adb_t shell "input keyevent 3" >/dev/null 2>&1
    ok "Launcher profile restored — check the TV for wallpaper/widgets."
}

backup_launcher_profile() {
    local out="$TOOLS_DIR/backup.atvl"
    if ! pkg_installed ca.dstudio.atvlauncher.pro; then
        err "ATV Launcher Pro is not installed."
        return 1
    fi
    info "Opening ATV Launcher Pro. Use its Backup/Export option and save as /sdcard/backup.atvl."
    adb_t shell "am start -n ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.screens.launcher.LauncherActivity" >/dev/null 2>&1 || true
    read -r -p "After exporting the profile (including its wallpaper, if offered) to /sdcard/backup.atvl, press Enter... " _ || true
    mkdir -p "$TOOLS_DIR"
    if ! adb_t pull /sdcard/backup.atvl "$out" >/dev/null 2>&1 || [ ! -s "$out" ]; then
        err "Could not retrieve /sdcard/backup.atvl. Export it from the launcher and retry."
        return 1
    fi
    ok "Launcher profile saved to tools/backup.atvl; recovery will offer it after a reset."
    info "If the launcher export includes the selected wallpaper, it will return with that profile."
}

apply_screensaver() {
    if ! pkg_installed com.neilturner.aerialviews; then
        warn "Aerial Views (com.neilturner.aerialviews) is not installed."
        case "$(ask 'Open Aerial Views in Play Store on TV to install it? [Y/n]: ' 'Y')" in
            y|Y|yes|YES)
                adb_t shell "am start -a android.intent.action.VIEW -d 'market://details?id=com.neilturner.aerialviews'" >/dev/null 2>&1 || true
                read -r -p "Install Aerial Views on the TV, then press Enter to continue... " _ || true
                ;;
        esac
    fi
    if pkg_installed com.neilturner.aerialviews; then
        adb_t shell "settings put secure screensaver_components com.neilturner.aerialviews/com.neilturner.aerialviews.ui.screensaver.DreamActivity" >/dev/null 2>&1
        ok "Aerial Views 4K screensaver selected."
    else
        adb_t shell "pm enable com.android.dreams.basic" >/dev/null 2>&1
        adb_t shell "settings put secure screensaver_components com.android.dreams.basic/.Colors" >/dev/null 2>&1
        ok "BasicDreams fallback screensaver selected."
    fi
    adb_t shell "settings put secure screensaver_enabled 1" >/dev/null 2>&1
    adb_t shell "settings put secure screensaver_activate_on_sleep 1" >/dev/null 2>&1
    adb_t shell "settings put secure screensaver_activate_on_dock 1" >/dev/null 2>&1
    adb_t shell "settings put system screen_off_timeout 300000" >/dev/null 2>&1
    adb_t shell "settings put secure sleep_timeout 1800000" >/dev/null 2>&1
    adb_t shell "settings put global hdmi_control_auto_tv_off_enabled 1" >/dev/null 2>&1
    ok "Screensaver + sleep timeouts configured."
}

apply_reference_debloat() {
    require_root || return 1
    err "Reference profile: ${#REF_DEBLOAT_PKGS[@]} packages (aggressive)."
    warn "It additionally disables com.jio.sdk and com.jio.stb.jioservice, which the"
    warn "pre-Magisk root path and the settings stack rely on; only safe with Magisk root."
    warn "Undo with option B (rollback)."
    confirm_yes "Type YES to apply the reference debloat: " || return 1
    {
        printf '#!/system/bin/sh\n'
        local p
        for p in "${REF_DEBLOAT_PKGS[@]}"; do
            printf 'pm disable-user --user 0 %s >/dev/null 2>&1 || true\n' "$p"
        done
        printf 'echo ref-debloat-done\n'
    } >"$TMPDIR_LOCAL/ref_debloat.sh"
    run_root_script "$TMPDIR_LOCAL/ref_debloat.sh" jio_ref_debloat.sh | tail -n 2
    ok "Reference debloat applied."
}

step_curated_pack() {
    hr "CURATED TV APPS + PRIVACY PACK"
    require_device || return 1
    if [ -n "$REF_DIR" ] && [ -d "$REF_DIR" ]; then
        ok "Using tools/ (+ optional kit: $REF_DIR)"
    else
        ok "Using tools/ ($TOOLS_DIR)"
    fi

    local c
    while true; do
        say ""
        say "  1) Install curated apps (asked one by one; nothing downloads until you say yes)"
        say "  2) Permissions / AppOps for launcher + Aurora"
        say "  3) Privacy: NTP fix, captive portal off, Private DNS automatic"
        say "  4) Rename device to 'Android TV' (BT / LAN / Cast)"
        say "  5) Restore ATV Launcher Pro profile (backup.atvl)"
        say "  6) Screensaver (Aerial Views) + sleep timeouts"
        say "  7) All of the above"
        say "  8) Reference debloat profile (aggressive, root only)"
        say "  9) Google keyboard (Gboard) — install & set as default IME"
        say " 10) Back up launcher profile / wallpaper to tools/backup.atvl"
        say "  0) Back"
        c="$(ask 'Choice: ' '0')"
        case "$c" in
            1) install_curated_apps ;;
            2) grant_curated_perms ;;
            3) apply_privacy_pack ;;
            4) apply_rename ;;
            5) restore_launcher_profile ;;
            6) apply_screensaver ;;
            7)
                install_curated_apps
                grant_curated_perms
                apply_privacy_pack
                apply_rename
                restore_launcher_profile
                apply_screensaver
                ;;
            8) apply_reference_debloat ;;
            9) install_gboard || true ;;
            10) backup_launcher_profile ;;
            0) return 0 ;;
            *) warn "Invalid choice: $c" ;;
        esac
    done
}

# =============================================================================
# ROLLBACK TO STOCK JIO
# =============================================================================
step_rollback() {
    hr "ROLLBACK TO STOCK JIO"
    require_device || return 1
    err "This re-enables Jio OTA, telemetry and the stock launcher."
    warn "jio-fixes still hides JioLauncher via .replace — disable that module in"
    warn "Magisk too if you want the stock Home back."
    confirm_yes "Type YES to roll back: " || return 1

    local p
    info "Re-enabling ${#ROLLBACK_PKGS[@]} packages..."
    for p in "${ROLLBACK_PKGS[@]}"; do
        adb_t shell "pm enable $p" >/dev/null 2>&1
    done
    adb_t shell "cmd package set-home-activity --user 0 com.iwedia.ui.rjio.launcher.reliance/com.iwedia.ui.rjio.launcher.ui.intro.IntroActivity" >/dev/null 2>&1
    adb_t shell "am start -W -a android.intent.action.MAIN -c android.intent.category.HOME" >/dev/null 2>&1
    ok "Stock Jio packages re-enabled and Home pointed back at the Jio launcher."
}

# =============================================================================
# STEP 12 — verify everything
# =============================================================================
PASS=0
FAIL=0

vcheck() { # vcheck <name> <expected substring> <adb shell args...>
    local name="$1" expect="$2" out
    shift 2
    out="$(adb_t shell "$@" 2>/dev/null | tr -d '\r')"
    if printf '%s' "$out" | grep -q -- "$expect"; then
        printf '  %sOK%s   %s\n' "$C_GRN" "$C_RESET" "$name"
        PASS=$((PASS + 1))
    else
        printf '  %sFAIL%s %s\n' "$C_RED" "$C_RESET" "$name"
        printf '       expected: %s\n       got     : %s\n' "$expect" "${out:-<empty>}"
        [ -n "${VCHECK_HINT:-}" ] && printf '       fix: %s\n' "$VCHECK_HINT"
        FAIL=$((FAIL + 1))
    fi
    VCHECK_HINT=""
}

step_verify() {
    hr "VERIFY EVERYTHING"
    require_device || return 1
    PASS=0
    FAIL=0

    say "-- Boot / root --"
    vcheck "bootloader unlocked" "unlocked" getprop ro.boot.vbmeta.device_state
    vcheck "SELinux permissive" "Permissive" getenforce
    vcheck "root available" "uid=0" "su -c id"
    vcheck "Magisk responds" "MAGISK" "su -c 'magisk -v'"

    say ""
    say "-- Reset-survival payload --"
    local payload_log
    payload_log="$(adb_t shell "su -c 'tail -n 5 /data/local/tmp/boot_payload.log'" 2>/dev/null | tr -d '\r')"
    if printf '%s' "$payload_log" | grep -q 'boot payload done'; then
        printf '  %sOK%s   payload baked and ran on this boot\n' "$C_GRN" "$C_RESET"
        PASS=$((PASS + 1))
    elif [ -n "$payload_log" ]; then
        printf '  %sFAIL%s payload log present but its last run did not finish\n' "$C_RED" "$C_RESET"
        printf '       see: adb shell su -c "cat /data/local/tmp/boot_payload.log"\n'
        FAIL=$((FAIL + 1))
    else
        printf '  %sSKIP%s no boot payload baked (option X)\n' "$C_YEL" "$C_RESET"
    fi

    say ""
    say "-- Home / provisioning --"
    vcheck "user_setup_complete=1" "1" settings get secure user_setup_complete
    vcheck "device_provisioned=1" "1" settings get global device_provisioned

    say ""
    say "-- Voice & Keyboard --"
    vcheck "voice_interaction_service -> Katniss" "KatnissVoiceInteractionService" \
        settings get secure voice_interaction_service
    vcheck "assistant -> Katniss" "KatnissVoiceInteractionService" \
        settings get secure assistant
    vcheck "voice_recognition_service -> Katniss" "KatnissRecognitionService" \
        settings get secure voice_recognition_service
    vcheck "BLE remote key 217 -> ASSIST" "ASSIST" \
        "su -c 'grep -Eh \"^key[[:space:]]+217\" /data/adb/modules/jio-fixes/system/usr/keylayout/Vendor_057a_Product_*.kl'"
    vcheck "default IME -> Gboard" "com.google.android.inputmethod.latin" \
        settings get secure default_input_method

    say ""
    say "-- Inactivity timer --"
    local timer_all timer_dis
    timer_all="$(adb_t shell "pm list packages | grep -i inactivitytimer" 2>/dev/null | tr -d '\r')"
    timer_dis="$(adb_t shell "pm list packages -d | grep -i inactivitytimer" 2>/dev/null | tr -d '\r')"
    if [ -n "$timer_dis" ] || [ -z "$timer_all" ]; then
        printf '  %sOK%s   inactivity timer hidden/disabled\n' "$C_GRN" "$C_RESET"
        PASS=$((PASS + 1))
    else
        printf '  %sFAIL%s inactivity timer still enabled\n' "$C_RED" "$C_RESET"
        FAIL=$((FAIL + 1))
    fi

    say ""
    say "-- Critical Jio packages (must stay enabled) --"
    local p
    for p in "${CRITICAL_PKGS[@]}"; do
        if ! pkg_present "$p"; then
            printf '  %sSKIP%s %s not installed on this box\n' "$C_YEL" "$C_RESET" "$p"
        elif pkg_disabled "$p"; then
            printf '  %sFAIL%s %s is DISABLED (breaks remote/settings)\n' "$C_RED" "$C_RESET" "$p"
            printf '       fix: adb -s %s shell pm enable %s\n' "${TARGET:-<device>}" "$p"
            FAIL=$((FAIL + 1))
        else
            printf '  %sOK%s   %s enabled\n' "$C_GRN" "$C_RESET" "$p"
            PASS=$((PASS + 1))
        fi
    done

    say ""
    say "-- Magisk modules --"
    vcheck "jio-fixes module present" "jio-fixes" "su -c 'ls /data/adb/modules'"
    vcheck "JioRcuUpdate hidden (.replace)" "found" \
        "su -c 'test -f /data/adb/modules/jio-fixes/system/priv-app/JioRcuUpdate/.replace && echo found'"

    say ""
    say "-- Debloat (safe list) --"
    # Expected state: not active. Disabled, uninstalled or hidden all count as
    # done; only "installed AND enabled" is a failure.
    for p in com.rjil.jiobtsetting com.rjil.jiostbsetting com.jio.stb.jioservice; do
        if pkg_not_active "$p"; then
            if pkg_disabled "$p"; then
                printf '  %sOK%s   %s disabled\n' "$C_GRN" "$C_RESET" "$p"
            else
                printf '  %sOK%s   %s not installed (nothing to disable)\n' "$C_GRN" "$C_RESET" "$p"
            fi
            PASS=$((PASS + 1))
        else
            printf '  %sFAIL%s %s is still enabled\n' "$C_RED" "$C_RESET" "$p"
            printf '       fix: pm disable-user --user 0 %s  (Step 7)\n' "$p"
            FAIL=$((FAIL + 1))
        fi
    done

    say ""
    say "-- Extras --"
    if is_youtube_bridge; then
        printf '  %sOK%s   ATV SmartTube bridge installed (com.google.android.youtube.tv)\n' "$C_GRN" "$C_RESET"
        PASS=$((PASS + 1))
    elif pkg_installed com.google.android.youtube.tv; then
        printf '  %sFAIL%s com.google.android.youtube.tv is the real YouTube TV, not the bridge\n' "$C_RED" "$C_RESET"
        FAIL=$((FAIL + 1))
    else
        printf '  %sFAIL%s YouTube voice bridge missing\n' "$C_RED" "$C_RESET"
        FAIL=$((FAIL + 1))
    fi
    vcheck "Gboard installed" "com.google.android.inputmethod.latin" \
        "pm list packages | grep -x 'package:com.google.android.inputmethod.latin'"
    vcheck "animations off" "0" settings get global window_animation_scale
    vcheck "cached_apps_freezer enabled" "enabled" settings get global cached_apps_freezer

    local home
    home="$(adb_t shell "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME" 2>/dev/null | tr -d '\r' | tail -n 1)"
    case "$home" in
        *atvlauncher*)
            printf '  %sOK%s   default Home is ATV Launcher Pro\n' "$C_GRN" "$C_RESET"
            PASS=$((PASS + 1))
            ;;
        *)
            printf '  %sFAIL%s default Home: %s\n' "$C_RED" "$C_RESET" "${home:-<unknown>}"
            FAIL=$((FAIL + 1))
            ;;
    esac

    say ""
    say "=================================================="
    if [ "$FAIL" -eq 0 ]; then
        ok "All $PASS checks passed."
        return 0
    fi
    err "$PASS passed, $FAIL failed — see the lines above."
    return 1
}

# =============================================================================
# STEP 13 — reboot helpers
# =============================================================================
step_reboot() {
    hr "REBOOT"
    require_device || return 1
    say "  1) Reboot system"
    say "  2) Reboot to recovery"
    say "  3) Reboot to bootloader/fastboot (READ-ONLY: do not flash there)"
    say "  0) Back"
    local c
    c="$(ask 'Choice: ' '0')"
    case "$c" in
        1)
            adb_t reboot >/dev/null 2>&1 || true
            wait_for_boot
            ;;
        2)
            adb_t reboot recovery >/dev/null 2>&1 || true
            warn "Recovery uses a USB keyboard. ADB will be off until you re-run the unlocker."
            ;;
        3)
            warn "U-Boot fastboot is heavily restricted: no flash/format/slot_active."
            warn "Flashing there can brick the box (Amlogic burn mode is disabled)."
            confirm_yes "Type YES to reboot to bootloader: " || return 1
            adb_t reboot bootloader >/dev/null 2>&1 || true
            ;;
        0) return 0 ;;
        *) warn "Invalid choice." ;;
    esac
    return 0
}

# =============================================================================
# STEP 14 — U-Boot env read / guarded relock
# =============================================================================
step_env_tools() {
    hr "U-BOOT ENV (read-only) / RELOCK"
    require_device || return 1
    say "  1) Read lock, lock_state, EnableSelinux (uses the one-shot CVE)"
    say "  2) Relock bootloader (DANGEROUS — blocked while root is present)"
    say "  0) Back"
    local c
    c="$(ask 'Choice: ' '0')"
    case "$c" in
        1)
            warn "The CVE breaks the Zygote connection: only ONE run per boot."
            confirm_yes "Type YES to read the env now: " || return 1
            invoke_bootenv "read lock && CLASSPATH=/cache/be.jar:/vendor/framework/droidlogic.jar /system/bin/app_process / BootEnv read lock_state && CLASSPATH=/cache/be.jar:/vendor/framework/droidlogic.jar /system/bin/app_process / BootEnv read EnableSelinux"
            ;;
        2)
            err "RELOCKING WITH MAGISK FLASHED BRICKS THE BOX (AVB failure)."
            err "Amlogic burn mode is disabled — there is no recovery from that."
            local rootout
            rootout="$(adb_t shell 'su -c id' 2>/dev/null | tr -d '\r')"
            case "$rootout" in
                *uid=0*)
                    err "Root is active (su works) — relock is hard-blocked."
                    warn "Restore the stock boot image and remove Magisk first."
                    return 1
                    ;;
            esac
            say ""
            say "Type the exact phrase to continue:"
            local phrase
            phrase="$(ask 'Phrase: ' '')"
            if [ "$phrase" != "RELOCK STOCK ONLY" ]; then
                warn "Cancelled."
                return 1
            fi
            confirm_yes "Type YES to write lock 10101000: " || return 1
            invoke_bootenv "set lock 10101000 && CLASSPATH=/cache/be.jar:/vendor/framework/droidlogic.jar /system/bin/app_process / BootEnv set EnableSelinux enforcing"
            ;;
        0) return 0 ;;
        *) warn "Invalid choice." ;;
    esac
    return 0
}

# =============================================================================
# GUIDED FULL RUN
# =============================================================================
guided_run() {
    hr "GUIDED FULL RUN"
    say "This walks the whole chain with a confirmation at every dangerous step."
    say "You can stop at any point with Ctrl-C and resume from the menu later."
    say ""

    step_status || { warn "Stopping: no device."; return 1; }
    pause

    say ""
    say ">>> PHASE 1: unlock ADB"
    step_unlock_adb || { warn "Stopping at ADB unlock."; return 1; }
    pause

    say ""
    say ">>> PHASE 2: unlock bootloader + factory reset"
    step_unlock_bootloader || { warn "Stopping at bootloader unlock."; return 1; }
    say ""
    warn "Finish the factory reset on the TV with the USB keyboard, then press Enter."
    pause

    say ""
    say ">>> PHASE 3: re-enable ADB + freeze OTA"
    step_post_reset || { warn "Stopping: ADB not back after reset."; return 1; }
    pause

    say ""
    say ">>> PHASE 4: SELinux permissive"
    step_selinux || { warn "Stopping at SELinux."; return 1; }
    pause

    say ""
    say ">>> PHASE 5: backup + Magisk install"
    step_backup_magisk || { warn "Stopping at backup."; return 1; }
    say ""
    warn "Now patch /sdcard/Download/boot_stock.img in Magisk on the TV,"
    warn "then press Enter here to flash the result."
    pause

    say ""
    say ">>> PHASE 6: flash patched boot"
    step_flash_boot || { warn "Stopping at flash."; return 1; }
    say ""
    warn "Grant Shell root in Magisk -> Superuser, then press Enter."
    pause

    say ""
    say ">>> PHASE 6b: bake the reset-survival payload"
    if yn 'Bake the ADB/root payload into boot<slot> so a factory reset is cheap? [Y/n]: ' 'Y'; then
        step_bake_boot || warn "Payload bake failed or was cancelled; boot<slot> unchanged."
    fi
    pause

    say ""
    say ">>> PHASE 7: root post-setup"
    step_post_setup || { warn "Stopping at post-setup."; return 1; }
    pause

    say ""
    say ">>> PHASE 8: voice bridge"
    if yn 'Install the SmartTube voice bridge? [Y/n]: ' 'Y'; then
        step_voice_bridge || warn "Voice bridge step failed."
    fi

    say ""
    say ">>> PHASE 9: snappy pack"
    if yn 'Apply the snappy responsiveness pack? [Y/n]: ' 'Y'; then
        step_snappy || warn "Snappy step failed."
    fi

    say ""
    say ">>> PHASE 10: curated apps + privacy pack (optional)"
    if yn 'Run the curated apps + privacy pack? [y/N]: ' 'N'; then
        step_curated_pack || warn "Curated pack step failed."
    fi

    say ""
    say ">>> PHASE 11: verification"
    step_verify
    say ""
    ok "Guided run finished. Log: ${LOG_FILE:-<none>}"
    return 0
}

# =============================================================================
# CONFIGURE REMOTE KEYS
#==============================================================================
# TV Keys (io.github.urtuba.tvkeys) copies its daemon to this path the first
# time the app runs. `tvkeys learn` prints the code and name of each key press.
TVKEYS_PKG="io.github.urtuba.tvkeys"
TVKEYS_BIN="/data/local/tmp/tvkeys/tvkeys"
TVKEYS_REMOTE_CONF="/data/local/tmp/tvkeys/keys.conf"

tvkeys_bin_ready() {
    adb_t shell "[ -x $TVKEYS_BIN ]" >/dev/null 2>&1
}

deploy_tvkeys_binary() { # copy libtvkeys.so out of the APK when the app has not
    local apk abi lib tmp
    apk="$(find_tool tvkeys.apk)"
    [ -z "$apk" ] && apk="$TOOLS_DIR/tvkeys.apk"
    if [ ! -f "$apk" ]; then
        err "tvkeys.apk is not in tools/."
        return 1
    fi
    abi="$(adb_t shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r\n')"
    case "$abi" in
        arm64*) lib="lib/arm64-v8a/libtvkeys.so" ;;
        *) lib="lib/armeabi-v7a/libtvkeys.so" ;;
    esac
    tmp="$TMPDIR_LOCAL/tvkeys"
    rm -f "$tmp" 2>/dev/null || true
    if command -v unzip >/dev/null 2>&1; then
        unzip -p "$apk" "$lib" >"$tmp" 2>/dev/null || true
    elif resolve_python; then
        "$PYTHON" -c 'import sys, zipfile
apk, member, out = sys.argv[1], sys.argv[2], sys.argv[3]
with zipfile.ZipFile(apk) as z, open(out, "wb") as f:
    f.write(z.read(member))' "$(native_path "$apk")" "$lib" "$(native_path "$tmp")" 2>/dev/null || true
    else
        err "Need unzip or Python 3 to extract the TV Keys daemon."
        return 1
    fi
    if [ ! -s "$tmp" ]; then
        err "Could not extract $lib from tvkeys.apk."
        return 1
    fi
    adb_t shell "mkdir -p /data/local/tmp/tvkeys" >/dev/null 2>&1
    push_file "$tmp" "$TVKEYS_BIN" || return 1
    adb_t shell "chmod 755 $TVKEYS_BIN" >/dev/null 2>&1
    return 0
}

ensure_tvkeys() {
    install_apk_if_needed "$TVKEYS_PKG" "tvkeys.apk" "TV Keys" || return 1
    if tvkeys_bin_ready; then
        ok "TV Keys daemon is already on the box."
        return 0
    fi
    info "Opening TV Keys so it can copy its daemon..."
    adb_t shell "am start -n ${TVKEYS_PKG}/.MainActivity" >/dev/null 2>&1 || true
    warn "If the TV asks to allow a debugging connection, tick Always allow and confirm."
    local i
    for i in 1 2 3 4 5; do
        tvkeys_bin_ready && break
        sleep 2
    done
    if ! tvkeys_bin_ready; then
        read -r -p "Allow the prompt on the TV if it is showing, then press Enter... " _ || true
        sleep 2
    fi
    if tvkeys_bin_ready; then
        ok "TV Keys daemon is ready."
        return 0
    fi
    info "The app has not copied the daemon yet — pushing it from the APK."
    deploy_tvkeys_binary || return 1
    ok "TV Keys daemon is at $TVKEYS_BIN."
    return 0
}

push_keys_conf() { # push_keys_conf <local keys.conf>
    local src="$1" tmp
    tmp="$TMPDIR_LOCAL/keys.conf"
    tr -d '\r' <"$src" >"$tmp" || return 1
    adb_t shell "mkdir -p /data/local/tmp/tvkeys" >/dev/null 2>&1
    info "Pushing keys.conf -> $TVKEYS_REMOTE_CONF ..."
    push_file "$tmp" "$TVKEYS_REMOTE_CONF" || return 1
    info "Starting TV Keys..."
    adb_t shell "$TVKEYS_BIN start" 2>&1 | tr -d '\r' | tee_log | tail -n 4 || true
    keep_tvkeys_alive
    ok "Pushed keys.conf to $TVKEYS_REMOTE_CONF."
    return 0
}

keep_tvkeys_alive() {
    # Android cannot make a regular app impossible to stop, but these exempt it
    # from Doze/background limits so its key daemon is less likely to be killed.
    adb_t shell "cmd deviceidle whitelist +$TVKEYS_PKG" >/dev/null 2>&1 || true
    adb_t shell "appops set $TVKEYS_PKG RUN_IN_BACKGROUND allow" >/dev/null 2>&1 || true
    adb_t shell "appops set $TVKEYS_PKG RUN_ANY_IN_BACKGROUND allow" >/dev/null 2>&1 || true
    info "TV Keys exempted from Doze and background limits (Android can still force-stop apps manually)."
}

edit_keys_conf() { # edit_keys_conf <path>
    local conf_file="$1"
    info "Left side is the key name (from learn). Right side is app:<package> or a shell command."
    info "Opening keys.conf..."
    if command -v notepad.exe >/dev/null 2>&1; then
        notepad.exe "$(native_path "$conf_file")"
    elif [ -n "${EDITOR:-}" ]; then
        "$EDITOR" "$conf_file"
    else
        nano "$conf_file"
    fi
    until yn 'Have you finished editing and saved keys.conf? [y/N]: ' 'N'; do
        info "Waiting until you finish editing..."
        sleep 2
    done
}

learn_remote_keys() {
    say ""
    say "Press the keys you want to map on the remote."
    say "Each press prints its code and name. Press Ctrl-C here when you are finished."
    say ""
    trap 'true' INT
    if [ -n "$TARGET" ]; then
        "$ADB" -s "$TARGET" shell "$TVKEYS_BIN learn" </dev/null || true
    else
        "$ADB" shell "$TVKEYS_BIN learn" </dev/null || true
    fi
    trap - INT
    say ""
    say "Write those key names down before continuing (for example F8, INFO, HELP)."
    say "You will type them on the left side of keys.conf."
    pause
}

step_configure_keys() {
    hr "CONFIGURE REMOTE KEYS (keys.conf)"
    require_device || return 1

    local conf_file="$REPO_ROOT/tools/keys.conf"
    if [ ! -f "$conf_file" ]; then
        err "Missing $conf_file"
        return 1
    fi

    ensure_tvkeys || return 1

    say ""
    say "Default keys.conf:"
    tr -d '\r' <"$conf_file"
    say ""

    if yn 'Use the default layout? [Y/n]: ' 'Y'; then
        push_keys_conf "$conf_file" || {
            err "Failed to push keys.conf"
            return 1
        }
        return 0
    fi

    if yn 'Learn key names by pressing them on the remote first? [Y/n]: ' 'Y'; then
        if ! tvkeys_bin_ready; then
            err "TV Keys daemon is missing ($TVKEYS_BIN)."
            return 1
        fi
        learn_remote_keys
    fi

    edit_keys_conf "$conf_file"
    push_keys_conf "$conf_file" || {
        err "Failed to push keys.conf"
        return 1
    }
    return 0
}


# =============================================================================
# MENU
# =============================================================================
usage() {
    cat <<EOF
Jio STB JMSB200A — menu-driven setup

Usage: $(basename "$0") [options]

Options:
  --ip <IP>        Box IP (port 5555 is added automatically)
  --serial <S>     Use a USB serial instead of Wi-Fi ADB
  --adb <PATH>     Path to adb / adb.exe
  --ref <DIR>      Path to the optional reference kit
  --status         Print device status and exit
  --verify         Run the verification report and exit
  --paths          Show detected adb / repo / reference-kit paths and exit
  -h, --help       Show this help

Environment:
  ADB, TARGET      Same as --adb / --serial
  REF_DIR          Same as --ref
  ASSET_BASE_URL   Mirror for the downloadable APK/zip release

Menu (interactive):
  -- Main Workflow (Steps 1-9) --
   1  Unlock ADB (stock box — Direct Ethernet / Wi-Fi)
   2  Unlock bootloader + factory reset
   3  Re-enable ADB after reset + freeze OTA
   4  SELinux permissive
   5  Backup partitions + install Magisk
   6  Verify & flash patched boot
   7  Post-setup (ATV Launcher + Debloat + GApps + jio-fixes)
   8  Voice search -> SmartTube bridge
   9  Snappy pack (apply / revert)

  -- Device & Utilities --
   S  Status & safety pre-flight
   C  Connect / scan network for STB
   V  Verify everything
   R  Reboot (system / recovery / bootloader)
   E  U-Boot env read-only / relock (guarded)
   P  Curated TV apps + privacy pack (reference kit)
   K  Configure remote keys (TV Keys)
   B  Rollback to stock Jio
   F  Recover after factory reset (already unlocked + patched)
   G  Guided full run (Steps 1-9)
   0  Exit

Reference kit (optional, auto-detected):
  a kit folder next to this repo, or set REF_DIR=/path/to/kit
  Provides: direct-Ethernet TR-069 ADB unlock, curated APKs, backup.atvl,
  privacy/DNS profile, aggressive debloat profile and the rollback package list.
EOF
}

menu() {
    while true; do
        local conn_badge eth_badge
        if is_online; then
            conn_badge="${C_GRN}[ONLINE]${C_RESET}"
        else
            conn_badge="${C_YEL}[OFFLINE]${C_RESET}"
        fi
        if [ -f "$ETH_STATE_FILE" ]; then
            eth_badge="  ${C_CYN}[ETH 192.168.10.1]${C_RESET}"
        else
            eth_badge=""
        fi

        printf '\n%s+--------------------------------------------------------+%s\n' "$C_CYN" "$C_RESET"
        printf '%s|  Jio STB JMSB200A (24.2.61) — Setup & Modding Suite    |%s\n' "$C_BLD" "$C_RESET"
        printf '%s+--------------------------------------------------------+%s\n' "$C_CYN" "$C_RESET"
        printf '  Target : %-22s %b%b\n' "${TARGET:-<none>}" "$conn_badge" "$eth_badge"
        printf '  ADB    : %s\n' "${ADB:-<not found>}"
        printf '  Log    : %s\n' "${LOG_FILE:-<none>}"
        printf '%s----------------------------------------------------------%s\n' "$C_CYN" "$C_RESET"
        printf '  %sMain Workflow (Steps 1-9)%s\n' "$C_BLD" "$C_RESET"
        cat <<'EOF'
   1–9  Individual setup steps (run in order on a stock box)
   G    Guided full setup (runs Steps 1–9)
   F    Factory-reset recovery (already unlocked/patched boxes)
   X    Bake or remove reset-survival payload
EOF
        printf '\n  %sOther options%s  (all original features remain available)\n' "$C_BLD" "$C_RESET"
        cat <<'EOF'
   S  Check status / safety
   C  Find or connect to the box
   V  Verify setup
   R  Reboot options
   E  U-Boot environment tools (guarded)
   P  Apps, Play Store picks + privacy settings
   K  Remote key mappings (TV Keys)
   B  Roll back to stock Jio
   0  Exit
EOF
        printf '%s----------------------------------------------------------%s\n' "$C_CYN" "$C_RESET"
        local choice
        printf 'Select an option: '
        read -r choice || return 0
        case "$choice" in
            1) step_unlock_adb ;;
            2) step_unlock_bootloader ;;
            3) step_post_reset ;;
            4) step_selinux ;;
            5) step_backup_magisk ;;
            6) step_flash_boot ;;
            7) step_post_setup ;;
            8) step_voice_bridge ;;
            9) step_snappy ;;
            x|X) step_bake_boot ;;
            s|S) step_status ;;
            c|C) step_choose_target ;;
            v|V) step_verify ;;
            r|R) step_reboot ;;
            e|E) step_env_tools ;;
            p|P) step_curated_pack ;;
            k|K) step_configure_keys ;;
            b|B) step_rollback ;;
            f|F)
                local recovery_script="$REPO_ROOT/scripts/recover_after_factory_reset.sh"
                if [ -f "$recovery_script" ]; then
                    local -a recovery_args=()
                    [ -n "$TARGET" ] && recovery_args+=(--ip "${TARGET%:5555}")
                    [ -n "$ADB" ] && recovery_args+=(--adb "$ADB")
                    bash "$recovery_script" "${recovery_args[@]}"
                else
                    err "Missing scripts/recover_after_factory_reset.sh"
                fi
                ;;
            g|G) guided_run ;;
            0|q|Q)
                if is_windows_shell && [ -f "$ETH_STATE_FILE" ]; then
                    case "$(ask 'PC Ethernet is still set to 192.168.10.1. Restore to DHCP before exit? [y/N]: ' 'N')" in
                        y|Y|yes|YES) eth_restore_windows || true ;;
                    esac
                fi
                say "Bye."; return 0 ;;
            *) warn "Invalid option: $choice" ;;
        esac
        printf '\n'
        read -r -p "Press Enter to return to the menu..." _ || true
    done
}

# =============================================================================
# MAIN
# =============================================================================
main() {
    local mode="menu" arg_ip="" arg_serial=""

    while [ $# -gt 0 ]; do
        case "$1" in
            --ip)
                [ $# -ge 2 ] || { err "--ip needs a value"; exit 1; }
                arg_ip="$2"; shift 2 ;;
            --serial)
                [ $# -ge 2 ] || { err "--serial needs a value"; exit 1; }
                arg_serial="$2"; shift 2 ;;
            --adb)
                [ $# -ge 2 ] || { err "--adb needs a value"; exit 1; }
                ADB="$2"; shift 2 ;;
            --ref)
                [ $# -ge 2 ] || { err "--ref needs a value"; exit 1; }
                REF_DIR="$2"; shift 2 ;;
            --status) mode="status"; shift ;;
            --verify) mode="verify"; shift ;;
            --paths) mode="paths"; shift ;;
            -h|--help) usage; exit 0 ;;
            *) err "Unknown option: $1"; usage; exit 1 ;;
        esac
    done

    init_log
    # find_reference() honours a preset REF_DIR (--ref / REF_DIR=...).
    REF_DIR="$(find_reference || true)"
    resolve_adb || { err "adb not found. Install platform-tools or pass --adb PATH."; exit 1; }

    if [ -n "$arg_ip" ]; then
        if [[ "$arg_ip" != *:* ]]; then arg_ip="${arg_ip}:5555"; fi
        TARGET="$arg_ip"
        printf '%s\n' "$TARGET" >"$CONFIG_FILE" 2>/dev/null
    elif [ -n "$arg_serial" ]; then
        TARGET="$arg_serial"
        printf '%s\n' "$TARGET" >"$CONFIG_FILE" 2>/dev/null
    elif [ -z "$TARGET" ] && [ -f "$CONFIG_FILE" ]; then
        TARGET="$(head -n 1 "$CONFIG_FILE" | tr -d '\r\n')"
        if ! valid_target "$TARGET"; then
            TARGET=""
            rm -f "$CONFIG_FILE" 2>/dev/null || true
        fi
    fi

    case "$mode" in
        status) step_status; exit $? ;;
        verify) step_verify; exit $? ;;
        paths)
            say "repo      : $REPO_ROOT"
            say "tools     : $TOOLS_DIR"
            say "toolkit   : $HK_DIR"
            say "adb       : ${ADB:-<not found>}"
            say "reference : ${REF_DIR:-<not found>}"
            say "captive   : $(find_lab || printf '<not found>')"
            say "target    : ${TARGET:-<default adb device>}"
            say "log       : ${LOG_FILE:-<none>}"
            exit 0
            ;;
    esac

    if [ ! -t 0 ]; then
        err "The interactive menu needs a terminal (stdin is not a TTY)."
        say "Non-interactive modes: --status, --verify, --paths"
        exit 1
    fi

    anim_boot_scifi
    menu
}

main "$@"
