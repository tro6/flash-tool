#!/system/bin/sh
# boot-payload/bootstrap.sh — runs once per boot at sys.boot_completed=1.
#
# Baked into the Magisk ramdisk overlay (overlay.d/sbin/bootstrap.sh), so it also
# runs on the first boot after a factory reset, when /data is brand new.
#
# Rules:
#   * never abort the boot: every step is independent, failures are logged
#   * every step is idempotent, so running it on every boot is harmless
#   * nothing here is needed on a healthy box after the first run, apart from the
#     cheap re-assertions (adb flag, port, key, su policy)
#
# Deliberately NOT set -e: a missing APK or module must not kill the rest.

LOG=/data/local/tmp/boot_payload.log
MARK=/data/adb
D=$(dirname "$0")
MAGISK_BIN="$D/magisk"
if [ ! -x "$MAGISK_BIN" ] && [ -x /data/adb/magisk/magisk ]; then
    MAGISK_BIN=/data/adb/magisk/magisk
fi
if [ ! -x "$MAGISK_BIN" ] && command -v magisk >/dev/null 2>&1; then
    MAGISK_BIN=$(command -v magisk)
fi
MAGISKTMP=""
[ -x "$MAGISK_BIN" ] && MAGISKTMP=$("$MAGISK_BIN" --path 2>/dev/null || true)
[ -n "$MAGISKTMP" ] || MAGISKTMP="$D"
D="$MAGISKTMP"
SHELL_UID=2000

mkdir -p "$(dirname "$LOG")" 2>/dev/null
touch "$LOG" 2>/dev/null
chmod 0644 "$LOG" 2>/dev/null
# keep the log small: one previous generation, ~256 KB each
if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 262144 ]; then
    mv -f "$LOG" "$LOG.1" 2>/dev/null
fi

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null; }
run() { "$@" >> "$LOG" 2>&1 || log "WARN: failed: $*"; }

# unzip for the .apkm split bundles. /data/adb/magisk/busybox only appears after
# step 6b seeds it (i.e. never on a box that was just wiped), so resolve lazily
# and fall back to the copy the bake script embeds in the payload. Without this
# the Gboard/Katniss apkm unpack failed with "could not unpack ... apkm".
unzip_bin() {
    for c in /data/adb/magisk/busybox "$D/magisk-env/busybox"; do
        [ -x "$c" ] && { "$c" unzip "$@"; return $?; }
    done
    if command -v unzip >/dev/null 2>&1; then unzip "$@"; return $?; fi
    return 127
}

log "=== boot payload start (payload dir: $D) ==="

# --- 1. wait for the settings provider (bounded, ~30 s) ---------------------
i=0
while [ "$i" -lt 30 ]; do
    settings get global adb_enabled >/dev/null 2>&1 && break
    i=$((i + 1))
    sleep 1
done

# --- 2. ADB on, TCP 5555 ----------------------------------------------------
run settings put global adb_enabled 1
run settings put global development_settings_enabled 1
setprop service.adb.tcp.port 5555 2>/dev/null
log "adb_enabled=$(settings get global adb_enabled 2>/dev/null) tcp.port=$(getprop service.adb.tcp.port)"

# --- 3. pre-authorised ADB key (no on-screen "Allow USB debugging?") --------
KEYF="$D/adbkey.pub"
if [ -s "$KEYF" ]; then
    KEY=$(cat "$KEYF")
    mkdir -p /data/misc/adb 2>/dev/null
    touch /data/misc/adb/adb_keys 2>/dev/null
    if [ -n "$KEY" ] && ! grep -qF "$KEY" /data/misc/adb/adb_keys 2>/dev/null; then
        echo "$KEY" >> /data/misc/adb/adb_keys && log "adb key added to /data/misc/adb/adb_keys"
    fi
    chown system:shell /data/misc/adb/adb_keys 2>/dev/null
    chmod 0640 /data/misc/adb/adb_keys 2>/dev/null
    restorecon /data/misc/adb/adb_keys 2>/dev/null
else
    log "no adbkey.pub in payload, skipping key pre-authorisation"
fi

# --- 4. adbd up now, before the slow steps ---------------------------------
# `restart` is an init command, not a shell binary, so the shell equivalent
# (and the one that works from an init-started service too) is ctl.restart.
setprop ctl.restart adbd
log "adbd restart requested (port 5555)"

