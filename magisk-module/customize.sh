#!/system/bin/sh
# customize.sh — Runs during Magisk module installation
# 1. Installs matching pre-patched system binaries for 24.1.39 / 25.1.9 if present,
#    or falls back cleanly to universal fixes on other firmwares without aborting.
# 2. Auto-fixes an installed MGM (MindTheGapps) Magisk module if present:
#    - Moves GoogleServicesFramework to /product/priv-app/ + merges privapp-permissions
#    - Extracts 32-bit lib/armeabi-v7a/*.so into lib/arm/ for GmsCore, Cast, Katniss, Play Store

BUILD_ID=$(getprop ro.build.display.id)
ui_print "- Detected firmware: $BUILD_ID"

FW=""
case "$BUILD_ID" in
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
  ui_print "- (Optional) Patch your own services.jar/PackageInstaller/DroidTvSettings per docs/smali_patches.md."
  rm -rf "$MODPATH/system/priv-app/PackageInstaller" \
         "$MODPATH/system/system_ext/priv-app/DroidTvSettings"
fi

# Remove unused firmware binaries so zero extra files remain
rm -rf "$MODPATH/fw_patches"

# Auto-fix MGM (MindTheGapps) module if installed
for MGM_DIR in /data/adb/modules/MGM /data/adb/modules_update/MGM; do
  [ -d "$MGM_DIR/system" ] || continue
  ui_print "- Found MGM module at $MGM_DIR; applying JMSB200A GApps fixes..."

  # Move GoogleServicesFramework from system_ext/priv-app to product/priv-app
  GSF_SRC="$MGM_DIR/system/system_ext/priv-app/GoogleServicesFramework/GoogleServicesFramework.apk"
  GSF_DST_DIR="$MGM_DIR/system/product/priv-app/GoogleServicesFramework"
  if [ -f "$GSF_SRC" ] && [ ! -f "$GSF_DST_DIR/GoogleServicesFramework.apk" ]; then
    mkdir -p "$GSF_DST_DIR"
    mv "$GSF_SRC" "$GSF_DST_DIR/GoogleServicesFramework.apk"
    rmdir "$MGM_DIR/system/system_ext/priv-app/GoogleServicesFramework" 2>/dev/null || true
    ui_print "  + Moved GoogleServicesFramework to /product/priv-app"
  fi

  # Merge GSF privapp-permissions into product XML
  SE_XML="$MGM_DIR/system/system_ext/etc/permissions/privapp-permissions-google-se.xml"
  P_XML="$MGM_DIR/system/product/etc/permissions/privapp-permissions-google-p.xml"
  if [ -f "$SE_XML" ] && [ -f "$P_XML" ] && ! grep -q 'package="com.google.android.gsf"' "$P_XML"; then
    GSF_BLOCK=$(sed -n '/<privapp-permissions package="com.google.android.gsf">/,/<\/privapp-permissions>/p' "$SE_XML")
    if [ -n "$GSF_BLOCK" ]; then
      awk -v block="$GSF_BLOCK" '/<\/permissions>/ { print block } { print }' "$P_XML" > "${P_XML}.tmp" && \
        mv "${P_XML}.tmp" "$P_XML"
      chmod 644 "$P_XML"
      ui_print "  + Merged GSF privapp-permissions into product XML"
    fi
  fi

  # Extract 32-bit armeabi-v7a .so libs into lib/arm/ for GmsCore, Cast, Katniss, Play Store
  if command -v unzip >/dev/null 2>&1; then
    for APP in PrebuiltGmsCorePano AndroidMediaShell Katniss Tubesky; do
      APP_DIR="$MGM_DIR/system/product/priv-app/$APP"
      APK="$APP_DIR/$APP.apk"
      if [ -f "$APK" ] && [ -z "$(ls -A "$APP_DIR/lib/arm" 2>/dev/null)" ]; then
        mkdir -p "$APP_DIR/lib/arm"
        unzip -oq -j "$APK" "lib/armeabi-v7a/*.so" -d "$APP_DIR/lib/arm/" 2>/dev/null || true
        chmod 755 "$APP_DIR/lib" "$APP_DIR/lib/arm" 2>/dev/null || true
        chmod 644 "$APP_DIR/lib/arm/"*.so 2>/dev/null || true
        ui_print "  + Extracted 32-bit lib/arm/*.so for $APP"
      fi
    done
  fi
done

# Replace U-Boot odm_ext splash logo if present (JMSB200A reads /mnt/vendor/odm_ext/logo_files/bootup.bmp)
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

# Clear package cache so Android re-scans patched system APKs
ui_print "- Clearing package_cache..."
rm -rf /data/system/package_cache/*

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/post-fs-data.sh" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
