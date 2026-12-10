#!/system/bin/sh
MAGISK_BIN=/debug_ramdisk/magisk
[ -x /data/adb/magisk/magisk ] && MAGISK_BIN=/data/adb/magisk/magisk
[ -x /sbin/magisk ] && MAGISK_BIN=/sbin/magisk
[ -x "$MAGISK_BIN" ] || MAGISK_BIN="$(command -v magisk 2>/dev/null || true)"
[ -x "$MAGISK_BIN" ] || exit 127
exec "$MAGISK_BIN" --install-module /sdcard/MGM.zip
