#!/system/bin/sh
# service.sh — runs after boot_completed, applies and persists all core Android TV fixes
# Hybrid base: jio-fixes-current v1.2. Selected features merged from jio-fixes-new v1.29.
# Current-only behaviour (TCP ADB, heartbeat gate, BTRemoteServer iptables, AppOps hardening,
# aggressive debloat) is preserved verbatim. The optional accessibility mic helper
# from the other branch is intentionally NOT included.

MODDIR=${0%/*}

# Wait for boot_completed (bounded so the script can never hang forever)
BOOT_WAIT=0
while [ "$(getprop sys.boot_completed)" != "1" ]; do
  [ "$BOOT_WAIT" -ge 300 ] && exit 1
  sleep 1
  BOOT_WAIT=$((BOOT_WAIT + 1))
done
sleep 3

NL="
"
pkg_in() {
  case "$NL$1$NL" in
    *"$NL"package:"$2$NL"*) return 0 ;;
    *) return 1 ;;
  esac
}

ALL_PKGS=$(pm list packages 2>/dev/null | tr -d '\r')
DISABLED_PKGS=$(pm list packages -d 2>/dev/null | tr -d '\r')

# 1. TCP ADB on every boot. This only flips the debugging toggle and the port;
#    each new PC still has to be approved with "Allow USB debugging" on the TV,
#    so no key is baked in. A factory reset wipes /data (and this module), and
#    /system is dm-verity locked, so a wipe still needs the Ethernet unlock step.
settings put global adb_enabled 1
setprop service.adb.tcp.port 5555
setprop ctl.restart adbd 2>/dev/null || true

# 2. Jio device heartbeat gate. JioService only starts its heartbeat when
#    sys.jio.enablehb == "1" (JioNativeListener.notify, default "0"); it is
#    unset on this box. Pin it explicitly and ask the v4/v6 checks to stand down.
setprop sys.jio.enablehb 0
setprop sys.jio.stophbv4 1
setprop sys.jio.stophbv6 1

# 3. BTRemoteServer bundles CleverTap/Firebase and holds INTERNET. It has never
#    used the network (netstats: 0 bytes) and Bluetooth does not need it, so drop
#    its traffic as belt-and-braces. iptables state is not persistent, hence the
#    rule is re-applied on every boot.
UID_BT=$(dumpsys package com.jio.remote.btserver 2>/dev/null | sed -n 's/.*userId=\([0-9]*\).*/\1/p' | head -1)
if [ -n "$UID_BT" ]; then
  iptables -C OUTPUT -m owner --uid-owner "$UID_BT" -j DROP 2>/dev/null || \
    iptables -I OUTPUT 1 -m owner --uid-owner "$UID_BT" -j DROP 2>/dev/null || true
  ip6tables -C OUTPUT -m owner --uid-owner "$UID_BT" -j DROP 2>/dev/null || \
    ip6tables -I OUTPUT 1 -m owner --uid-owner "$UID_BT" -j DROP 2>/dev/null || true
fi

# 4. Provisioning flags & Developer Options (Home key, SetupWraith & Settings fix)
settings put secure user_setup_complete 1
settings put global device_provisioned 1
settings put secure tv_user_setup_complete 1
settings put global development_settings_enabled 1

# 4b. Pin Google Play services + Play Store to the MGM-bundled Android TV builds.
#     MGM ships PrebuiltGmsCorePano (com.google.android.gms) and Tubesky
#     (com.android.vending). The store's own Finsky updater replaces both with phone
#     builds within seconds of boot; on this TV form factor the phone Play Store then
#     crashes with "GMS compliance not supported on this form factor" and Google
#     sign-in is impossible. Revert any Play-installed update and stop the updater path.
for gpkg in com.google.android.gms com.android.vending; do
  if pkg_in "$ALL_PKGS" "$gpkg" && pm path "$gpkg" 2>/dev/null | grep -q '^package:/data/app/'; then
    pm uninstall-system-updates "$gpkg" >/dev/null 2>&1 || true
    am force-stop "$gpkg" 2>/dev/null || true
    log -t jio-fixes "Reverted Play-updated $gpkg to the bundled TV build" 2>/dev/null || true
  fi
done
for gcomp in \
  com.android.vending/com.google.android.finsky.recoverymode.safeselfupdate.SafeSelfUpdateService \
  com.android.vending/com.google.android.finsky.services.PackageUpdateService \
  com.android.vending/com.google.android.finsky.installservice.DevTriggeredUpdateService
do
  pm disable "$gcomp" >/dev/null 2>&1 || true
done
# Block Finsky's background self-update/download path; foreground store use still works.
appops set com.android.vending RUN_IN_BACKGROUND ignore 2>/dev/null || true
appops set com.android.vending RUN_ANY_IN_BACKGROUND ignore 2>/dev/null || true

# 5. Voice services (Mic/Voice key fix) — current Google Assistant setup preserved
settings put secure voice_interaction_service \
  com.google.android.katniss/.search.serviceapi.KatnissVoiceInteractionService
settings put secure assistant \
  com.google.android.katniss/.search.serviceapi.KatnissVoiceInteractionService
settings put secure voice_recognition_service \
  com.google.android.katniss/com.google.android.apps.tvsearch.voice.recognition.KatnissRecognitionService

pm grant com.google.android.katniss android.permission.RECORD_AUDIO 2>/dev/null || true

# 6. HDMI-CEC, Captive Portal & Backdrop Screensaver
settings put global hdmi_control_enabled 1
settings put global hdmi_control_auto_device_off_enabled 1
settings put global hdmi_cec_volume_control_enabled 1
settings put global captive_portal_mode 0
settings put global captive_portal_detection_enabled 0
# Silence Android error reporting / activity logging (merged from jio-fixes-new)
settings put global send_action_app_error 0
settings put secure send_action_app_error 0
settings put global activity_starts_logging_enabled 0
if pm list packages com.neilturner.aerialviews 2>/dev/null | grep -q "^package:com.neilturner.aerialviews$"; then
  settings put secure screensaver_components com.neilturner.aerialviews/com.neilturner.aerialviews.ui.screensaver.DreamActivity
else
  CUR_SS=$(settings get secure screensaver_components 2>/dev/null | tr -d '\r')
  case "$CUR_SS" in
    ""|null|*jio*) settings put secure screensaver_components com.google.android.backdrop/com.google.android.backdrop.Backdrop ;;
  esac
  # When we fall back to Backdrop, also register it as the default dream (from jio-fixes-new).
  if pkg_in "$ALL_PKGS" "com.google.android.backdrop"; then
    settings put global active_dream com.google.android.backdrop/com.google.android.backdrop.Backdrop
    settings put global saved_config_dream com.google.android.backdrop/com.google.android.backdrop.Backdrop
  fi
