#!/system/bin/sh
# Early, reset-surviving outbound Jio endpoint guard.
# Runs from the Magisk ramdisk at boot_completed; repeats once after package
# services have settled so package UIDs are available.
# Hostname blocklist matches the normal jio-fixes module.
LOG=/data/local/tmp/boot_payload.log
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
  service check package 2>/dev/null | grep -q found && break
  sleep 1
done
mkdir -p /data/local/tmp 2>/dev/null
touch "$LOG" 2>/dev/null
log() { echo "$(date '+%Y-%m-%d %H:%M:%S') network-guard: $*" >>"$LOG" 2>/dev/null; }

# This ramdisk script also runs on an ordinary reboot after option X. Do not
# rely on the data-resident jio-fixes module being rebuilt/reinstalled by X:
# the payload remains installed across ordinary boots, while the module may be
# an older build. Disable update/control clients here as well as in the module.
# universalsetup is intentionally excluded because the saved IR-learning flow
# uses it; commandreceiver and the OTA/TR-069 clients are separately disabled.
for pkg in \
  com.jio.httpupdate \
  com.jio.usbupdate \
  com.jio.tr069client \
  com.jio.stb.rcuupdate \
  com.jio.rcuupdate \
  com.rjil.jio.stb.commandreceiver \
  com.jio.store \
  com.jio.yt
do
  if pm list packages 2>/dev/null | grep -qx "package:$pkg"; then
    if pm list packages -d 2>/dev/null | grep -qx "package:$pkg"; then
      log "$pkg already disabled"
    else
      DISABLE_RESULT=$(pm disable-user --user 0 "$pkg" 2>&1)
      if pm list packages -d 2>/dev/null | grep -qx "package:$pkg"; then
        log "disabled $pkg: $DISABLE_RESULT"
      else
        log "WARN: $pkg still enabled after disable-user: $DISABLE_RESULT"
      fi
    fi
  fi
done

# Block endpoint resolution before userspace Jio clients start. Do not append
# to /system/etc/hosts: it is read-only on this box. Bind-mount the exact hosts
# file baked from magisk-module/system/etc/hosts into this boot's mount namespace.
HOSTS=/system/etc/hosts
HOSTS_SRC="$(dirname "$0")/jio-hosts"
if [ -s "$HOSTS_SRC" ] && [ -e "$HOSTS" ]; then
  HOSTS_READY=1
  for domain in \
    jiodeviceheartbeat-v4.jio.com \
    jiodeviceheartbeat-v6.jio.com \
    dev-jiodeviceheartbeat-v4.jio.com \
    dev-jiodeviceheartbeat-v6.jio.com \
    acs.oss.jio.com \
    iotacs.jioconnect.com \
    auth.push.jio.com \
    ndelivery.push.jio.com
  do
    grep -qE "^[[:space:]]*0\.0\.0\.0[[:space:]]+$domain([[:space:]]|$)" "$HOSTS" 2>/dev/null || HOSTS_READY=0
  done
  if [ "$HOSTS_READY" -eq 1 ]; then
    log "Jio hostname blocks already present in $HOSTS"
  elif mount -o bind "$HOSTS_SRC" "$HOSTS" 2>/dev/null; then
    log "bound baked Jio hostname blocklist over $HOSTS"
  else
    log "WARN: could not bind baked hostname blocklist over $HOSTS; per-package egress rules are checked separately"
  fi
else
  log "WARN: baked jio-hosts file or $HOSTS is missing; per-package egress rules are checked separately"
fi

# Drop outbound traffic for Jio update/control/telemetry clients by UID. No
# hard-coded IPs: these services use changing endpoints/CDNs, while UID rules
# reliably cover their traffic and cannot accidentally block shared IP tenants.
for pkg in \
  com.jio.httpupdate \
  com.jio.usbupdate \
  com.jio.tr069client \
  com.jio.stb.rcuupdate \
  com.jio.rcuupdate \
  com.rjil.jio.stb.commandreceiver \
  com.jio.stb.jioservice \
  com.jio.store \
  com.jio.yt \
  com.jio.appoptimizer \
  com.jio.backgroundscheduler \
  com.jio.systemstats \
  com.jio.bioscopecontentservice \
  com.jio.adc.aka \
  com.jio.adc.embedded \
  com.jio.stb.remotediagnose \
  com.jio.stbadservice \
  com.rjil.podlogservice
do
  UID=$(dumpsys package "$pkg" 2>/dev/null | sed -n 's/.*userId=\([0-9]*\).*/\1/p' | head -1)
  case "$UID" in
    ''|*[!0-9]*) log "WARN: could not resolve UID for $pkg; no per-package IP rule added"; continue ;;
  esac
  if iptables -C OUTPUT -m owner --uid-owner "$UID" -j DROP 2>/dev/null; then
    log "IPv4 egress drop already active for $pkg uid=$UID"
  elif iptables -I OUTPUT 1 -m owner --uid-owner "$UID" -j DROP 2>/dev/null; then
    log "installed IPv4 egress drop for $pkg uid=$UID"
  else
    log "WARN: failed to install IPv4 egress drop for $pkg uid=$UID"
  fi
  if ip6tables -C OUTPUT -m owner --uid-owner "$UID" -j DROP 2>/dev/null; then
    log "IPv6 egress drop already active for $pkg uid=$UID"
  elif ip6tables -I OUTPUT 1 -m owner --uid-owner "$UID" -j DROP 2>/dev/null; then
    log "installed IPv6 egress drop for $pkg uid=$UID"
  else
    log "WARN: failed to install IPv6 egress drop for $pkg uid=$UID"
  fi
done
log "guard pass complete"
if [ "${1:-}" != "--retry" ]; then
  sleep 25
  exec /system/bin/sh "$0" --retry
fi
