#!/system/bin/sh
# Disable Jio's proprietary boot video and restart bootanim so bootanimation.zip plays
# (bootvideo props are also present in system.prop; setting them here preserves the
# current module's early-boot behaviour.)
setprop persist.vendor.media.bootvideo 0
setprop persist.sys.bootvideo 0

MODDIR=${0%/*}

# Fix MGM module layout before Magisk magic_mount in case MGM was installed after jio-fixes
if [ -f "$MODDIR/fix_mgm.sh" ]; then
  . "$MODDIR/fix_mgm.sh"
  [ "${MGM_CHANGED:-0}" = "1" ] && rm -rf /data/system/package_cache/*
fi

# Restart bootanim so Magisk-mounted bootanimation.zip plays
setprop ctl.restart bootanim