fi
settings put secure screensaver_enabled 1

# 7. Inactivity timer disable via settings
settings put global jio_inactivity_config \
  '{"inactivity_status_modified_time":1420050614948,"inactivity_status":false,"inactivity_window_timeout":0}'
settings put global jio_inactivity_dismiss 1

# 8. JioBtAudioHelper (from jio-fixes-new) — stock Jio BLE remote BT/IR volume auto-switch.
#    Re-enable if disabled and ensure runtime grants exist. Idempotent each boot.
if pkg_in "$ALL_PKGS" "com.jiofix.btaudio"; then
  if pkg_in "$DISABLED_PKGS" "com.jiofix.btaudio"; then
    pm enable com.jiofix.btaudio 2>/dev/null || true
  fi
  pm grant com.jiofix.btaudio android.permission.ACCESS_FINE_LOCATION 2>/dev/null || true
  pm grant com.jiofix.btaudio android.permission.ACCESS_COARSE_LOCATION 2>/dev/null || true
  appops set com.jiofix.btaudio SYSTEM_ALERT_WINDOW allow 2>/dev/null || true
fi

# 9. Package state enforcement (only toggle if needed)
# com.rjil.jiobtsetting = Jio's own Bluetooth settings UI (ATV Settings handles
# BT pairing) and com.rjil.jiostbsetting = the Jio settings ContentProvider.
# Both are debloated on this setup; ATV Settings does not use either of them.
for pkg in \
  com.android.app.jio.voiceassist \
  com.jiostb.inactivitytimer \
  com.google.android.tungsten.setupwraith \
  com.droidlogic.mictoggle \
  com.rjil.jiobtsetting \
  com.rjil.jiostbsetting \
  com.jio.httpupdate \
  com.jio.usbupdate \
  com.jio.tr069client \
  com.jio.stb.rcuupdate \
  com.jio.rcuupdate \
  com.rjil.jio.stb.commandreceiver \
  com.jio.stb.jioservice \
  com.jio.store \
  com.jio.controlcentre \
  com.jio.product.exploremyremote \
  com.jio.jiosmartsecurityserver \
  com.jio.stbwidget \
  com.jio.stb.tifextn \
  com.jio.dialserver \
  com.jio.stb.catv \
  com.jiostb.fti \
  com.media.jio.sso.stb \
  com.omni.sci \
  com.omni.simplesetup \
  com.omni.touchclient \
  com.reverie.swalekh.abctv \
  com.rjl.mobileremote.receiver \
  com.netflix.partnertoken \
  com.android.talkback \
  com.jio.screensaver \
  com.jio.stb.hotellauncher \
  com.jio.appoptimizer \
  com.jio.backgroundscheduler \
  com.jio.smartmemorymanager \
  com.jio.systemstats \
  com.jio.bioscopecontentservice \
  com.jio.adc.aka \
  com.jio.adc.embedded \
  com.jio.stb.remotediagnose \
  com.jio.stbadservice \
  com.rjil.podlogservice \
  com.aksys.jiogamepad \
  com.teamviewer.quicksupport.addon.jio_stb \
  com.iwedia.ui.rjio.launcher.reliance \
  com.google.android.feedback \
  com.google.android.syncadapters.calendar \
  com.android.providers.calendar \
  com.android.music
