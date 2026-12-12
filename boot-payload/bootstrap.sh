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

# --- 6. skip the setup wizard / provisioning gate ---------------------------
run settings put secure user_setup_complete 1
run settings put global device_provisioned 1
run settings put secure tv_user_setup_complete 1

# Keep the factory setup wizard and Jio Home from reclaiming the Home intent
# after the first reset-survival boot. ATV is restored by F after a wipe; until
# then leave the stock Home package available so setup can still recover.
run pm disable-user --user 0 com.google.android.tungsten.setupwraith
for pkg in \
    com.jio.httpupdate com.jio.usbupdate com.jio.tr069client \
    com.rjil.jio.stb.commandreceiver com.jio.universalsetup \
    com.jio.yt com.android.deskclock com.android.gallery3d; do
    pm disable-user --user 0 "$pkg" >> "$LOG" 2>&1 || true
done
if pm list packages 2>/dev/null | grep -qx 'package:ca.dstudio.atvlauncher.pro'; then
    run pm enable --user 0 ca.dstudio.atvlauncher.pro
    run cmd package set-home-activity --user 0 ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.screens.launcher.LauncherActivity
    run pm disable-user --user 0 com.iwedia.ui.rjio.launcher.reliance
    run am force-stop com.iwedia.ui.rjio.launcher.reliance
fi

# Use Android's automatic Private DNS mode. A forced provider hostname can fail
# Android's validation on networks that block DoT while normal app traffic still
# works, producing the misleading "Private DNS server cannot be accessed" state.
run settings put global private_dns_mode opportunistic
run settings delete global private_dns_specifier

# --- 7. reinstall jio-fixes (once per /data lifetime) ----------------------
# `magisk --install-module` runs customize.sh (Widevine/Cast patch, MGM fixer,
# perms) the same way the Magisk app does. Marker lives in /data/adb, so a
# factory reset re-arms it, while a deliberate uninstall stays uninstalled.
MODZIP="$D/jio-fixes-slim.zip"
if [ -f "$MODZIP" ] && [ ! -f "$MARK/.payload_jio_fixes_done" ]; then
    if [ ! -f /data/adb/modules/jio-fixes/module.prop ]; then
        log "installing jio-fixes from payload ($MODZIP)"
        if [ ! -x "$MAGISK_BIN" ]; then
            log "WARN: cannot install jio-fixes; Magisk CLI is unavailable"
        elif "$MAGISK_BIN" --install-module "$MODZIP" >> "$LOG" 2>&1; then
            log "jio-fixes queued (active after next reboot)"
            touch "$MARK/.payload_jio_fixes_done" 2>/dev/null
        else
            log "WARN: magisk --install-module failed"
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

