#!/system/bin/sh
# snappy v1.0 - restore stock settings when the module is removed.
LOG=/data/local/tmp/snappy.log
echo "--- snappy uninstall $(date) ---" >> "$LOG" 2>/dev/null

settings put global window_animation_scale 1     2>/dev/null
settings put global transition_animation_scale 1 2>/dev/null
settings put global animator_duration_scale 1    2>/dev/null
settings put global cached_apps_freezer default  2>/dev/null

rm -f /data/adb/snappy_aot_v1 2>/dev/null
echo "[snappy] reverted" >> "$LOG" 2>/dev/null
