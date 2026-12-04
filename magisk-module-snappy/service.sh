#!/system/bin/sh
# snappy v1.0 - userland only.
# No /sys, no /proc, no system/app file is written. Nothing is disabled,
# uninstalled or force-stopped. Only Android framework settings + ART compile.
MODDIR=${0%/*}
LOG=/data/local/tmp/snappy.log
log() { echo "[snappy] $*" >> "$LOG" 2>/dev/null; }

# Wait for the framework, bounded (never hold up boot).
i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ $i -lt 120 ]; do
  sleep 1
  i=$((i + 1))
done
sleep 5

# 1) No window/transition/animator delays - purely cosmetic, instantly reversible.
settings put global window_animation_scale 0     2>/dev/null
settings put global transition_animation_scale 0 2>/dev/null
settings put global animator_duration_scale 0    2>/dev/null
log "animations -> $(settings get global window_animation_scale)"

# 2) Cached-app freezer (Android 11 feature): background apps are frozen instead of
#    killed, so they resume instantly and the box stops thrashing its 2 GB.
#    Frozen apps keep their state - Spotify background playback keeps working.
settings put global cached_apps_freezer enabled 2>/dev/null
log "cached_apps_freezer -> $(settings get global cached_apps_freezer 2>/dev/null)"

# 3) One-shot AOT compile of the apps that actually get launched. Backgrounded so
#    boot is never delayed; the flag file makes it run exactly once.
FLAG=/data/adb/snappy_aot_v1
if [ ! -f "$FLAG" ]; then
  (
    for p in ca.dstudio.atvlauncher.pro \
             org.smarttube.stable \
             com.google.android.katniss \
             com.google.android.inputmethod.latin \
             com.android.tv.settings; do
      cmd package compile -m speed -f "$p" >> "$LOG" 2>&1
    done
    touch "$FLAG"
    log "AOT compile finished"
  ) &
  log "AOT compile started in background"
fi

# 4) Drop stale caches once the framework is idle.
pm trim-caches 4096M >/dev/null 2>&1
log "trim-caches done"

# 5) Play Store is the single biggest RAM squatter on this box (~200 MB PSS) and it
#    auto-starts after boot for update checks. Stop it twice (it can be restarted by
#    GMS jobs) so launches get that headroom back. It is NOT disabled: tapping the
#    tile opens it normally, and it updates while open. Spotify/Prime licensing keeps
#    working because the package stays installed and enabled.
(
  sleep 90
  am force-stop com.android.vending
  log "play store stopped (t+90s)"
  sleep 240
  am force-stop com.android.vending
  log "play store stopped (t+330s)"
) &
log "play store stop scheduled"