# --- 5. allow adb shell to use su without the (missing) Magisk app ----------
# Magisk recreates magisk.db after a wipe with an empty policy table, so a fresh
# box would deny su until the app is reinstalled and tapped. Idempotent upsert.
if [ -x "$MAGISK_BIN" ]; then
    run "$MAGISK_BIN" --sqlite "INSERT OR REPLACE INTO policies (uid, policy, until, logging, notification) VALUES ($SHELL_UID, 2, 0, 1, 0)"
else
    log "WARN: bundled Magisk CLI is missing or not executable at $MAGISK_BIN"
fi

# --- 6. skip the setup wizard / provisioning gate + full debloat -----------
run settings put secure user_setup_complete 1
run settings put global device_provisioned 1
run settings put secure tv_user_setup_complete 1
run settings put global private_dns_mode off
run settings put global ntp_server time.google.com
run settings put global auto_time 1

# Package state is read once: `pm list packages` costs ~1 s and this runs on
# every boot. pkg_in/pkg_disabled match whole lines, never substrings.
PKGS="$(pm list packages 2>/dev/null)"
DISABLED="$(pm list packages -d 2>/dev/null)"
pkg_in()       { printf '%s\n' "$PKGS"     | grep -qx "package:$1"; }
pkg_disabled() { printf '%s\n' "$DISABLED" | grep -qx "package:$1"; }
# `pm list packages` can still answer "absent" for a package that was installed
# in the same second (seen right after the self-heal installed ATV Launcher:
# "Success" then "ATV Launcher not installed"), so the swap checks retry.
wait_pkg() { # wait_pkg <pkg> [tries]
    n=0
    while [ "$n" -lt "${2:-5}" ]; do
        pkg_in "$1" && return 0
        sleep 2
        n=$((n + 1))
        PKGS="$(pm list packages 2>/dev/null)"
        DISABLED="$(pm list packages -d 2>/dev/null)"
    done
    pkg_in "$1"
}

# --- Home / keyboard safety -------------------------------------------------
# A box that boots to no Home looks bricked, and a box with no IME cannot be
# typed into, so the debloat must never be the thing that removes them. Both
# are resolved at runtime (never hard-coded) and the *replacements* are checked
# before the stock package is retired:
#   stock launcher -> only after ATV Launcher is installed AND Home resolves to it
#   stock keyboard -> only after Gboard is installed AND is the default IME
home_pkg() {
    # `cmd package resolve-activity` answers with the highest-priority intent
    # filter, NOT with the activity the Home button opens. The Home picked with
    # `cmd package set-home-activity` lives in the preferred-activities table,
    # which resolve-activity ignores: on this firmware the stock Jio launcher
    # has priority=2 and ATV Launcher priority=0, so resolve-activity kept
    # answering "stock" even with ATV Launcher selected - and the swap below
    # therefore refused to retire the stock launcher forever. Read the
    # preferred record first, fall back to resolve-activity.
    p=$(preferred_home)
    [ -n "$p" ] || p=$(resolve_home)
    printf '%s\n' "$p"
}
resolve_home() {
    cmd package resolve-activity --brief -a android.intent.action.MAIN \
        -c android.intent.category.HOME 2>/dev/null | tr -d '\r' | tail -n 1 | cut -d/ -f1
}
preferred_home() {
    dumpsys package 2>/dev/null | tr -d '\r' \
        | sed -n '/Preferred Activities User 0:/,/^[[:space:]]*$/p' \
        | sed -n '/android\.intent\.action\.MAIN:/,/^[[:space:]]*$/p' \
        | grep -oE '[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)+/[a-zA-Z0-9_.$]+' \
        | head -n 1 | cut -d/ -f1
}
ime_pkgs() {
    ime list -s 2>/dev/null | tr -d '\r' | cut -d/ -f1 | sort -u
}
is_ime_pkg() { ime_pkgs | grep -qx "$1"; }

HOME_PKG=$(home_pkg)
IME_PKG=$(settings get secure default_input_method 2>/dev/null | tr -d '\r' | cut -d/ -f1)
IME_LIST=$(ime_pkgs | tr '\n' ' ')
# Snapshot for the last-resort restore in step 12.
SAVED_HOME="$HOME_PKG"
SAVED_IMES="$IME_LIST"
log "home: ${HOME_PKG:-none} | ime: ${IME_PKG:-none} (${IME_LIST:-none})"

