#!/system/bin/sh
# Fix MindTheGapps (MGM) module layout and permissions for Jio STB (32-bit ARM).
# Sourced by both customize.sh (on install) and post-fs-data.sh (before magic_mount,
# in case MGM was installed or updated after jio-fixes).

mgm_log() {
  if command -v ui_print >/dev/null 2>&1; then
    ui_print "$1"
  else
    echo "$1"
    log -t jio-fixes-mgm "$1" 2>/dev/null || true
  fi
}

MGM_CHANGED=0
UNZIP_CMD=""
if command -v unzip >/dev/null 2>&1; then
  UNZIP_CMD="unzip"
elif [ -x /data/adb/magisk/busybox ]; then
  UNZIP_CMD="/data/adb/magisk/busybox unzip"
fi

for MGM_DIR in /data/adb/modules/MGM /data/adb/modules_update/MGM; do
  [ -d "$MGM_DIR/system" ] || continue
  mgm_log "- Found MGM module at $MGM_DIR; applying Jio STB GApps fixes..."

  # Move GoogleServicesFramework from system_ext/priv-app to product/priv-app
  GSF_SRC="$MGM_DIR/system/system_ext/priv-app/GoogleServicesFramework/GoogleServicesFramework.apk"
  GSF_DST_DIR="$MGM_DIR/system/product/priv-app/GoogleServicesFramework"
  if [ -f "$GSF_SRC" ] && [ ! -f "$GSF_DST_DIR/GoogleServicesFramework.apk" ]; then
    mkdir -p "$GSF_DST_DIR"
    mv "$GSF_SRC" "$GSF_DST_DIR/GoogleServicesFramework.apk"
    rmdir "$MGM_DIR/system/system_ext/priv-app/GoogleServicesFramework" 2>/dev/null || true
    MGM_CHANGED=1
    mgm_log "  + Moved GoogleServicesFramework to /product/priv-app"
  fi

  # Merge GSF privapp-permissions into product XML
  SE_XML="$MGM_DIR/system/system_ext/etc/permissions/privapp-permissions-google-se.xml"
  P_XML="$MGM_DIR/system/product/etc/permissions/privapp-permissions-google-p.xml"
  if [ -f "$SE_XML" ] && [ -f "$P_XML" ] && ! grep -q 'package="com.google.android.gsf"' "$P_XML"; then
    GSF_BLOCK=$(sed -n '/<privapp-permissions package="com.google.android.gsf">/,/<\/privapp-permissions>/p' "$SE_XML")
    if [ -n "$GSF_BLOCK" ]; then
      export GSF_BLOCK
      if awk '/<\/permissions>/ { print ENVIRON["GSF_BLOCK"] } { print }' "$P_XML" > "${P_XML}.tmp"; then
        unset GSF_BLOCK
        mv "${P_XML}.tmp" "$P_XML"
        chmod 644 "$P_XML"
        MGM_CHANGED=1
        mgm_log "  + Merged GSF privapp-permissions into product XML"
      else
        unset GSF_BLOCK
        rm -f "${P_XML}.tmp"
      fi
    fi
  fi

  # Extract 32-bit armeabi-v7a .so libs into lib/arm/ for GmsCore, Cast, Katniss, Play Store
  if [ -n "$UNZIP_CMD" ]; then
    for APP in PrebuiltGmsCorePano AndroidMediaShell Katniss Tubesky; do
      APP_DIR="$MGM_DIR/system/product/priv-app/$APP"
      APK="$APP_DIR/$APP.apk"
      STAMP="$APP_DIR/.extracted"
      if [ -f "$APP_DIR/lib/arm/.extracted" ] && [ ! -f "$STAMP" ]; then
        mv "$APP_DIR/lib/arm/.extracted" "$STAMP" 2>/dev/null || true
      fi
      if [ -f "$APK" ] && { [ -z "$(ls -A "$APP_DIR/lib/arm" 2>/dev/null)" ] || [ ! -f "$STAMP" ] || [ "$APK" -nt "$STAMP" ]; }; then
        mkdir -p "$APP_DIR/lib/arm"
        if $UNZIP_CMD -oq -j "$APK" "lib/armeabi-v7a/*.so" -d "$APP_DIR/lib/arm/" 2>/dev/null; then
          touch "$STAMP" 2>/dev/null || true
          chmod 755 "$APP_DIR/lib" "$APP_DIR/lib/arm" 2>/dev/null || true
          chmod 644 "$APP_DIR/lib/arm/"*.so 2>/dev/null || true
          MGM_CHANGED=1
          mgm_log "  + Extracted 32-bit lib/arm/*.so for $APP"
        else
          mgm_log "  ! Failed to extract lib/arm/*.so for $APP; will retry next boot"
        fi
      fi
    done
  fi
done
