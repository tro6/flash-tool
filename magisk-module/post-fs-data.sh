#!/system/bin/sh
# Disable Jio's proprietary boot video and restart bootanim so bootanimation.zip plays
setprop persist.vendor.media.bootvideo 0
setprop persist.sys.bootvideo 0
setprop ctl.restart bootanim