# Full jio-fixes debloat list, applied from the ramdisk as well, so a factory
# reset lands debloated even when the module below cannot be (re)installed.
# Keep in sync with magisk-module/service.sh §9 and DISABLE_PKGS in the menu.
#
# NOT in this list on purpose: the stock launcher and the stock keyboard.
# They are only retired by swap_home_if_ready / swap_ime_if_ready below, after
# the replacement (ATV Launcher / Gboard) is installed AND verified active.
# On a box that has no Wi-Fi yet nothing can install, so the stock Home and
# keyboard MUST survive - otherwise the box boots to a black screen with no
# way to type a Wi-Fi password.
DISABLE_PKGS="
    com.android.app.jio.voiceassist com.jiostb.inactivitytimer
    com.google.android.tungsten.setupwraith com.droidlogic.mictoggle
    com.rjil.jiobtsetting com.rjil.jiostbsetting
    com.jio.httpupdate com.jio.usbupdate com.jio.tr069client
    com.jio.stb.rcuupdate com.jio.rcuupdate com.rjil.jio.stb.commandreceiver
    com.jio.stb.jioservice com.jio.store com.jio.yt com.jio.controlcentre
    com.jio.product.exploremyremote com.jio.jiosmartsecurityserver
    com.jio.stbwidget com.jio.stb.tifextn com.jio.dialserver com.jio.stb.catv
    com.jiostb.fti com.media.jio.sso.stb com.omni.sci com.omni.simplesetup
    com.omni.touchclient com.reverie.swalekh.abctv com.rjl.mobileremote.receiver
    com.netflix.partnertoken com.android.talkback com.jio.screensaver
    com.jio.stb.hotellauncher com.jio.appoptimizer com.jio.backgroundscheduler
    com.jio.smartmemorymanager com.jio.systemstats
    com.jio.bioscopecontentservice com.jio.adc.aka com.jio.adc.embedded
    com.jio.stb.remotediagnose com.jio.stbadservice com.rjil.podlogservice
    com.aksys.jiogamepad com.teamviewer.quicksupport.addon.jio_stb
    com.google.android.feedback
    com.google.android.syncadapters.calendar com.android.providers.calendar
    com.android.music com.google.android.marvin.talkback
    com.google.android.backdrop com.android.musicfx
    com.android.bluetoothmidiservice com.android.dynsystem
    com.android.companiondevicemanager com.android.sharedstoragebackup
    com.android.backupconfirm com.android.wallpaperbackup com.android.htmlviewer
    com.android.deskclock com.android.gallery3d com.jio.universalsetup"

probe_home_ime() {
    HOME_PKG=$(home_pkg)
    IME_LIST=$(ime_pkgs | tr '\n' ' ')
    IME_PKG=$(settings get secure default_input_method 2>/dev/null | tr -d '\r' | cut -d/ -f1)
}
ime_count() { printf '%s\n' "$IME_LIST" | tr ' ' '\n' | grep -c .; }
probe_home_ime

# Packages that are the box's only way to reach a Wi-Fi/Ethernet setup UI. They
# stay enabled until the box actually has a default route, otherwise a first
# boot on an unconfigured box has no way to get online.
NO_NET_PKGS="com.google.android.tungsten.setupwraith com.jio.universalsetup com.jiostb.fti com.omni.simplesetup"
NET_UP=0
case "$(ip route 2>/dev/null)" in
    *default*) NET_UP=1 ;;
esac
[ "$NET_UP" -eq 0 ] && log "no default route yet - keeping the setup/Wi-Fi apps enabled"

CHANGED=""
SKIPPED=""
for pkg in $DISABLE_PKGS; do
    pkg_in "$pkg" || continue
    pkg_disabled "$pkg" && continue
    # Belt and braces: whatever the list says, never remove the Home the box is
    # using or its only/default keyboard.
    if [ "$pkg" = "$HOME_PKG" ]; then
        SKIPPED="$SKIPPED $pkg(home)"
        continue
    fi
    if printf '%s\n' "$IME_LIST" | tr ' ' '\n' | grep -qx "$pkg"; then
        if [ "$pkg" = "$IME_PKG" ] || [ "$(ime_count)" -le 1 ]; then
            SKIPPED="$SKIPPED $pkg(ime)"
            continue
        fi
    fi
    if [ "$NET_UP" -eq 0 ]; then
        case " $NO_NET_PKGS " in
            *" $pkg "*) SKIPPED="$SKIPPED $pkg(setup)"; continue ;;
        esac
    fi
    if pm disable-user --user 0 "$pkg" >> "$LOG" 2>&1; then
        CHANGED="$CHANGED $pkg"
    fi
done
[ -n "$CHANGED" ] && log "debloat disabled:$CHANGED"
[ -n "$SKIPPED" ] && log "debloat kept (in use):$SKIPPED"