# --- 8b. seed /data/adb/magisk/util_functions.sh so Magisk doesn't nag -------
if [ -f "$APK" ] && [ ! -f /data/adb/magisk/util_functions.sh ]; then
    mkdir -p /data/adb/magisk 2>/dev/null
    if toybox unzip -ojq "$APK" 'assets/*' -d /data/adb/magisk/ 2>/dev/null || unzip -ojq "$APK" 'assets/*' -d /data/adb/magisk/ 2>/dev/null; then
        chmod 0755 /data/adb/magisk/*.sh 2>/dev/null
        log "seeded /data/adb/magisk/ from Magisk.apk"
    fi
fi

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
        if ! "$CURL_BIN" -fsSLk $CURL_RES --connect-timeout 10 --max-time 120 "$ASSET_BASE/$file" -o "$out" >> "$LOG" 2>&1; then
            log "WARN: curl failed for $file"
            rm -f "$out"
            return 1
        fi
        if [ -s "$out" ]; then
            pm install -r -g "$out" >> "$LOG" 2>&1 && log "self-heal installed $pkg ($file)"
            rm -f "$out"
        fi
    }

    # Disable Jio YouTube bloat + Clock & Gallery (works offline too)
    pm disable-user --user 0 com.jio.yt >> "$LOG" 2>&1 || true
    pm disable-user --user 0 com.android.deskclock >> "$LOG" 2>&1 || true
    pm disable-user --user 0 com.android.gallery3d >> "$LOG" 2>&1 || true

    # Wait up to 30s for Wi-Fi/internet; if offline, exit silently so next boot retries
    NET_OK=0
    w=0
    while [ "$w" -lt 10 ]; do
        if ping -c 1 -W 3 github.com >/dev/null 2>&1; then
            NET_OK=1
            break
        fi
        w=$((w + 1))
        sleep 3
    done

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
            cmd package set-home-activity --user 0 ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.screens.launcher.LauncherActivity 2>/dev/null || true
            pm disable-user --user 0 com.iwedia.ui.rjio.launcher.reliance 2>/dev/null || true
            am force-stop com.iwedia.ui.rjio.launcher.reliance 2>/dev/null || true
            if [ -s "$D/backup.atvl" ] && [ ! -s /sdcard/Download/ATVLauncher/backup.atvl ]; then
                mkdir -p /sdcard/Download/ATVLauncher 2>/dev/null
                cp -f "$D/backup.atvl" /sdcard/Download/ATVLauncher/backup.atvl 2>/dev/null && log "self-heal staged backup.atvl"
            fi
        fi

        # MGM (Play Store / GApps)
        if [ ! -f /data/adb/modules/MGM/module.prop ] && [ ! -f /data/adb/modules_update/MGM/module.prop ] && [ -x "$MAGISK_BIN" ] && [ -n "$CURL_BIN" ]; then
            MGM_ZIP="$DL_DIR/MGM-MindTheGapps-11.0.0-arm-ATV.zip"
            if "$CURL_BIN" -fsSLk $CURL_RES --connect-timeout 10 --max-time 300 "$ASSET_BASE/MGM-MindTheGapps-11.0.0-arm-ATV.zip" -o "$MGM_ZIP" 2>/dev/null; then
                "$MAGISK_BIN" --install-module "$MGM_ZIP" >> "$LOG" 2>&1 && log "self-heal queued MGM (active after next reboot)"
                rm -f "$MGM_ZIP"
            else
                rm -f "$MGM_ZIP"
            fi
        elif [ -f /data/adb/modules/MGM/disable ]; then
            rm -f /data/adb/modules/MGM/disable
            log "self-heal re-enabled MGM"
        fi

        # Gboard (.apkm split archive)
        if ! pm list packages 2>/dev/null | grep -qx 'package:com.google.android.inputmethod.latin' && [ -n "$CURL_BIN" ]; then
            GB_APKM="$DL_DIR/com.google.android.inputmethod.latin.apkm"
            GB_DIR="$DL_DIR/gboard_apkm"
            if "$CURL_BIN" -fsSLk $CURL_RES --connect-timeout 10 --max-time 120 "$ASSET_BASE/com.google.android.inputmethod.latin.apkm" -o "$GB_APKM" 2>/dev/null; then
                rm -rf "$GB_DIR"; mkdir -p "$GB_DIR"
                if toybox unzip -oq "$GB_APKM" '*.apk' -d "$GB_DIR" 2>/dev/null || unzip -oq "$GB_APKM" '*.apk' -d "$GB_DIR" 2>/dev/null; then
                    install_split_apks "$GB_DIR" "Gboard"
                fi
                rm -rf "$GB_APKM" "$GB_DIR"
            else
                rm -f "$GB_APKM"
            fi
        fi
        if pm list packages 2>/dev/null | grep -qx 'package:com.google.android.inputmethod.latin'; then
            ime enable com.google.android.inputmethod.latin/com.google.android.inputmethod.latin.LatinIME 2>/dev/null || true
            ime set com.google.android.inputmethod.latin/com.google.android.inputmethod.latin.LatinIME 2>/dev/null || true
            settings put secure show_ime_with_hard_keyboard 1 2>/dev/null || true
        fi

        # SmartTube + voice bridge
        if fetch_and_install "org.smarttube.stable" "smarttube_stable.apk"; then
            if ! dumpsys package com.google.android.youtube.tv 2>/dev/null | grep -q 'LauncherBridgeActivity'; then
                pm uninstall --user 0 com.google.android.youtube.tv >> "$LOG" 2>&1 || true
                fetch_and_install "com.google.android.youtube.tv" "ATV_SYTV_Bridge.apk"
            fi
        fi

        # Curated apps from releases (no Aurora Store so Play Store doesn't conflict)
        if fetch_and_install "io.github.urtuba.tvkeys" "tvkeys.apk"; then
            if [ ! -s /data/local/tmp/tvkeys/keys.conf ] && [ -n "$CURL_BIN" ]; then
                mkdir -p /data/local/tmp/tvkeys 2>/dev/null
                chown shell:shell /data/local/tmp/tvkeys 2>/dev/null || true
                chmod 0755 /data/local/tmp/tvkeys 2>/dev/null || true
                "$CURL_BIN" -fsSLk $CURL_RES --connect-timeout 10 --max-time 30 \
                    "https://raw.githubusercontent.com/tro6/flash-tool/refs/heads/main/keys.conf" \
                    -o /data/local/tmp/tvkeys/keys.conf 2>/dev/null && \
                    chown shell:shell /data/local/tmp/tvkeys/keys.conf 2>/dev/null && \
                    chmod 0644 /data/local/tmp/tvkeys/keys.conf 2>/dev/null && \
                    log "self-heal fetched keys.conf"
            fi
        fi
        fetch_and_install "com.tcl.browser" "browsehere.apk" || true
        fetch_and_install "com.nuvio.app" "nuvio_tv.apk" || true

        # Katniss (Google App for TV, .apkm split archive)
        if ! pm list packages 2>/dev/null | grep -qx 'package:com.google.android.katniss' && [ -n "$CURL_BIN" ]; then
            KT_APKM="$DL_DIR/com.google.android.katniss.apkm"
            KT_DIR="$DL_DIR/katniss_apkm"
            if "$CURL_BIN" -fsSLk $CURL_RES --connect-timeout 10 --max-time 120 "$ASSET_BASE/com.google.android.katniss.apkm" -o "$KT_APKM" 2>/dev/null; then
                rm -rf "$KT_DIR"; mkdir -p "$KT_DIR"
                if toybox unzip -oq "$KT_APKM" '*.apk' -d "$KT_DIR" 2>/dev/null || unzip -oq "$KT_APKM" '*.apk' -d "$KT_DIR" 2>/dev/null; then
                    install_split_apks "$KT_DIR" "Katniss"
                fi
                rm -rf "$KT_APKM" "$KT_DIR"
            else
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

log "=== boot payload done ==="
