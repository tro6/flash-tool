#!/system/bin/sh
# service.sh — runs after boot_completed, applies and persists all core Android TV fixes

while [ "$(getprop sys.boot_completed)" != "1" ]; do sleep 1; done
sleep 3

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

# 5. Voice services (Mic/Voice key fix)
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
if pm list packages com.neilturner.aerialviews 2>/dev/null | grep -q "^package:com.neilturner.aerialviews$"; then
  settings put secure screensaver_components com.neilturner.aerialviews/com.neilturner.aerialviews.ui.screensaver.DreamActivity
else
  CUR_SS=$(settings get secure screensaver_components 2>/dev/null | tr -d '\r')
  case "$CUR_SS" in
    ""|null|*jio*) settings put secure screensaver_components com.google.android.backdrop/com.google.android.backdrop.Backdrop ;;
  esac
fi
settings put secure screensaver_enabled 1

# 7. Inactivity timer disable via settings
settings put global jio_inactivity_config \
  '{"inactivity_status_modified_time":1420050614948,"inactivity_status":false,"inactivity_window_timeout":0}'
settings put global jio_inactivity_dismiss 1

# 8. Enable MicBridge accessibility service if installed
if pm list packages dev.dedsec.micbridge 2>/dev/null | grep -q "^package:dev.dedsec.micbridge$"; then
  CUR=$(settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')
  case "$CUR" in
    *dev.dedsec.micbridge*) ;;
    ""|null) settings put secure enabled_accessibility_services "dev.dedsec.micbridge/.MicA11yService" ;;
    *) settings put secure enabled_accessibility_services "$CUR:dev.dedsec.micbridge/.MicA11yService" ;;
  esac
  settings put secure accessibility_enabled 1
fi

# 9. Package state enforcement (only toggle if needed)
DISABLED=$(pm list packages -d 2>/dev/null)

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
  com.rjil.jio.stb.commandreceiver \
  com.jio.universalsetup \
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
  com.iwedia.ui.rjio.launcher.reliance
do
  if ! echo "$DISABLED" | grep -q "^package:${pkg}$"; then
    pm disable-user --user 0 "$pkg" 2>/dev/null || true
    am force-stop "$pkg" 2>/dev/null || true
  fi
done

for pkg in \
  com.jio.doubletaphome.overlay \
  com.jio.overlay.common \
  com.jio.remote.btserver \
  com.jio.sdk \
  com.jio.stb.bluetooth.profile.overlay \
  com.jio.stb.rcuupdate \
  com.jio.stb.settings.provider.overlay \
  com.jio.tvsettings.overlay \
  com.jio.stb.jioservice \
  com.iwedia.bluetoothconnectionservice
do
  if echo "$DISABLED" | grep -q "^package:${pkg}$"; then
    pm enable "$pkg" 2>/dev/null || true
  fi
done

# 10. Permission hardening for the Jio/vendor stack that has to stay installed.
# Preinstalled priv-apps carry system-fixed runtime grants that neither shell nor
# root can `pm revoke`, so AppOps is the only lever left. Only data-mining ops are
# ignored: RECORD_AUDIO, CAMERA, FINE/COARSE_LOCATION and SYSTEM_ALERT_WINDOW are
# deliberately left at default so the BLE remote's mic, BT scanning and pairing
# dialogs keep working.
HARDEN_OPS="READ_CONTACTS WRITE_CONTACTS READ_CALL_LOG WRITE_CALL_LOG READ_SMS SEND_SMS RECEIVE_SMS GET_USAGE_STATS READ_PHONE_STATE"
INSTALLED=$(pm list packages 2>/dev/null)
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
  echo "$INSTALLED" | grep -qx "package:${pkg}" || continue
  for op in $HARDEN_OPS; do
    appops set "$pkg" "$op" ignore 2>/dev/null || true
  done
done