do
  if pkg_in "$ALL_PKGS" "$pkg" && ! pkg_in "$DISABLED_PKGS" "$pkg"; then
    pm disable-user --user 0 "$pkg" 2>/dev/null || true
    am force-stop "$pkg" 2>/dev/null || true
  fi
done

# 10. Keep packages current relies on enabled (preserved from jio-fixes-current)
for pkg in \
  com.jio.doubletaphome.overlay \
  com.jio.overlay.common \
  com.jio.remote.btserver \
  com.jio.sdk \
  com.jio.stb.bluetooth.profile.overlay \
  com.jio.stb.settings.provider.overlay \
  com.jio.tvsettings.overlay \
  com.jio.universalsetup \
  com.iwedia.bluetoothconnectionservice
do
  if pkg_in "$DISABLED_PKGS" "$pkg"; then
    pm enable "$pkg" 2>/dev/null || true
  fi
done

# 10b. IR learning safeguard (from jio-fixes-new). com.jio.universalsetup hosts the
#      Kehwin IrDbManager that stores learned IR codes. On a fresh data dir it deletes
#      its own IR DB unless shared_prefs/irlearn.xml contains dbdelete111=true, which
#      silently destroys learned remotes. Recreate the data dir and write the flag.
#      JioBtAudioHelper (com.jiofix.btaudio) carries the Kehwin SDK + libirlearn.so +
#      ir_db asset and the GlobalKeyReceiver; universalsetup is the setup/DB host, so
#      both must stay installed/enabled for the full IR-learning flow.
if pkg_in "$ALL_PKGS" "com.jio.universalsetup"; then
  if [ ! -d /data/user/0/com.jio.universalsetup ]; then
    pm uninstall --user 0 com.jio.universalsetup 2>/dev/null || true
    pm install-existing --user 0 com.jio.universalsetup 2>/dev/null || true
  fi
  if [ -d /data/user/0/com.jio.universalsetup/shared_prefs ] || [ -d /data/user/0/com.jio.universalsetup ]; then
    if ! grep -q 'name="dbdelete111" value="true"' \
        /data/user/0/com.jio.universalsetup/shared_prefs/irlearn.xml 2>/dev/null; then
      mkdir -p /data/user/0/com.jio.universalsetup/shared_prefs
      cat <<'EOF' > /data/user/0/com.jio.universalsetup/shared_prefs/irlearn.xml
