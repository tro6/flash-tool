#!/system/bin/sh
# customize.sh — Runs during Magisk module installation
# 1. Installs matching pre-patched system binaries for 23.1.11 / 24.1.39 / 25.1.9 if present,
#    or falls back cleanly to universal fixes on other firmwares without aborting.
# 2. Auto-fixes an installed MGM (MindTheGapps) Magisk module if present:
#    - Moves GoogleServicesFramework to /product/priv-app/ + merges privapp-permissions
#    - Extracts 32-bit lib/armeabi-v7a/*.so into lib/arm/ for GmsCore, Cast, Katniss, Play Store

BUILD_ID=$(getprop ro.build.display.id)
DEV_MODEL=$(getprop ro.product.model)
ui_print "- Detected model: ${DEV_MODEL:-unknown}"
ui_print "- Detected firmware: $BUILD_ID"

FW=""
case "$BUILD_ID" in
  *23.1.11*) FW="23.1.11" ;;
  *24.1.39*) FW="24.1.39" ;;
  *25.1.9*)  FW="25.1.9" ;;
esac

if [ -n "$FW" ] && [ -d "$MODPATH/fw_patches/$FW" ]; then
  ui_print "- Installing patched binaries for $FW..."
  mkdir -p "$MODPATH/system/framework" \
           "$MODPATH/system/priv-app/PackageInstaller" \
           "$MODPATH/system/system_ext/priv-app/DroidTvSettings"

  cp -f "$MODPATH/fw_patches/$FW/services.jar" \
        "$MODPATH/system/framework/services.jar" || abort "! Failed to copy services.jar"
  cp -f "$MODPATH/fw_patches/$FW/PackageInstaller.apk" \
        "$MODPATH/system/priv-app/PackageInstaller/PackageInstaller.apk" || abort "! Failed to copy PackageInstaller.apk"
  cp -f "$MODPATH/fw_patches/$FW/DroidTvSettings.apk" \
        "$MODPATH/system/system_ext/priv-app/DroidTvSettings/DroidTvSettings.apk" || abort "! Failed to copy DroidTvSettings.apk"
else
  ui_print "- No pre-patched system binaries for $BUILD_ID; installing universal fixes only."
  # Remove the placeholder PackageInstaller/DroidTvSettings dirs (including their .replace
  # markers) so stock system APKs remain active when no matching fw_patches exist.
  rm -rf "$MODPATH/system/priv-app/PackageInstaller" \
         "$MODPATH/system/system_ext/priv-app/DroidTvSettings"
fi

# Remove unused firmware binaries so zero extra files remain
rm -rf "$MODPATH/fw_patches"

# Systemlessly patch /vendor/lib/libwvhidl.so so mediashell (running in u:r:priv_app:)
# passes Widevine signRSA caller check required for Cast JWT auth & screen casting.
WV_REL="vendor/lib/libwvhidl.so"
WV_DST="$MODPATH/system/$WV_REL"
MP=$(magisk --path 2>/dev/null || true)
if [ -n "$MP" ] && [ -f "$MP/.magisk/mirror/$WV_REL" ]; then
  WV_SRC="$MP/.magisk/mirror/$WV_REL"
else
  WV_SRC="/$WV_REL"
fi

if [ -f "$WV_SRC" ]; then
  GREP_BIN="/system/bin/grep"
  [ -x "$GREP_BIN" ] || GREP_BIN="grep"
  WV_OFFS=$("$GREP_BIN" -boa 'mediashell_app' "$WV_SRC" 2>/dev/null | cut -d: -f1)
  if [ -n "$WV_OFFS" ]; then
    mkdir -p "$(dirname "$WV_DST")"
    if cp -f "$WV_SRC" "$WV_DST"; then
      WV_PATCHED=0
      for OFF in $WV_OFFS; do
        CUR=$(dd if="$WV_DST" bs=1 skip="$OFF" count=15 2>/dev/null | tr '\0' '@')
        if [ "$CUR" = "mediashell_app@" ]; then
          printf 'u:r:priv_app:\000\000' | dd of="$WV_DST" bs=1 seek="$OFF" conv=notrunc 2>/dev/null
          NEW=$(dd if="$WV_DST" bs=1 skip="$OFF" count=15 2>/dev/null | tr '\0' '@')
          if [ "$NEW" = "u:r:priv_app:@@" ]; then
            WV_PATCHED=$((WV_PATCHED + 1))
          fi
        fi
      done
      if [ "$WV_PATCHED" -gt 0 ]; then
        ui_print "- Patched libwvhidl.so for Cast signRSA / screen casting ($WV_PATCHED match)."
      else
        ui_print "- Warning: Failed to verify libwvhidl.so patch; skipping."
        rm -f "$WV_DST"
      fi
    else
      ui_print "- Warning: Failed to copy $WV_SRC; skipping Cast patch."
    fi
  elif "$GREP_BIN" -q 'u:r:priv_app:' "$WV_SRC" 2>/dev/null; then
    mkdir -p "$(dirname "$WV_DST")"
    cp -f "$WV_SRC" "$WV_DST" && \
      ui_print "- Preserved existing patched libwvhidl.so for Cast signRSA."
  else
    ui_print "- libwvhidl.so does not need Cast signRSA patch; skipping."
  fi