# A debloat run must never end without a Home or a keyboard. If it did, undo
# the whole batch instead of leaving a box that boots to nothing.
probe_home_ime
if [ -z "$HOME_PKG" ] || [ "$(ime_count)" -eq 0 ]; then
    log "WARN: Home='${HOME_PKG:-none}' ime='${IME_LIST:-none}' after debloat - rolling the batch back"
    for pkg in $CHANGED; do run pm enable --user 0 "$pkg"; done
    CHANGED=""
    probe_home_ime
    log "rollback done: Home='${HOME_PKG:-none}' ime='${IME_LIST:-none}'"
fi

# --- 6a. retire the stock launcher/keyboard only once the swap is verified --
ATV=ca.dstudio.atvlauncher.pro
ATV_HOME="$ATV/ca.dstudio.atvlauncher.screens.launcher.LauncherActivity"
GB=com.google.android.inputmethod.latin
GB_IME="$GB/com.google.android.inputmethod.latin.LatinIME"
STOCK_LAUNCHERS="com.iwedia.ui.rjio.launcher.reliance com.jio.stb.launcher com.jio.launcher"

swap_home_if_ready() {
    wait_pkg "$ATV" 5 || { log "home: ATV Launcher not installed - stock Home kept"; return 1; }
    run pm enable --user 0 "$ATV"
    run cmd package set-home-activity --user 0 "$ATV_HOME"
    # The preferred-activity write is not visible to dumpsys immediately, so
    # re-check for a few seconds before deciding the platform rejected ATV.
    i=0
    while :; do
        cur=$(home_pkg)
        [ "$cur" = "$ATV" ] && break
        i=$((i + 1))
        if [ "$i" -ge 5 ]; then
            log "home: Home resolves to '${cur:-nothing}' - stock launcher kept"
            return 1
        fi
        sleep 2
    done
    for pkg in $STOCK_LAUNCHERS; do
        pkg_in "$pkg" || continue
        pkg_disabled "$pkg" && continue
        pm disable-user --user 0 "$pkg" >> "$LOG" 2>&1 \
            && log "home: retired stock launcher $pkg (ATV Launcher is Home)"
    done
}