<?xml version='1.0' encoding='utf-8' standalone='yes' ?>
<map>
    <boolean name="dbdelete111" value="true" />
</map>
EOF
      chown -R 1000:1000 /data/user/0/com.jio.universalsetup/shared_prefs 2>/dev/null || true
      chmod 0771 /data/user/0/com.jio.universalsetup/shared_prefs 2>/dev/null || true
      chmod 0660 /data/user/0/com.jio.universalsetup/shared_prefs/irlearn.xml 2>/dev/null || true
      restorecon -R /data/user/0/com.jio.universalsetup/shared_prefs 2>/dev/null || \
        chcon -R u:object_r:system_app_data_file:s0 /data/user/0/com.jio.universalsetup/shared_prefs 2>/dev/null || true
    fi
  fi
fi

# 11. Permission hardening for the Jio/vendor stack that has to stay installed.
# Preinstalled priv-apps carry system-fixed runtime grants that neither shell nor
# root can `pm revoke`, so AppOps is the only lever left. Only data-mining ops are
# ignored: RECORD_AUDIO, CAMERA, FINE/COARSE_LOCATION and SYSTEM_ALERT_WINDOW are
# deliberately left at default so the BLE remote's mic, BT scanning and pairing
# dialogs keep working.
HARDEN_OPS="READ_CONTACTS WRITE_CONTACTS READ_CALL_LOG WRITE_CALL_LOG READ_SMS SEND_SMS RECEIVE_SMS GET_USAGE_STATS READ_PHONE_STATE"
for pkg in \
  com.jio.remote.btserver \
  com.jio.sdk \
  com.jio.stb.jioservice \
  com.iwedia.bluetoothconnectionservice \
  com.droidlogic \
  com.droidlogic.ble \
  com.droidlogic.wifion \
  com.jio.httpupdate \
  com.jio.usbupdate \
  com.jio.tr069client \
  com.rjil.jio.stb.commandreceiver \
  com.rjil.jiostbsetting \
  com.jio.universalsetup \
  com.jio.store \
  com.jio.controlcentre \
  com.jio.dialserver \
  com.jio.stb.catv \
  com.jiostb.fti \
  com.media.jio.sso.stb \
  com.omni.sci \
  com.omni.simplesetup \
  com.omni.touchclient \
  com.reverie.swalekh.abctv \
  com.netflix.partnertoken \
  com.android.app.jio.voiceassist \
  com.droidlogic.mictoggle \
  com.jio.jiosmartsecurityserver \
  com.jio.product.exploremyremote \
  com.jio.stbwidget \
  com.jio.stb.tifextn \
  com.jio.screensaver \
  com.jio.systemstats \
  com.jio.stbadservice \
  com.jio.stb.remotediagnose \
  com.jio.appoptimizer \
  com.jio.backgroundscheduler \
  com.jio.smartmemorymanager \
  com.jio.bioscopecontentservice \
  com.rjil.podlogservice
do
  pkg_in "$ALL_PKGS" "$pkg" || continue
  for op in $HARDEN_OPS; do
    appops set "$pkg" "$op" ignore 2>/dev/null || true
  done
done

# 12. Ensure JioBtAudioHelper service is running (from jio-fixes-new)
if pkg_in "$ALL_PKGS" "com.jiofix.btaudio" && ! pidof com.jiofix.btaudio >/dev/null 2>&1; then
  am start-foreground-service -n com.jiofix.btaudio/.BtAudioService 2>/dev/null || true
fi

# 13. Stop unused Live TV DTVKit daemon (starts on dev.bootcomplete=1, from jio-fixes-new)
stop lnt_dtvkit 2>/dev/null || true
