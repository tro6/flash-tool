#!/usr/bin/env bash
# Recover an already-unlocked, Magisk-patched JMSB200A after a data wipe.
# This intentionally does not unlock, flash boot, change U-Boot, or run Step 1-6.
set -uo pipefail

# Git Bash/MSYS rewrites Android absolute paths (for example /data/...) to
# paths under the Git installation unless this is disabled before adb starts.
case "$(uname -s 2>/dev/null)" in
  MINGW*|MSYS*|CYGWIN*) export MSYS_NO_PATHCONV=1 ;;
esac

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS="$ROOT/tools"
TARGET=""
ADB="${ADB:-}"
LOG=""

usage() {
  cat <<'EOF'
JMSB200A factory-reset recovery (already unlocked + patched boot)

Usage: recover_after_factory_reset.sh [--ip BOX_IP] [--adb ADB_PATH]

Connects to the reset box over ADB, restores reset-lost configuration, and
optionally reinstalls MGM, the SmartTube voice bridge, and user apps. It does
not run the unlock steps, flash boot, change U-Boot/SELinux, or redo Step 1-6.
If the X payload is present, ADB/root/module setup should already be restored.
EOF
}

say() { printf '%s\n' "$*"; [ -n "$LOG" ] && printf '%s\n' "$*" >>"$LOG"; }
fail() { say "ERROR: $*" >&2; exit 1; }
ask_yes() {
  local answer
  read -r -p "$1 [y/N] " answer || return 1
  [[ "$answer" == y || "$answer" == Y || "$answer" == yes || "$answer" == YES ]]
}

while [ $# -gt 0 ]; do
  case "$1" in
    --ip) [ $# -ge 2 ] || fail "--ip needs a value"; TARGET="$2"; shift 2 ;;
    --adb) [ $# -ge 2 ] || fail "--adb needs a path"; ADB="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) fail "Unknown option: $1" ;;
  esac
done

if [ -z "$ADB" ]; then
  for candidate in "$TOOLS/platform-tools/adb.exe" "$TOOLS/platform-tools/adb" \
                   "$TOOLS/adb.exe" "$TOOLS/adb"; do
    if [ -x "$candidate" ] || [ -f "$candidate" ]; then ADB="$candidate"; break; fi
  done
fi
[ -n "$ADB" ] || ADB="$(command -v adb 2>/dev/null || true)"
[ -n "$ADB" ] || fail "adb not found; install platform-tools, place it in tools/, or pass --adb."

if [ -n "$TARGET" ] && [[ "$TARGET" != *:* ]]; then TARGET="$TARGET:5555"; fi
if [ -z "$TARGET" ] && [ -f "$HOME/.jio_stb_menu_target" ]; then
  TARGET="$(head -n 1 "$HOME/.jio_stb_menu_target" | tr -d '\r\n')"
fi

if [ -n "$TARGET" ]; then
  MSYS_NO_PATHCONV=1 "$ADB" connect "$TARGET" >/dev/null 2>&1 || true
  adb_t() { MSYS_NO_PATHCONV=1 "$ADB" -s "$TARGET" "$@" </dev/null; }
else
  adb_t() { MSYS_NO_PATHCONV=1 "$ADB" "$@" </dev/null; }
fi

ROOT_METHOD=""
MAGISK_CLI=""
detect_root_method() {
  local result candidate
  for result in "su -M -c id" "su -c id"; do
    if [[ "$result" == "su -M -c id" ]]; then
      ROOT_ID="$(adb_t shell su -M -c id 2>&1 | tr -d '\r')"
      if [[ "$ROOT_ID" == *"uid=0"* ]]; then ROOT_METHOD=su; return 0; fi
    else
      ROOT_ID="$(adb_t shell su -c id 2>&1 | tr -d '\r')"
      if [[ "$ROOT_ID" == *"uid=0"* ]]; then ROOT_METHOD=su_plain; return 0; fi
    fi
  done
  for candidate in /debug_ramdisk/magisk /data/adb/magisk/magisk /sbin/magisk; do
    if adb_t shell "[ -x $candidate ]" >/dev/null 2>&1; then
      ROOT_ID="$(adb_t shell "$candidate" su -M -c id 2>&1 | tr -d '\r')"
      if [[ "$ROOT_ID" == *"uid=0"* ]]; then MAGISK_CLI="$candidate"; ROOT_METHOD=magisk; return 0; fi
    fi
  done
  return 1
}

adb_root() {
  local command="$1"
  case "$ROOT_METHOD" in
    su) adb_t shell su -M -c "$command" ;;
    su_plain) adb_t shell su -c "$command" ;;
    magisk) adb_t shell "$MAGISK_CLI" su -M -c "$command" ;;
    *) return 1 ;;
  esac
}

ensure_full_jio_fixes_zip() {
  local module_src="$ROOT/magisk-module" zip_path="$TOOLS/jio-fixes.zip" rebuild=0
  if [ ! -s "$zip_path" ]; then
    rebuild=1
  elif find "$module_src" -type f -newer "$zip_path" -print -quit 2>/dev/null | grep -q .; then
    rebuild=1
  fi
  if [ "$rebuild" -eq 1 ]; then
    say "Building current full jio-fixes package (includes the custom boot animation and splash asset)..." >&2
    mkdir -p "$TOOLS"
    rm -f "$zip_path"
    if command -v zip >/dev/null 2>&1; then
      (cd "$module_src" && zip -qr "$(cygpath -u "$zip_path" 2>/dev/null || printf '%s' "$zip_path")" .) || return 1
    elif command -v python3 >/dev/null 2>&1 || command -v python >/dev/null 2>&1; then
      local py
      py="$(command -v python3 2>/dev/null || command -v python)"
      local module_src_native zip_path_native
      module_src_native="$module_src"; zip_path_native="$zip_path"
      if command -v cygpath >/dev/null 2>&1; then
        module_src_native="$(cygpath -w "$module_src")"
        zip_path_native="$(cygpath -w "$zip_path")"
      fi
      "$py" - "$module_src_native" "$zip_path_native" <<'PY'
import os, sys, zipfile
src, output = sys.argv[1:]
os.makedirs(os.path.dirname(os.path.abspath(output)), exist_ok=True)
with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as z:
    for root, _, files in os.walk(src):
        for name in files:
            path = os.path.join(root, name)
            rel = os.path.relpath(path, src).replace("\\", "/")
            info = zipfile.ZipInfo.from_file(path, rel)
            info.external_attr = (0o100755 if name.endswith((".sh", "update-binary")) else 0o100644) << 16
            with open(path, "rb") as fh:
                z.writestr(info, fh.read(), zipfile.ZIP_DEFLATED)
PY
    else
      say "No zip or Python tool is available to build jio-fixes.zip." >&2
      return 1
    fi
  fi
  [ -s "$zip_path" ] || return 1
  printf '%s' "$zip_path"
}