swap_ime_if_ready() {
    wait_pkg "$GB" 3 || { log "ime: Gboard not installed - stock keyboard kept"; return 1; }
    run ime enable "$GB_IME"
    run ime set "$GB_IME"
    run settings put secure show_ime_with_hard_keyboard 1
    i=0
    while :; do
        cur=$(settings get secure default_input_method 2>/dev/null | tr -d '\r')
        case "$cur" in
            "$GB"/*) break ;;
        esac
        i=$((i + 1))
        if [ "$i" -ge 5 ]; then
            log "ime: default is '${cur:-none}' - stock keyboard kept"
            return 1
        fi
        run ime set "$GB_IME"
        sleep 2
    done
    RETIRED=""
    for pkg in $(ime_pkgs); do
        [ "$pkg" = "$GB" ] && continue
        pm disable-user --user 0 "$pkg" >> "$LOG" 2>&1 \
            && { RETIRED="$RETIRED $pkg"; log "ime: retired stock keyboard $pkg (Gboard is default)"; }
    done
    probe_home_ime
    if [ "$(ime_count)" -eq 0 ]; then
        log "WARN: no IME left after retiring the stock keyboard - restoring it"
        for pkg in $RETIRED; do run pm enable --user 0 "$pkg"; done
        probe_home_ime
    fi
}

swap_home_if_ready
swap_ime_if_ready

# Use Android's automatic Private DNS mode. A forced provider hostname can fail
# Android's validation on networks that block DoT while normal app traffic still
# works, producing the misleading "Private DNS server cannot be accessed" state.
run settings put global private_dns_mode opportunistic
run settings delete global private_dns_specifier

# --- 6b. restore /data/adb/magisk so `magisk --install-module` works --------
# Magisk installs its CLI support files into /data/adb/magisk when the app
# first runs. A factory reset wipes that, and `magisk --install-module` then
# aborts with "Incomplete Magisk install" (it requires /data/adb/magisk,
# util_functions.sh and an executable busybox there) - which is why a wiped box
# used to end up with no jio-fixes module, no MGM and no full debloat.
# The bake script embeds the matching binaries/scripts under
# overlay.d/sbin/magisk-env, so seed whatever is missing. Idempotent.
ENVDIR="$D/magisk-env"
if [ -d "$ENVDIR" ]; then
    mkdir -p /data/adb/magisk 2>/dev/null
    SEEDED=""
    for f in "$ENVDIR"/*; do
        [ -f "$f" ] || continue
        n=$(basename "$f")
        [ -f "/data/adb/magisk/$n" ] && continue
        cp -f "$f" "/data/adb/magisk/$n" 2>/dev/null && SEEDED="$SEEDED $n"
    done
    [ -f /data/adb/magisk/magisk ] || cp -f "$D/magisk" /data/adb/magisk/magisk 2>/dev/null
    chmod 0755 /data/adb/magisk/magisk /data/adb/magisk/magiskinit \
        /data/adb/magisk/magiskboot /data/adb/magisk/magiskpolicy \
        /data/adb/magisk/busybox /data/adb/magisk/init-ld 2>/dev/null
    chmod 0755 /data/adb/magisk/*.sh 2>/dev/null
    chmod 0644 /data/adb/magisk/main.jar 2>/dev/null
    [ -n "$SEEDED" ] && log "seeded /data/adb/magisk:$SEEDED"
elif [ ! -f /data/adb/magisk/util_functions.sh ]; then
    log "WARN: no magisk-env in payload; module installs will fail (Incomplete Magisk install)"
fi

# --- 7. install/refresh jio-fixes from the baked module --------------------
# The module zip is baked into the ramdisk (overlay.d/sbin/jio-fixes-slim.zip),
# so no download is needed. `magisk --install-module` runs customize.sh
# (Widevine/Cast patch, MGM fixer, perms) exactly like the Magisk app does.
# Installed when missing OR when the baked build is a different versionCode, so
# the baked module is always the one on the box. The marker still keeps a
# deliberate uninstall uninstalled for this /data lifetime.
MODZIP="$D/jio-fixes-slim.zip"
mod_prop_field() { # mod_prop_field <file> <key>
    sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1 | tr -d '\r'
}
if [ -f "$MODZIP" ] && [ ! -f "$MARK/.payload_jio_fixes_done" ]; then
    inst_vc=$(mod_prop_field /data/adb/modules/jio-fixes/module.prop versionCode)
    baked_vc=""
    baked_vc=$(unzip_bin -p "$MODZIP" module.prop 2>/dev/null \
        | sed -n 's/^versionCode=//p' | head -n 1 | tr -d '\r')
    if [ -z "$inst_vc" ] || { [ -n "$baked_vc" ] && [ "$baked_vc" != "$inst_vc" ]; }; then
        log "installing jio-fixes from payload ($MODZIP, versionCode ${baked_vc:-?} vs installed ${inst_vc:-none})"
        if [ ! -x "$MAGISK_BIN" ]; then
            log "WARN: cannot install jio-fixes; Magisk CLI is unavailable"
        elif "$MAGISK_BIN" --install-module "$MODZIP" >> "$LOG" 2>&1; then
            log "jio-fixes queued (active after next reboot)"
            touch "$MARK/.payload_jio_fixes_done" 2>/dev/null
        else
            log "WARN: magisk --install-module failed (see log above)"
        fi
    else
        touch "$MARK/.payload_jio_fixes_done" 2>/dev/null
    fi
fi

# --- 8. reinstall the Magisk app (once per /data lifetime) -----------------
APK="$D/Magisk.apk"
if [ -f "$APK" ] && [ ! -f "$MARK/.payload_magisk_apk_done" ]; then
    if ! pm list packages 2>/dev/null | grep -qx 'package:com.topjohnwu.magisk'; then
        log "installing Magisk app from payload ($APK)"
        if pm install -r -g "$APK" >> "$LOG" 2>&1; then
            log "Magisk app installed"
            touch "$MARK/.payload_magisk_apk_done" 2>/dev/null
        else
            log "WARN: pm install of Magisk.apk failed"
        fi
    else
        touch "$MARK/.payload_magisk_apk_done" 2>/dev/null
    fi
fi

# --- 8b. note: /data/adb/magisk is seeded in step 6b -------------------------

# --- 9. final adbd restart so the key is definitely loaded -----------------
setprop ctl.restart adbd

# --- 10. self-heal: fetch missing apps & Play Store picks (runs synchronously
#         so Android init does not SIGKILL the process group on exit) --------
    ASSET_BASE="https://github.com/tro6/flash-tool/releases/download/v1.0.0"
    DL_DIR=/data/local/tmp/selfheal_apks
    CURL_BIN="$D/curl"
    [ -x "$CURL_BIN" ] || CURL_BIN="$(command -v curl 2>/dev/null || true)"
    mkdir -p "$DL_DIR" 2>/dev/null

    CURL_RES=""
    resolve_host() {
        h="$1"
        ip=$(ping -c 1 -W 3 "$h" 2>/dev/null | head -n 1 | cut -d'(' -f2 | cut -d')' -f1)
        case "$ip" in
            *[0-9].*[0-9].*[0-9].*[0-9]*) CURL_RES="$CURL_RES --resolve $h:443:$ip" ;;
        esac
    }

    install_split_apks() {
        dir="$1"; label="$2"
        sid=$(pm install-create -r -g 2>>"$LOG" | sed -n 's/.*\[\([0-9]*\)\].*/\1/p')
        if [ -z "$sid" ]; then
            log "WARN: pm install-create failed for $label"
            return 1
        fi
        idx=0
        for apk in "$dir"/*.apk; do
            [ -f "$apk" ] || continue
            sz=$(wc -c < "$apk" 2>/dev/null | tr -d ' ')
            if ! pm install-write -S "$sz" "$sid" "split_${idx}.apk" "$apk" >> "$LOG" 2>&1; then
                log "WARN: pm install-write failed for $label ($apk)"
                pm install-abandon "$sid" >/dev/null 2>&1 || true
                return 1
            fi
            idx=$((idx + 1))
        done
        if [ "$idx" -eq 0 ]; then
            pm install-abandon "$sid" >/dev/null 2>&1 || true
            return 1
        fi
        pm install-commit "$sid" >> "$LOG" 2>&1 && log "self-heal installed $label"
    }

    fetch_and_install() {
        pkg="$1"; file="$2"
        if pm list packages 2>/dev/null | grep -qx "package:$pkg"; then
            return 0
        fi
        [ -n "$CURL_BIN" ] || { log "WARN: curl missing ($file)"; return 1; }
        out="$DL_DIR/$file"
        # -f: fail on HTTP errors (no HTML error page saved as an .apk)
        if ! "$CURL_BIN" -fsSLk $CURL_RES --connect-timeout 10 --max-time 300 "$ASSET_BASE/$file" -o "$out" >> "$LOG" 2>&1; then
            log "WARN: curl failed for $file"
            rm -f "$out"
            return 1
        fi
        if [ -s "$out" ]; then
            pm install -r -g "$out" >> "$LOG" 2>&1 && log "self-heal installed $pkg ($file)"
            rm -f "$out"
        fi
    }

    # Wait up to ~2 minutes for Wi-Fi/DHCP + internet. ICMP is often filtered on
    # hotspot/LAN gateways, so an HTTPS HEAD to the release host also counts.
    NET_OK=0
    w=0
    while [ "$w" -lt 24 ]; do
        if ping -c 1 -W 2 github.com >/dev/null 2>&1; then
            NET_OK=1
            break
        fi
        if [ -n "$CURL_BIN" ] && "$CURL_BIN" -fsI --connect-timeout 4 --max-time 8 https://github.com >/dev/null 2>&1; then
            NET_OK=1
            break
        fi
        w=$((w + 1))
        sleep 5
    done
    if [ "$NET_OK" -eq 1 ]; then log "self-heal: internet reachable"; else log "self-heal: still offline, will retry on next boot"; fi

    if [ "$NET_OK" -eq 1 ]; then
        resolve_host github.com
        resolve_host objects.githubusercontent.com
        resolve_host release-assets.githubusercontent.com
        resolve_host raw.githubusercontent.com

        # ATV Launcher Pro
        if fetch_and_install "ca.dstudio.atvlauncher.pro" "atv_launcher_pro.apk"; then
            pm enable --user 0 ca.dstudio.atvlauncher.pro 2>/dev/null || true
            pm grant ca.dstudio.atvlauncher.pro android.permission.READ_EXTERNAL_STORAGE 2>/dev/null || true
            pm grant ca.dstudio.atvlauncher.pro android.permission.WRITE_EXTERNAL_STORAGE 2>/dev/null || true
            appops set ca.dstudio.atvlauncher.pro MANAGE_EXTERNAL_STORAGE allow 2>/dev/null || true
            # Switch Home and retire the stock launcher only if Android actually
            # accepted ATV as Home (see swap_home_if_ready).
            swap_home_if_ready
            probe_home_ime
            if [ "$HOME_PKG" = "$ATV" ] && pkg_in com.google.android.tungsten.setupwraith; then
                pm disable-user --user 0 com.google.android.tungsten.setupwraith >/dev/null 2>&1 || true
                am force-stop com.google.android.tungsten.setupwraith >/dev/null 2>&1 || true
                am start -a android.intent.action.MAIN -c android.intent.category.HOME >/dev/null 2>&1 || true
            fi
            if [ -s "$D/backup.atvl" ] && [ ! -s /sdcard/Download/ATVLauncher/backup.atvl ]; then
                mkdir -p /sdcard/Download/ATVLauncher 2>/dev/null
                cp -f "$D/backup.atvl" /sdcard/Download/ATVLauncher/backup.atvl 2>/dev/null && log "self-heal staged backup.atvl"
            fi
        fi

        # MGM (Play Store / GApps). 165 MB, too big for the ramdisk, so the box
        # pulls it itself from the release URL with curl. A copy already staged
        # on /data/local/tmp is only a fallback for when GitHub is unreachable.
        if [ ! -f /data/adb/modules/MGM/module.prop ] && [ ! -f /data/adb/modules_update/MGM/module.prop ] && [ -x "$MAGISK_BIN" ]; then
            MGM_NAME="MGM-MindTheGapps-11.0.0-arm-ATV.zip"
            MGM_ZIP=""
            if [ -z "$MGM_ZIP" ] && [ -n "$CURL_BIN" ]; then
                MGM_ZIP="$DL_DIR/$MGM_NAME"
                log "fetching MGM ($MGM_NAME) from $ASSET_BASE"
                if ! "$CURL_BIN" -fsSLk $CURL_RES --connect-timeout 10 --max-time 900 "$ASSET_BASE/$MGM_NAME" -o "$MGM_ZIP" 2>>"$LOG"; then
                    log "WARN: MGM download failed"
                    rm -f "$MGM_ZIP"
                    MGM_ZIP=""
                fi
            fi
            if [ -n "$MGM_ZIP" ]; then
                log "installing MGM from $MGM_ZIP"
                if "$MAGISK_BIN" --install-module "$MGM_ZIP" >> "$LOG" 2>&1; then
                    log "self-heal queued MGM (active after next reboot)"
                else
                    log "WARN: magisk --install-module MGM failed (see log above)"
                fi
                case "$MGM_ZIP" in "$DL_DIR"/*) rm -f "$MGM_ZIP" ;; esac
            else
                log "WARN: no MGM zip available; Play Store will stay missing until the next online boot"
            fi
        elif [ -f /data/adb/modules/MGM/disable ]; then
            rm -f /data/adb/modules/MGM/disable
            log "self-heal re-enabled MGM"
        fi

        # Gboard (.apkm split archive)
        if ! pm list packages 2>/dev/null | grep -qx 'package:com.google.android.inputmethod.latin' && [ -n "$CURL_BIN" ]; then
            GB_APKM="$DL_DIR/com.google.android.inputmethod.latin.apkm"
            GB_DIR="$DL_DIR/gboard_apkm"
            if "$CURL_BIN" -fsSLk $CURL_RES --connect-timeout 10 --max-time 300 "$ASSET_BASE/com.google.android.inputmethod.latin.apkm" -o "$GB_APKM" 2>/dev/null; then
                rm -rf "$GB_DIR"; mkdir -p "$GB_DIR"
                if unzip_bin -oq "$GB_APKM" '*.apk' -d "$GB_DIR" 2>/dev/null; then
                    install_split_apks "$GB_DIR" "Gboard"
                else
                    log "WARN: could not unpack Gboard apkm (no unzip: busybox missing from both /data/adb/magisk and the payload)"
                fi
                rm -rf "$GB_APKM" "$GB_DIR"
            else
                log "WARN: curl failed for Gboard apkm"
                rm -f "$GB_APKM"
            fi
        fi
        if pm list packages 2>/dev/null | grep -qx 'package:com.google.android.inputmethod.latin'; then
            # Enable Gboard and retire the stock keyboard only when Gboard really
            # became the default IME (see swap_ime_if_ready).
            swap_ime_if_ready
            probe_home_ime
        fi

        # SmartTube + voice bridge
        if fetch_and_install "org.smarttube.stable" "smarttube_stable.apk"; then
            if ! dumpsys package com.google.android.youtube.tv 2>/dev/null | grep -q 'LauncherBridgeActivity'; then
                pm uninstall --user 0 com.google.android.youtube.tv >> "$LOG" 2>&1 || true
                fetch_and_install "com.google.android.youtube.tv" "ATV_SYTV_Bridge.apk"
            fi
        fi

        # Curated apps from releases. (Aurora Store is deliberately skipped: the
        # release has aurora_store.apk, but a second store conflicts with the
        # Play Store that MGM installs.)
        if fetch_and_install "io.github.urtuba.tvkeys" "tvkeys.apk"; then
            if [ ! -s /data/local/tmp/tvkeys/keys.conf ] && [ -n "$CURL_BIN" ]; then
                mkdir -p /data/local/tmp/tvkeys 2>/dev/null
                chown shell:shell /data/local/tmp/tvkeys 2>/dev/null || true
                chmod 0755 /data/local/tmp/tvkeys 2>/dev/null || true
                "$CURL_BIN" -fsSLk $CURL_RES --connect-timeout 10 --max-time 30 \
                    "$ASSET_BASE/keys.conf" \
                    -o /data/local/tmp/tvkeys/keys.conf 2>/dev/null && \
                    chown shell:shell /data/local/tmp/tvkeys/keys.conf 2>/dev/null && \
                    chmod 0644 /data/local/tmp/tvkeys/keys.conf 2>/dev/null && \
                    log "self-heal fetched keys.conf"
            fi
        fi
        fetch_and_install "com.tcl.browser" "browsehere.apk" || true
        fetch_and_install "com.nuvio.app" "nuvio_tv.apk" || true
        fetch_and_install "me.zhanghai.android.files" "MaterialFiles-v1.7.5.apk" || true

        # Katniss (Google App for TV, .apkm split archive)
        if ! pm list packages 2>/dev/null | grep -qx 'package:com.google.android.katniss' && [ -n "$CURL_BIN" ]; then
            KT_APKM="$DL_DIR/com.google.android.katniss.apkm"
            KT_DIR="$DL_DIR/katniss_apkm"
            if "$CURL_BIN" -fsSLk $CURL_RES --connect-timeout 10 --max-time 300 "$ASSET_BASE/com.google.android.katniss.apkm" -o "$KT_APKM" 2>/dev/null; then
                rm -rf "$KT_DIR"; mkdir -p "$KT_DIR"
                if unzip_bin -oq "$KT_APKM" '*.apk' -d "$KT_DIR" 2>/dev/null; then
                    install_split_apks "$KT_DIR" "Katniss"
                else
                    log "WARN: could not unpack Katniss apkm (no unzip: busybox missing from both /data/adb/magisk and the payload)"
                fi
                rm -rf "$KT_APKM" "$KT_DIR"
            else
                log "WARN: curl failed for Katniss apkm"
                rm -f "$KT_APKM"
            fi
        fi

        # Play Store picks: open each missing app and wait until installed (up to 120s)
        if pm list packages 2>/dev/null | grep -qx 'package:com.android.vending' && \
           dumpsys account 2>/dev/null | grep -q 'type=com.google'; then
            for ps_pkg in com.spotify.tv.android com.amazon.amazonvideo.livingroom com.netflix.ninja com.neilturner.aerialviews; do
                if ! pm list packages 2>/dev/null | grep -qx "package:$ps_pkg"; then
                    am start -a android.intent.action.VIEW -d "market://details?id=$ps_pkg" >/dev/null 2>&1 || true
                    log "self-heal opened Play Store for $ps_pkg"
                    w=0
                    while [ "$w" -lt 24 ]; do
                        sleep 5
                        pm list packages 2>/dev/null | grep -qx "package:$ps_pkg" && break
                        w=$((w + 1))
                    done
                fi
            done
        fi

        # Aerial Views screensaver + 10-minute timeout
        if pm list packages 2>/dev/null | grep -qx 'package:com.neilturner.aerialviews'; then
            settings put secure screensaver_enabled 1 2>/dev/null || true
            settings put secure screensaver_components com.neilturner.aerialviews/.DreamActivity 2>/dev/null || true
            settings put system screen_off_timeout 600000 2>/dev/null || true
        fi
    else
        log "self-heal: offline, will retry on next boot"
    fi

# --- 11. last line of defence: the box must have a Home and a keyboard -------
# Whatever happened above, leave the box usable. This is what keeps a Wi-Fi-less
# first boot (nothing installed yet) from ending on a black screen.
probe_home_ime
if [ -z "$HOME_PKG" ]; then
    log "WARN: no Home resolved (last was '${SAVED_HOME:-none}') - re-enabling launchers"
    for pkg in $SAVED_HOME $STOCK_LAUNCHERS $ATV; do
        pkg_in "$pkg" && run pm enable --user 0 "$pkg"
    done
fi
if [ "$(ime_count)" -eq 0 ]; then
    log "WARN: no IME enabled (last was '${SAVED_IMES:-none}') - re-enabling keyboards"
    for pkg in $SAVED_IMES $IME_PKG; do
        pkg_in "$pkg" && run pm enable --user 0 "$pkg"
    done
fi
probe_home_ime
log "final: Home='${HOME_PKG:-none}' ime='${IME_LIST:-none}'"

log "=== boot payload done ==="