fi

# Auto-fix MGM (MindTheGapps) module if installed
. "$MODPATH/fix_mgm.sh"

# Pin Google Play services + Play Store to the MGM-bundled Android TV builds and
# stop the store's own updater from replacing them with phone builds. The phone
# Play Store crashes on this TV with "GMS compliance not supported on this form
# factor" and blocks Google sign-in. Done at install so the first boot is safe;
# service.sh re-asserts it on every boot.
if command -v pm >/dev/null 2>&1; then
  for gpkg in com.google.android.gms com.android.vending; do
    pm uninstall-system-updates "$gpkg" >/dev/null 2>&1 || true
  done
  for gcomp in \
    com.android.vending/com.google.android.finsky.recoverymode.safeselfupdate.SafeSelfUpdateService \
    com.android.vending/com.google.android.finsky.services.PackageUpdateService \
    com.android.vending/com.google.android.finsky.installservice.DevTriggeredUpdateService
  do
    pm disable "$gcomp" >/dev/null 2>&1 || true
  done
  appops set com.android.vending RUN_IN_BACKGROUND ignore 2>/dev/null || true
  appops set com.android.vending RUN_ANY_IN_BACKGROUND ignore 2>/dev/null || true
  ui_print "- Pinned Google Play services / Play Store to the bundled TV builds."
fi

# Replace U-Boot odm_ext splash logo if present (JMSB200A reads
# /mnt/vendor/odm_ext/logo_files/bootup.bmp). Preserved from the stb-flasher base module.
ODM_LOGO="/mnt/vendor/odm_ext/logo_files/bootup.bmp"
if [ -f "$MODPATH/bootup.bmp" ] && [ -f "$ODM_LOGO" ]; then
  if [ ! -f /data/adb/odm_ext_bootup_stock.bmp ]; then
    cp -f "$ODM_LOGO" /data/adb/odm_ext_bootup_stock.bmp 2>/dev/null || true
    chmod 0644 /data/adb/odm_ext_bootup_stock.bmp 2>/dev/null || true
  fi
  if mount -o rw,remount /mnt/vendor/odm_ext 2>/dev/null; then
    cp -f "$MODPATH/bootup.bmp" "$ODM_LOGO" && \
      chown 0:0 "$ODM_LOGO" && \
      chmod 0644 "$ODM_LOGO" && \
      sync && \
      ui_print "- Updated U-Boot splash logo ($ODM_LOGO)"
    mount -o ro,remount /mnt/vendor/odm_ext 2>/dev/null || true
  else
    ui_print "! Could not remount /mnt/vendor/odm_ext rw; keeping existing splash logo."
  fi
fi
rm -f "$MODPATH/bootup.bmp"

# Clear package cache, dalvik cache for patched/bundled APKs & framework, and overlay idmaps so Android re-scans them
ui_print "- Clearing package_cache & overlay idmaps..."
rm -rf /data/system/package_cache/*
rm -f /data/dalvik-cache/*/*services.jar* \
      /data/dalvik-cache/*/*JioBtAudioHelper* \
      /data/dalvik-cache/*/*PackageInstaller* \
      /data/dalvik-cache/*/*DroidTvSettings*
rm -f /data/resource-cache/*DoubleTapHomeOverlay* /data/resource-cache/*TvSettingsOverlay*

set_perm_recursive "$MODPATH" 0 0 0755 0644
[ -f "$WV_DST" ] && chcon u:object_r:vendor_file:s0 "$WV_DST" 2>/dev/null || true
set_perm "$MODPATH/fix_mgm.sh" 0 0 0755
set_perm "$MODPATH/post-fs-data.sh" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