reconnect_target() {
  local i
  if [ -n "$TARGET" ]; then
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
      MSYS_NO_PATHCONV=1 "$ADB" connect "$TARGET" >/dev/null 2>&1 || true
      adb_t shell true >/dev/null 2>&1 && return 0
      sleep 2
    done
  fi
  return 1
}

# adb.exe needs a Windows path for local files under Git Bash, while its remote
# Android destination must stay POSIX. Convert only the local source argument.
adb_push() { # local_file remote_android_path
  local src="$1" dst="$2" attempt rc=1
  if command -v cygpath >/dev/null 2>&1; then src="$(cygpath -w "$src")"; fi
  for attempt in 1 2 3; do
    if adb_t push "$src" "$dst"; then return 0; else rc=$?; fi
    reconnect_target || true
    sleep 2
  done
  return "$rc"
}

if ! adb_t shell true >/dev/null 2>&1; then
  say "No ADB at the remembered target ${TARGET:-<default>}; checking common reset-network addresses..."
  for candidate in 192.168.10.100:5555 192.168.10.1:5555; do
    MSYS_NO_PATHCONV=1 "$ADB" connect "$candidate" >/dev/null 2>&1 || true
    if MSYS_NO_PATHCONV=1 "$ADB" -s "$candidate" shell true >/dev/null 2>&1; then
      TARGET="$candidate"
      break
    fi
  done
  if ! adb_t shell true >/dev/null 2>&1; then
    SCANNER="$ROOT/scripts/scan_adb.py"
    PYTHON="$(command -v python3 2>/dev/null || command -v python 2>/dev/null || true)"
    if [ -n "$PYTHON" ] && [ -f "$SCANNER" ]; then
      SCAN_OUT="$ROOT/logs/recovery_scan_$(date +%Y%m%d_%H%M%S).txt"
      mkdir -p "$ROOT/logs" 2>/dev/null || true
      "$PYTHON" "$SCANNER" >"$SCAN_OUT" 2>/dev/null || true
      while IFS= read -r candidate; do
        [ -n "$candidate" ] || continue
        MSYS_NO_PATHCONV=1 "$ADB" connect "$candidate" >/dev/null 2>&1 || true
        if MSYS_NO_PATHCONV=1 "$ADB" -s "$candidate" shell true >/dev/null 2>&1; then
          TARGET="$candidate"
          break
        fi
      done <"$SCAN_OUT"
    fi
  fi
  if [ -n "$TARGET" ]; then
    adb_t() { MSYS_NO_PATHCONV=1 "$ADB" -s "$TARGET" "$@" </dev/null; }
  fi
  if ! adb_t shell true >/dev/null 2>&1; then
    say "Connected ADB endpoints seen by host:"
    MSYS_NO_PATHCONV=1 "$ADB" devices -l 2>/dev/null | tee -a "$LOG"
    say "If the box is already visible, try: adb connect <BOX_IP>:5555 then rerun this recovery."
    fail "No authorized ADB found at the remembered address, direct-Ethernet default, or scanned LAN devices. Verify the X-patched slot booted and X was flashed with this PC's key (not -NoAdbKey). If no key was baked, approve this PC on the TV or use the normal ADB unlock route once."
  fi
fi

mkdir -p "$ROOT/logs" 2>/dev/null || true
LOG="$ROOT/logs/recovery_$(date +%Y%m%d_%H%M%S).log"
RUN_ID="$(date +%Y%m%d_%H%M%S)_$$"
DEVICE_MODEL="$(adb_t shell getprop ro.product.model 2>/dev/null | tr -d '\r')"
SLOT="$(adb_t shell getprop ro.boot.slot_suffix 2>/dev/null | tr -d '\r')"
STATE="$(adb_t shell getprop ro.boot.vbmeta.device_state 2>/dev/null | tr -d '\r')"
say "Checking Magisk root. If a Superuser prompt appears on the TV, allow Shell."
detect_root_method || true
case "$SLOT" in _a|_b) ;; *) fail "Unexpected active slot '$SLOT'; refusing recovery." ;; esac
[[ "$STATE" == unlocked ]] || fail "Bootloader reports '$STATE', expected unlocked. No changes made."
if [ -z "$ROOT_METHOD" ]; then
  say "su/Magisk applet result: ${ROOT_ID:-<no output>}"
  say "Magisk command/path diagnostics:"
  adb_t shell "command -v magisk; magisk -v 2>&1; magisk --path 2>&1" 2>&1 | tr -d '\r' | tee -a "$LOG"
  say "su file diagnostics:"
  adb_t shell "ls -l /system/bin/su /system/xbin/su /sbin/su /debug_ramdisk/sbin/su 2>&1" 2>&1 | tr -d '\r' | tee -a "$LOG"
  say "Magisk/payload log lines:"
  adb_t shell "grep -iE 'magisk|sqlite|su |warn|error|boot payload' /data/local/tmp/boot_payload.log 2>/dev/null | tail -n 30" 2>&1 | tr -d '\r' | tee -a "$LOG"
  fail "Magisk root is unavailable. Recovery made no changes. Check whether the X payload ran and granted ADB Shell root; if this is after a reset and the payload did not restore root, use the normal ADB unlock/root route once."
fi

say "Factory-reset recovery for ${DEVICE_MODEL:-Jio STB}, slot $SLOT, target ${TARGET:-default ADB}."
say "Bootloader unlocked and root verified. No boot image or environment writes will be performed."
say "Restoring core settings, the Jio fixes module, default launcher, and user apps..."

