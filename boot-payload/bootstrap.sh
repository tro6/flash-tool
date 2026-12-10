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
MAGISKTMP=$(magisk --path 2>/dev/null || true)
[ -n "$MAGISKTMP" ] || MAGISKTMP=$(dirname "$0")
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
run magisk --sqlite "INSERT OR REPLACE INTO policies (uid, policy, until, logging, notification) VALUES ($SHELL_UID, 2, 0, 1, 0)"

# --- 6. skip the setup wizard / provisioning gate ---------------------------
run settings put secure user_setup_complete 1
run settings put global device_provisioned 1

# --- 7. reinstall jio-fixes (once per /data lifetime) ----------------------
# `magisk --install-module` runs customize.sh (Widevine/Cast patch, MGM fixer,
# perms) the same way the Magisk app does. Marker lives in /data/adb, so a
# factory reset re-arms it, while a deliberate uninstall stays uninstalled.
MODZIP="$D/jio-fixes-slim.zip"
if [ -f "$MODZIP" ] && [ ! -f "$MARK/.payload_jio_fixes_done" ]; then
    if [ ! -f /data/adb/modules/jio-fixes/module.prop ]; then
        log "installing jio-fixes from payload ($MODZIP)"
        if magisk --install-module "$MODZIP" >> "$LOG" 2>&1; then
            log "jio-fixes queued (active after next reboot)"
        else
            log "WARN: magisk --install-module failed"
        fi
    fi
    touch "$MARK/.payload_jio_fixes_done" 2>/dev/null
fi

# --- 8. reinstall the Magisk app (once per /data lifetime) -----------------
APK="$D/Magisk.apk"
if [ -f "$APK" ] && [ ! -f "$MARK/.payload_magisk_apk_done" ]; then
    if ! pm list packages 2>/dev/null | grep -qx 'package:com.topjohnwu.magisk'; then
        log "installing Magisk app from payload ($APK)"
        if pm install -r -g "$APK" >> "$LOG" 2>&1; then
            log "Magisk app installed"
        else
            log "WARN: pm install of Magisk.apk failed"
        fi
    fi
    touch "$MARK/.payload_magisk_apk_done" 2>/dev/null
fi

# --- 9. final adbd restart so the key is definitely loaded -----------------
setprop ctl.restart adbd
log "=== boot payload done ==="