# The slim image payload omits the 2.5 MB boot animation and 6.2 MB U-Boot
# splash bitmap. Prefer the full, source-built module when either is missing.
FULL_JIO_ZIP=""
if ! adb_root "test -s /data/adb/modules/jio-fixes/system/media/bootanimation.zip && test ! -e /data/adb/modules/jio-fixes/disable" >/dev/null 2>&1; then
  FULL_JIO_ZIP="$(ensure_full_jio_fixes_zip || true)"
  if [ -n "$FULL_JIO_ZIP" ]; then
    say "Staging full jio-fixes module to restore the custom boot animation and U-Boot splash..."
    adb_push "$FULL_JIO_ZIP" /data/local/tmp/jio-fixes-recovery.zip >/dev/null || say "Could not stage full jio-fixes.zip; will try the baked slim module."
  else
    say "Full jio-fixes package unavailable; recovery can use the slim baked module, which omits custom boot artwork."
  fi
fi

# Runtime script safely performs operations that cannot be expressed as separate
# adb shell arguments (Magisk su command parsing on this device is quote-sensitive).
REMOTE=/data/local/tmp/jio_factory_recovery.sh
LOCAL="$ROOT/scripts/.jio_factory_recovery_runtime.sh"
cat >"$LOCAL" <<'REMOTE_SCRIPT'
#!/system/bin/sh
LOG=/data/local/tmp/jio_factory_recovery.log
RUN_ID=__RUN_ID__
: >"$LOG"
exec >>"$LOG" 2>&1
MAGISK_BIN=/debug_ramdisk/magisk
[ -x /data/adb/magisk/magisk ] && MAGISK_BIN=/data/adb/magisk/magisk
[ -x /sbin/magisk ] && MAGISK_BIN=/sbin/magisk
[ -x "$MAGISK_BIN" ] || MAGISK_BIN="$(command -v magisk 2>/dev/null || true)"
echo "=== recovery $RUN_ID $(date) ==="
run() { echo "+ $*"; "$@" || echo "WARN rc=$? $*"; }

# Reassert reset-lost basic provisioning and ADB; preserve the existing X key.
run settings put global adb_enabled 1
run settings put global development_settings_enabled 1
run settings put global device_provisioned 1
run settings put secure user_setup_complete 1
run settings put secure tv_user_setup_complete 1
# Apply the curated Jio debloat directly, independent of Magisk module install.
# Keep Bluetooth, settings providers, overlays, universal setup, and remote server.
for pkg in \
  com.jio.httpupdate com.jio.usbupdate com.jio.tr069client \
  com.jio.stb.rcuupdate com.jio.rcuupdate com.rjil.jio.stb.commandreceiver \
  com.jio.universalsetup com.android.app.jio.voiceassist \
  com.google.android.tungsten.setupwraith com.droidlogic.mictoggle \
  com.jio.product.exploremyremote com.omni.sci com.jio.jiosmartsecurityserver \
  com.omni.touchclient com.android.talkback com.netflix.partnertoken \
  com.reverie.swalekh.abctv com.omni.simplesetup com.jio.stbwidget \
  com.jio.controlcentre com.jio.stb.tifextn com.rjl.mobileremote.receiver \
  com.jio.dialserver com.jio.stb.catv com.jiostb.fti com.media.jio.sso.stb \
  com.jio.stb.jioservice com.jio.store com.jio.screensaver \
  com.jio.stb.hotellauncher com.jio.appoptimizer com.jio.backgroundscheduler \
  com.jio.smartmemorymanager com.jio.systemstats com.jio.bioscopecontentservice \
  com.jio.adc.aka com.jio.adc.embedded com.jio.stb.remotediagnose \
  com.jio.stbadservice com.rjil.podlogservice com.aksys.jiogamepad \
  com.teamviewer.quicksupport.addon.jio_stb com.jio.yt
do
  if pm list packages | grep -qx "package:$pkg"; then
    pm disable-user --user 0 "$pkg" || echo "WARN: could not disable $pkg"
    am force-stop "$pkg" 2>/dev/null || true
  fi
done
setprop service.adb.tcp.port 5555
# Do not restart adbd from this remote recovery command: that can drop the
# shell transport before the helper writes its completion marker. The baked
# init bootstrap already starts/restarts adbd during device boot.

# The baked bootstrap normally did this already; make root usable explicitly.
if [ -x "$MAGISK_BIN" ]; then
  "$MAGISK_BIN" --sqlite "INSERT OR REPLACE INTO policies (uid, policy, until, logging, notification) VALUES (2000, 2, 0, 1, 0)" || true
else
  echo "WARN: Magisk CLI not found for root-policy repair"
fi

# Directly restore module files into Magisk's module directory. The repository's
# META-INF/update-binary is only a placeholder, so `magisk --install-module`
# rejects both baked and source-built archives as incomplete.
if [ ! -f /data/adb/modules/jio-fixes/module.prop ] || [ -f /data/adb/modules/jio-fixes/disable ] || [ ! -s /data/adb/modules/jio-fixes/system/media/bootanimation.zip ]; then
  MAGISKTMP=""
  [ -x "$MAGISK_BIN" ] && MAGISKTMP=$("$MAGISK_BIN" --path 2>/dev/null || true)
  [ -n "$MAGISKTMP" ] || MAGISKTMP=/debug_ramdisk
  if [ -s /data/local/tmp/jio-fixes-recovery.zip ]; then
    ZIP=/data/local/tmp/jio-fixes-recovery.zip
  else
    ZIP="$MAGISKTMP/jio-fixes-slim.zip"
  fi
  if [ -s "$ZIP" ]; then
    echo "Unpacking jio-fixes module files from $ZIP"
    STAGE=/data/local/tmp/jio-fixes-module-stage
    rm -rf "$STAGE"
    mkdir -p "$STAGE" /data/adb/modules/jio-fixes
    if toybox unzip -oq "$ZIP" -d "$STAGE" 2>/dev/null || unzip -oq "$ZIP" -d "$STAGE" 2>/dev/null || busybox unzip -oq "$ZIP" -d "$STAGE" 2>/dev/null; then
      cp -R "$STAGE"/. /data/adb/modules/jio-fixes/
      chown -R 0:0 /data/adb/modules/jio-fixes
      chmod 0755 /data/adb/modules/jio-fixes/*.sh 2>/dev/null || true
      chmod 0644 /data/adb/modules/jio-fixes/module.prop
      if [ -f /data/adb/modules/jio-fixes/customize.sh ]; then
        MODPATH=/data/adb/modules/jio-fixes
        ui_print() { echo "$*"; }
        abort() { echo "ERROR: $*" >&2; return 1; }
        set_perm() {
          chown "$2:$3" "$1" 2>/dev/null || true
          chmod "$4" "$1" 2>/dev/null || true
        }
        set_perm_recursive() {
          chown -R "$2:$3" "$1" 2>/dev/null || true
          find "$1" -type d -exec chmod "$4" {} + 2>/dev/null || true
          find "$1" -type f -exec chmod "$5" {} + 2>/dev/null || true
        }
        . /data/adb/modules/jio-fixes/customize.sh || echo "WARN: customize.sh exited with $?"
      fi
      rm -f /data/adb/modules/jio-fixes/disable
      touch /data/adb/modules/jio-fixes/auto_mount
      rm -rf "$STAGE"
      if [ -s /data/adb/modules/jio-fixes/module.prop ]; then
        echo "MODULE_QUEUED=1"
      else
        echo "MODULE_INSTALL_FAILED=1"
      fi
    else
      echo "WARN: could not unpack jio-fixes archive"
      echo "MODULE_INSTALL_FAILED=1"
    fi
  else
    echo "MODULE_MISSING"
  fi
else
  echo "MODULE_PRESENT=1"
fi

echo "ADB_ROOT_RECOVERY_DONE:$RUN_ID" >> "$LOG"
REMOTE_SCRIPT
sed -i "s/__RUN_ID__/$RUN_ID/g" "$LOCAL"

if [ ! -s "$LOCAL" ]; then fail "Could not create local recovery helper at $LOCAL"; fi
adb_push "$LOCAL" "$REMOTE" >/dev/null || fail "Could not stage recovery helper."
say "Recovery helper staged; applying core settings and checking module restore..."
adb_t shell "chmod 0755 $REMOTE" >/dev/null 2>&1 || true
if ! adb_t shell true >/dev/null 2>&1; then
  say "ADB dropped after staging; reconnecting before running recovery..."
  reconnect_target || fail "ADB went offline after staging the recovery helper and did not return."
fi
set +e
OUTPUT="$(adb_root "$REMOTE" 2>&1)"
RUN_RC=$?
OUTPUT="$(printf '%s' "$OUTPUT" | tr -d '\r')"
say "Privileged recovery helper returned: $RUN_RC"
MODULE_QUEUED=0
MODULE_MISSING=0
MODULE_INSTALL_FAILED=0
if [[ "$OUTPUT" == *"MODULE_QUEUED=1"* ]]; then MODULE_QUEUED=1; fi
if [[ "$OUTPUT" == *"MODULE_MISSING"* ]]; then MODULE_MISSING=1; fi
if [[ "$OUTPUT" == *"MODULE_INSTALL_FAILED=1"* ]]; then MODULE_INSTALL_FAILED=1; fi
if ! adb_t shell true >/dev/null 2>&1; then
  say "ADB transport dropped after helper execution; reconnecting to verify its run marker."
  reconnect_target || true
fi
DONE_MARKER="$(adb_t shell "grep -F 'ADB_ROOT_RECOVERY_DONE:$RUN_ID' /data/local/tmp/jio_factory_recovery.log 2>/dev/null || true" 2>&1 | tr -d '\r' || true)"
MODULE_FLAGS="$(adb_t shell "grep -E 'MODULE_(QUEUED=1|MISSING|INSTALL_FAILED=1|PRESENT=1)' /data/local/tmp/jio_factory_recovery.log 2>/dev/null || true" 2>&1 | tr -d '\r' || true)"
[[ "$OUTPUT$MODULE_FLAGS" == *"MODULE_QUEUED=1"* ]] && MODULE_QUEUED=1
[[ "$OUTPUT$MODULE_FLAGS" == *"MODULE_MISSING"* ]] && MODULE_MISSING=1
[[ "$OUTPUT$MODULE_FLAGS" == *"MODULE_INSTALL_FAILED=1"* ]] && MODULE_INSTALL_FAILED=1
say "Recovery helper exit code: $RUN_RC"
say "Recovery run marker: ${DONE_MARKER:-<missing>}"
say "Module restore status: $(printf '%s' "${MODULE_FLAGS:-$OUTPUT}" | grep -Eo 'MODULE_(QUEUED=1|MISSING|INSTALL_FAILED=1|PRESENT=1)' | tail -n 1 || printf 'not reported')"
if [ "$RUN_RC" -ne 0 ] || [[ "$DONE_MARKER" != *"ADB_ROOT_RECOVERY_DONE:$RUN_ID"* ]]; then
  adb_t shell "cat /data/local/tmp/jio_factory_recovery.log 2>/dev/null | tail -n 45" 2>&1 | tee -a "$LOG" || true
fi
rm -f "$LOCAL"
[[ "$RUN_RC" -eq 0 && "$DONE_MARKER" == *"ADB_ROOT_RECOVERY_DONE:$RUN_ID"* ]] || fail "Privileged core recovery did not finish (exit $RUN_RC); see the device log tail above and $LOG."

if [ "$MODULE_MISSING" -eq 1 ]; then
  say "The baked module zip is absent. The boot image may have been baked with -NoModule."
  say "Use Step 7 selectively to restore jio-fixes; do not repeat unlock or boot-flash steps."
fi
if [ "$MODULE_INSTALL_FAILED" -eq 1 ]; then
  say "WARNING: jio-fixes files could not be restored in this pass. Direct Jio debloat was still applied; see the device log for the module extraction error."
fi
say "Core recovery device log:"
adb_t shell "tail -n 24 /data/local/tmp/jio_factory_recovery.log 2>/dev/null" 2>&1 | tr -d '\r' | tee -a "$LOG" || true

if [ "$MODULE_QUEUED" -eq 1 ]; then
  say "jio-fixes was queued. Rebooting once so its package enforcement and reset fixes take effect."
  adb_t reboot || fail "Could not reboot. Reboot the box manually, then rerun this script."
  say "Wait for ADB to return. This script will reconnect explicitly; it will not use wait-for-device."
  for i in $(seq 1 90); do
    sleep 2
    if [ -n "$TARGET" ]; then MSYS_NO_PATHCONV=1 "$ADB" connect "$TARGET" >/dev/null 2>&1 || true; fi
    if adb_t shell true >/dev/null 2>&1; then break; fi
    if [ $((i % 10)) -eq 0 ]; then say "Still waiting for ADB after module reboot ($((i * 2)) seconds)..."; fi
  done
  adb_t shell true >/dev/null 2>&1 || fail "ADB did not return; reconnect manually and rerun this script."
  say "Reconnected after module activation reboot."
  if adb_root "test -s /data/adb/modules/jio-fixes/system/media/bootanimation.zip" >/dev/null 2>&1; then
    say "Verified: jio-fixes is active with its custom Android boot animation."
  else
    say "WARNING: jio-fixes boot animation is not present after reboot; check Magisk module status and the device recovery log."
  fi
  if adb_root "test -s /data/adb/odm_ext_bootup_stock.bmp" >/dev/null 2>&1; then
    if adb_root "! cmp -s /data/adb/odm_ext_bootup_stock.bmp /mnt/vendor/odm_ext/logo_files/bootup.bmp" >/dev/null 2>&1; then
      say "Verified: the live U-Boot splash differs from the saved stock image."
    else
      say "WARNING: the live U-Boot splash still matches the stock backup; custom splash was not confirmed."
    fi
  else
    say "WARNING: no stock U-Boot splash backup exists; custom splash was not confirmed."
  fi
fi

# Restore reset-lost choices after the module service has applied package state.
POST=/data/local/tmp/jio_factory_recovery_post.sh
cat >"$LOCAL" <<'POST_SCRIPT'
#!/system/bin/sh
LOG=/data/local/tmp/jio_factory_recovery.log
RUN_ID=__RUN_ID__
exec >>"$LOG" 2>&1
if pm list packages | grep -qx 'package:ca.dstudio.atvlauncher.pro'; then
  cmd package set-home-activity ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.screens.launcher.LauncherActivity || true
fi
if pm list packages | grep -qx 'package:com.google.android.katniss'; then
  settings put secure voice_interaction_service com.google.android.katniss/.search.serviceapi.KatnissVoiceInteractionService
  settings put secure assistant com.google.android.katniss/.search.serviceapi.KatnissVoiceInteractionService
  settings put secure voice_recognition_service com.google.android.katniss/com.google.android.apps.tvsearch.voice.recognition.KatnissRecognitionService
fi
if pm list packages | grep -qx 'package:com.google.android.inputmethod.latin'; then
  ime enable com.google.android.inputmethod.latin/com.android.inputmethod.latin.LatinIME || true
  ime set com.google.android.inputmethod.latin/com.android.inputmethod.latin.LatinIME || true
  settings put secure show_ime_with_hard_keyboard 1
fi
# Last line of defence: never hand the box back without a Home or a keyboard.
if [ -z "$(cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME 2>/dev/null | tail -n 1)" ]; then
  for p in com.iwedia.ui.rjio.launcher.reliance com.jio.stb.launcher com.jio.launcher; do
    pm enable --user 0 "$p" 2>/dev/null || true
  done
fi
if [ -z "$(ime list -s 2>/dev/null | grep .)" ]; then
  for c in $(ime list -a -s 2>/dev/null | tr -d '\r'); do
    pm enable --user 0 "${c%%/*}" 2>/dev/null || true
  done
fi
settings put global hdmi_control_enabled 1
settings put global hdmi_control_auto_device_off_enabled 1
settings put global hdmi_cec_volume_control_enabled 1
settings put global cached_apps_freezer enabled
settings put global window_animation_scale 0
settings put global transition_animation_scale 0
settings put global animator_duration_scale 0
echo "CORE_RECOVERY_DONE:$RUN_ID" >>"$LOG"
POST_SCRIPT
sed -i "s/__RUN_ID__/$RUN_ID/g" "$LOCAL"
if [ ! -s "$LOCAL" ]; then fail "Could not create local post-boot helper at $LOCAL"; fi
adb_push "$LOCAL" "$POST" >/dev/null || fail "Could not stage post-boot recovery helper."
adb_t shell "chmod 0755 $POST" >/dev/null 2>&1 || true
POST_OUTPUT="$(adb_root "$POST" 2>&1)"
POST_RC=$?
POST_OUTPUT="$(printf '%s' "$POST_OUTPUT" | tr -d '\r')"
rm -f "$LOCAL"
if ! adb_t shell true >/dev/null 2>&1; then reconnect_target || true; fi
POST_MARKER="$(adb_t shell "grep -F 'CORE_RECOVERY_DONE:$RUN_ID' /data/local/tmp/jio_factory_recovery.log 2>/dev/null || true" 2>&1 | tr -d '\r' || true)"
if [ "$POST_RC" -ne 0 ] || [[ "$POST_MARKER" != *"CORE_RECOVERY_DONE:$RUN_ID"* ]]; then
  adb_t shell "cat /data/local/tmp/jio_factory_recovery.log 2>/dev/null | tail -n 45" 2>&1 | tee -a "$LOG" || true
  fail "Post-boot recovery did not finish; see the device log tail above and $LOG."
fi
say "Core settings restored; Jio endpoint blocks remain active."
say "Post-boot recovery device log:"
adb_t shell "tail -n 24 /data/local/tmp/jio_factory_recovery.log 2>/dev/null" 2>&1 | tr -d '\r' | tee -a "$LOG" || true

# Optional reset-lost apps and user preferences. Only absent apps are offered.
package_installed() {
  adb_t shell pm list packages 2>/dev/null | tr -d '\r' | grep -qx "package:$1"
}

apply_launcher_state() {
  local pkg
  if ! package_installed ca.dstudio.atvlauncher.pro; then
    say "ATV Launcher Pro is not installed; leaving Jio launchers available. Install the launcher from the curated-app prompt, then rerun recovery."
    return 0
  fi
  say "Setting ATV Launcher Pro as Home..."
  local home_output home_now
  home_output="$(adb_t shell "cmd package set-home-activity ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.screens.launcher.LauncherActivity" 2>&1 | tr -d '\r')"
  say "$home_output"
  home_now="$(adb_t shell "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME" 2>&1 | tr -d '\r' | tail -n 1)"
  adb_t shell "pm enable --user 0 ca.dstudio.atvlauncher.pro" >/dev/null 2>&1 || true
  adb_t shell "am start -W -n ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.screens.launcher.LauncherActivity" >/dev/null 2>&1 || true
  for pkg in com.jio.stb.launcher com.jio.launcher com.iwedia.ui.rjio.launcher.reliance; do
    if package_installed "$pkg"; then
      DISABLE_RESULT="$(adb_root "pm disable-user --user 0 $pkg" 2>&1 | tr -d '\r')"
      if [[ "$DISABLE_RESULT" == *disabled-user* ]] || adb_t shell "pm list packages -d" 2>/dev/null | tr -d '\r' | grep -qx "package:$pkg"; then
        say "Disabled Jio launcher package $pkg for user 0."
      else
        say "WARNING: could not disable $pkg (result: ${DISABLE_RESULT:-no response})."
      fi
    fi
  done
  adb_t shell "cmd package set-home-activity --user 0 ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.screens.launcher.LauncherActivity" >/dev/null 2>&1 || true
  adb_t shell "cmd package set-home-activity ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.screens.launcher.LauncherActivity" >/dev/null 2>&1 || true
  home_now="$(adb_t shell "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME" 2>&1 | tr -d '\r' | tail -n 1)"
  if [[ "$home_now" != *ca.dstudio.atvlauncher.pro* ]]; then
    say "ERROR: ATV Launcher Pro did not become resolved Home (current: ${home_now:-<none>}). Jio launchers were disabled only for user 0; use Settings > Home app if Android retained its cached choice."
    return 1
  fi
  adb_t shell "am start -a android.intent.action.MAIN -c android.intent.category.HOME -p ca.dstudio.atvlauncher.pro" >/dev/null 2>&1 || true
  say "Verified ATV Launcher Pro is the selected Home; Jio launcher packages were disabled for user 0."
}
ensure_asset() { # release asset -> local path
  local file="$1" path="$TOOLS/$1" url="${ASSET_BASE_URL:-https://github.com/tro6/flash-tool/releases/download/v1.0.0}/$1"
  [ -s "$path" ] && { printf '%s' "$path"; return 0; }
  case "$file" in
    atv_launcher_pro.apk|ATV_SYTV_Bridge.apk|aurora_store.apk|browsehere.apk|\
    com.google.android.inputmethod.latin.apkm|com.google.android.katniss.apkm|\
    Magisk-v31.1.apk|MaterialFiles-v1.7.5.apk|MGM-MindTheGapps-11.0.0-arm-ATV.zip|\
    nuvio_tv.apk|smarttube_stable.apk|tvkeys.apk) ;;
    *) say "$file is not listed as a release asset; add it to tools/ or the reference kit."; return 1 ;;
  esac
  mkdir -p "$TOOLS"
  if command -v curl >/dev/null 2>&1; then
    curl -fL "$url" -o "$path" || return 1
  elif command -v powershell.exe >/dev/null 2>&1; then
    powershell.exe -NoProfile -Command "Invoke-WebRequest -Uri '$url' -OutFile '$path'" || return 1
  else
    return 1
  fi
  [ -s "$path" ] || return 1
  printf '%s' "$path"
}
install_asset_if_missing() { # package filename label
  local pkg="$1" file="$2" label="$3" apk install_src
  if package_installed "$pkg"; then say "$label already installed; skipping."; return 0; fi
  if [ -s "$TOOLS/$file" ]; then
    apk="$TOOLS/$file"
    ask_yes "Install missing $label from tools/?" || { say "Skipped $label."; return 0; }
  else
    ask_yes "Download and install missing $label?" || { say "Skipped $label."; return 0; }
    apk="$(ensure_asset "$file")" || { say "Could not get $file; skipped $label."; return 0; }
  fi
  install_src="$apk"
  if command -v cygpath >/dev/null 2>&1; then install_src="$(cygpath -w "$apk")"; fi
  adb_t install -r "$install_src" || { say "Install failed for $label; continuing with remaining apps."; return 0; }
  say "$label installed."
}

if ! package_installed ca.dstudio.atvlauncher.pro; then
  say "ATV Launcher Pro is missing after reset; restoring it now so Home can be switched off the Jio launcher."
  if [ -s "$TOOLS/atv_launcher_pro.apk" ]; then
    LAUNCHER_APK="$TOOLS/atv_launcher_pro.apk"
  else
    LAUNCHER_APK="$(ensure_asset atv_launcher_pro.apk || true)"
  fi
  if [ -n "$LAUNCHER_APK" ]; then
    INSTALL_LAUNCHER="$LAUNCHER_APK"
    if command -v cygpath >/dev/null 2>&1; then INSTALL_LAUNCHER="$(cygpath -w "$LAUNCHER_APK")"; fi
    INSTALL_OUTPUT="$(adb_t install -r "$INSTALL_LAUNCHER" 2>&1 | tr -d '\r')"
    say "$INSTALL_OUTPUT"
    package_installed ca.dstudio.atvlauncher.pro || say "ERROR: ATV Launcher Pro install did not appear on the box; Jio launcher packages were left enabled."
  else
    say "ERROR: Could not obtain atv_launcher_pro.apk; Jio launcher packages were left enabled."
  fi
fi

if ask_yes "Restore other missing curated apps (SmartTube, Aurora, BrowseHere, Nuvio; Play Store links for Spotify, Prime Video, Netflix and Aerial Views)?"; then
  install_asset_if_missing org.smarttube.stable smarttube_stable.apk "SmartTube"
  install_asset_if_missing com.aurora.store aurora_store.apk "Aurora Store"
  install_asset_if_missing com.tcl.browser browsehere.apk "BrowseHere"
  install_asset_if_missing com.nuvio.tv nuvio_tv.apk "Nuvio TV"
  for entry in "com.spotify.tv.android|Spotify" "com.amazon.amazonvideo.livingroom|Prime Video" "com.netflix.ninja|Netflix" "com.neilturner.aerialviews|Aerial Views"; do
    IFS='|' read -r pkg label <<<"$entry"
    if package_installed "$pkg"; then say "$label already installed; skipping."; continue; fi
    if ask_yes "Open Play Store on TV to install missing $label?"; then
      adb_t shell "am start -a android.intent.action.VIEW -d 'market://details?id=$pkg'" >/dev/null 2>&1 || true
      read -r -p "Install $label on the TV, then press Enter to continue... " _ || true
      package_installed "$pkg" && say "$label detected." || say "$label not detected; leaving it for later."
    fi
  done
fi

apply_launcher_state || true

if ask_yes "Apply launcher/Aurora permissions and the saved device privacy/name settings?"; then
  if package_installed ca.dstudio.atvlauncher.pro; then
    adb_t shell "pm grant ca.dstudio.atvlauncher.pro android.permission.READ_EXTERNAL_STORAGE" >/dev/null 2>&1 || true
    adb_t shell "pm grant ca.dstudio.atvlauncher.pro android.permission.WRITE_EXTERNAL_STORAGE" >/dev/null 2>&1 || true
    adb_t shell "appops set ca.dstudio.atvlauncher.pro MANAGE_EXTERNAL_STORAGE allow" >/dev/null 2>&1 || true
    adb_t shell "appops set ca.dstudio.atvlauncher.pro LEGACY_STORAGE allow" >/dev/null 2>&1 || true
    adb_t shell "cmd package set-home-activity ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.screens.launcher.LauncherActivity" >/dev/null 2>&1 || true
  fi
  if package_installed com.aurora.store; then
    adb_t shell "appops set com.aurora.store MANAGE_EXTERNAL_STORAGE allow" >/dev/null 2>&1 || true
    adb_t shell "appops set com.aurora.store REQUEST_INSTALL_PACKAGES allow" >/dev/null 2>&1 || true
  fi
  adb_t shell "settings put global device_name 'Android TV'; settings put secure bluetooth_name 'Android TV'; settings put global net.hostname 'Android-TV'" >/dev/null 2>&1 || true
  adb_t shell "settings put global captive_portal_mode 0; settings put global captive_portal_detection_enabled 0; settings put global private_dns_mode opportunistic; settings delete global private_dns_specifier; settings put global ntp_server time.google.com; settings put global ntp_timeout 5000" >/dev/null 2>&1 || true
fi

if [ -s "$TOOLS/backup.atvl" ]; then
  if package_installed ca.dstudio.atvlauncher.pro; then
    if adb_push "$TOOLS/backup.atvl" /sdcard/backup.atvl >/dev/null; then
      adb_t shell "am start -a android.intent.action.VIEW -d 'file:///sdcard/backup.atvl' -t 'application/zip' ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.backup.ui.OpenBackupActivity" >/dev/null 2>&1 || true
      say "Saved ATV Launcher profile opened automatically; confirm its import prompt on the TV."
    else
      say "Could not push tools/backup.atvl; launcher profile restore skipped."
    fi
  else
    say "tools/backup.atvl exists, but ATV Launcher Pro is not installed; profile restore skipped."
  fi
else
  say "No tools/backup.atvl saved; launcher profile restore skipped."
fi

if ask_yes "Install/configure TV Keys with tools/keys.conf?"; then
  TVKEYS_PKG=io.github.urtuba.tvkeys
  if ! package_installed "$TVKEYS_PKG"; then
    if [ -s "$TOOLS/tvkeys.apk" ]; then
      TVKEYS_APK="$TOOLS/tvkeys.apk"
      if command -v cygpath >/dev/null 2>&1; then TVKEYS_APK="$(cygpath -w "$TVKEYS_APK")"; fi
      adb_t install -r "$TVKEYS_APK" || say "TV Keys APK install failed."
    else
      say "tools/tvkeys.apk is missing; cannot install TV Keys."
    fi
  fi
  if package_installed "$TVKEYS_PKG"; then
    adb_t shell "am start -n ${TVKEYS_PKG}/.MainActivity" >/dev/null 2>&1 || true
    TVKEYS_BIN=/data/local/tmp/tvkeys/tvkeys
    # Push the mapping regardless of daemon readiness; the prior flow skipped
    # this file precisely when the app had not copied its daemon yet.
    if [ -s "$TOOLS/keys.conf" ]; then
      adb_t shell "mkdir -p /data/local/tmp/tvkeys" >/dev/null 2>&1
      if adb_push "$TOOLS/keys.conf" /data/local/tmp/tvkeys/keys.conf >/dev/null; then
        say "TV Keys mapping pushed to /data/local/tmp/tvkeys/keys.conf."
      else
        say "Could not push tools/keys.conf."
      fi
    else
      say "tools/keys.conf missing; no TV Keys mapping was pushed."
    fi
    # Best-effort exemption from Android idle/background restrictions.
    adb_t shell "cmd deviceidle whitelist +$TVKEYS_PKG" >/dev/null 2>&1 || true
    adb_t shell "appops set $TVKEYS_PKG RUN_IN_BACKGROUND allow" >/dev/null 2>&1 || true
    adb_t shell "appops set $TVKEYS_PKG RUN_ANY_IN_BACKGROUND allow" >/dev/null 2>&1 || true
    if ! adb_t shell "[ -x $TVKEYS_BIN ]" >/dev/null 2>&1; then
      if [ -s "$TOOLS/tvkeys.apk" ] && command -v python3 >/dev/null 2>&1; then
        ABI="$(adb_t shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r')"
        case "$ABI" in arm64*) LIB=lib/arm64-v8a/libtvkeys.so ;; *) LIB=lib/armeabi-v7a/libtvkeys.so ;; esac
        TMP_LIB="$ROOT/scripts/.tvkeys_recovery.so"
        PY_APK="$TOOLS/tvkeys.apk" PY_OUT="$TMP_LIB"
        if command -v cygpath >/dev/null 2>&1; then PY_APK="$(cygpath -w "$PY_APK")"; PY_OUT="$(cygpath -w "$PY_OUT")"; fi
        python3 -c 'import sys,zipfile; z=zipfile.ZipFile(sys.argv[1]); open(sys.argv[3],"wb").write(z.read(sys.argv[2]))' "$PY_APK" "$LIB" "$PY_OUT" || true
        if [ -s "$TMP_LIB" ]; then
          adb_t shell "mkdir -p /data/local/tmp/tvkeys" >/dev/null 2>&1
          adb_push "$TMP_LIB" "$TVKEYS_BIN" >/dev/null && adb_t shell "chmod 755 $TVKEYS_BIN" >/dev/null 2>&1 || true
          rm -f "$TMP_LIB"
        fi
      fi
    fi
    if [ -x "$TVKEYS_BIN" ] || adb_t shell "[ -x $TVKEYS_BIN ]" >/dev/null 2>&1; then
      adb_t shell "$TVKEYS_BIN start" || true
      say "TV Keys daemon started; background exemptions applied."
    else
      say "TV Keys installed, but its daemon is not ready; open the app on TV and rerun recovery."
    fi
  fi
fi

# Restore these two slots only on explicit request; they can require large downloads.
if ask_yes "Install MGM Google Apps module (~160 MB download/install)?"; then
  if adb_root "test -f /data/adb/modules/MGM/module.prop" >/dev/null 2>&1; then
    if adb_root "test -f /data/adb/modules/MGM/disable" >/dev/null 2>&1; then
      adb_root "rm -f /data/adb/modules/MGM/disable" >/dev/null 2>&1 || true
      say "MGM was disabled; re-enabled it (reboot required to activate Play Store)."
    else
      say "MGM is already installed; skipped to avoid reinstalling it."
    fi
  elif ! adb_root "test -s /data/adb/magisk/util_functions.sh" >/dev/null 2>&1; then
    say "Magisk Additional Setup has not completed (/data/adb/magisk/util_functions.sh is missing); MGM cannot be installed yet."
    adb_t shell "monkey -p com.topjohnwu.magisk 1" >/dev/null 2>&1 || true
    say "Complete the Magisk Additional Setup prompt on the TV, reconnect if ADB restarts, then rerun F to install MGM."
  else
    if [ -f "$TOOLS/MGM-MindTheGapps-11.0.0-arm-ATV.zip" ]; then
      MGM="$TOOLS/MGM-MindTheGapps-11.0.0-arm-ATV.zip"
    else
      URL="${ASSET_BASE_URL:-https://github.com/tro6/flash-tool/releases/download/v1.0.0}/MGM-MindTheGapps-11.0.0-arm-ATV.zip"
      MGM="$TOOLS/MGM-MindTheGapps-11.0.0-arm-ATV.zip"
      mkdir -p "$TOOLS"
      if command -v curl >/dev/null 2>&1; then curl -fL "$URL" -o "$MGM" || fail "MGM download failed."
      elif command -v powershell.exe >/dev/null 2>&1; then powershell.exe -NoProfile -Command "Invoke-WebRequest -Uri '$URL' -OutFile '$MGM'" || fail "MGM download failed."
      else fail "Need curl or PowerShell to download MGM."; fi
    fi
    adb_push "$MGM" /sdcard/MGM.zip >/dev/null || fail "MGM push failed."
    INSTALL_LOCAL="$ROOT/scripts/.jio_mgm_install_runtime.sh"
    cat >"$INSTALL_LOCAL" <<'INSTALL_SCRIPT'
#!/system/bin/sh
MAGISK_BIN=/debug_ramdisk/magisk
[ -x /data/adb/magisk/magisk ] && MAGISK_BIN=/data/adb/magisk/magisk
[ -x /sbin/magisk ] && MAGISK_BIN=/sbin/magisk
[ -x "$MAGISK_BIN" ] || MAGISK_BIN="$(command -v magisk 2>/dev/null || true)"
[ -x "$MAGISK_BIN" ] || exit 127
exec "$MAGISK_BIN" --install-module /sdcard/MGM.zip
INSTALL_SCRIPT
    adb_push "$INSTALL_LOCAL" /data/local/tmp/jio_mgm_install.sh >/dev/null || fail "Could not stage MGM install helper."
    adb_t shell "chmod 0755 /data/local/tmp/jio_mgm_install.sh" >/dev/null 2>&1 || fail "Could not mark MGM install helper executable."
    MGM_INSTALL_OUTPUT="$(adb_root /data/local/tmp/jio_mgm_install.sh 2>&1 | tr -d '\r')"
    MGM_INSTALL_RC=$?
    rm -f "$INSTALL_LOCAL"
    say "$MGM_INSTALL_OUTPUT"
    if [ "$MGM_INSTALL_RC" -ne 0 ] || ! adb_root "test -f /data/adb/modules_update/MGM/module.prop || test -f /data/adb/modules/MGM/module.prop" >/dev/null 2>&1; then
      say "WARNING: MGM was not staged. Recovery will continue; inspect Magisk Additional Setup and rerun F for MGM."
    else
      say "MGM queued; it will activate after a reboot."
      if ask_yes "Reboot now to activate MGM?"; then
        adb_t reboot || say "WARNING: could not reboot to activate MGM; reboot manually when ready."
        say "Reboot sent if accepted. Reconnect after startup with: adb connect ${TARGET:-<BOX_IP>:5555}"
        say "Run this recovery script again after reconnecting to restore optional apps."
        exit 0
      fi
    fi
  fi
fi

if ask_yes "Restore the SmartTube voice-search bridge (requires SmartTube installed)?"; then
  if adb_t shell pm list packages 2>/dev/null | tr -d '\r' | grep -qx 'package:com.google.android.youtube.tv'; then
    say "YouTube voice bridge is already installed; skipped."
  elif adb_t shell pm list packages 2>/dev/null | tr -d '\r' | grep -qx 'package:org.smarttube.stable'; then
    BRIDGE="$TOOLS/ATV_SYTV_Bridge.apk"
    if [ ! -s "$BRIDGE" ]; then
      mkdir -p "$TOOLS"
      URL="${ASSET_BASE_URL:-https://github.com/tro6/flash-tool/releases/download/v1.0.0}/ATV_SYTV_Bridge.apk"
      if command -v curl >/dev/null 2>&1; then curl -fL "$URL" -o "$BRIDGE" || fail "Bridge download failed."
      elif command -v powershell.exe >/dev/null 2>&1; then powershell.exe -NoProfile -Command "Invoke-WebRequest -Uri '$URL' -OutFile '$BRIDGE'" || fail "Bridge download failed."
      else fail "Need curl or PowerShell to download the bridge."; fi
    fi
    adb_t install -r "$BRIDGE" || fail "Bridge install failed."
  else
    say "SmartTube is not installed; skipped bridge so voice routing is not left pointing at a missing app."
  fi
fi

say "Core factory-reset recovery finished. Pair the Bluetooth remote again in ATV Settings; a data wipe clears its pairing."
say "Optional Play Store/app updates are not automatic. Review and install only what you want."
say "Recovery log: $LOG"
