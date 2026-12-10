#!/bin/bash
# =============================================================================
# verify_all.sh — Verify core Android TV fixes on Jio JMSB200A
# =============================================================================

# No hardcoded IP. Use BOX_IP=<ip>:5555 (or BOX_SERIAL=<serial>) to pick a
# device; otherwise the first connected adb device is used.
TARGET="${BOX_SERIAL:-${BOX_IP:-}}"
if [ -z "$TARGET" ]; then
  TARGET="$(adb devices | awk 'NR>1 && $2=="device" {print $1; exit}')"
fi
if [ -z "$TARGET" ]; then
  echo "[!] No ADB device found. Connect the box or set BOX_IP=<ip>:5555."
  exit 1
fi
BOX="adb -s ${TARGET}"

PASS=0; FAIL=0

check() {
  local name="$1" cmd="$2" expected="$3"
  local result
  result=$(eval "$cmd" 2>/dev/null | tr -d '\r')
  if echo "$result" | grep -q "$expected"; then
    echo "  ✅ $name"
    ((PASS++))
  else
    echo "  ❌ $name"
    echo "     Expected to contain: $expected"
    echo "     Got: $result"
    ((FAIL++))
  fi
}

echo "======================================================================"
echo " Verification: Jio JMSB200A core fixes"
echo " Target: ${TARGET}"
echo "======================================================================"

echo ""
echo "--- Fix 1: Home key (provisioning) ---"
check "user_setup_complete=1"  "$BOX shell settings get secure user_setup_complete"  "1"
check "device_provisioned=1"   "$BOX shell settings get global device_provisioned"   "1"

echo ""
echo "--- Fix 2: Mic/voice key (voice services) ---"
check "voice_recognition_service → Katniss" \
  "$BOX shell settings get secure voice_recognition_service" "KatnissRecognitionService"
check "voice_interaction_service → Katniss" \
  "$BOX shell settings get secure voice_interaction_service" "KatnissVoiceInteractionService"
check "assistant → Katniss" \
  "$BOX shell settings get secure assistant" "KatnissVoiceInteractionService"

echo ""
echo "--- Fix 3: Inactivity timer ---"
# Package: either disabled (shows in -d list) or fully hidden by Magisk (not in list at all)
TIMER_DISABLED=$($BOX shell pm list packages -d | grep inactivitytimer || true)
TIMER_ANY=$($BOX shell pm list packages | grep inactivitytimer || true)
if [ -n "$TIMER_DISABLED" ]; then
  echo "  ✅ inactivitytimer — disabled via pm"
  ((PASS++))
elif [ -z "$TIMER_ANY" ]; then
  echo "  ✅ inactivitytimer — hidden by Magisk .replace (best)"
  ((PASS++))
else
  echo "  ❌ inactivitytimer — still ENABLED"
  ((FAIL++))
fi

# Process: must not be running
TIMER_PROC=$($BOX shell ps -A 2>/dev/null | grep inactiv | grep -v grep || true)
if [ -z "$TIMER_PROC" ]; then
  echo "  ✅ inactivitytimer process not running"
  ((PASS++))
else
  echo "  ❌ inactivitytimer still running: $TIMER_PROC"
  echo "     (Reboot required for Magisk .replace to take effect)"
  ((FAIL++))
fi

echo ""
echo "--- Fix 4: Critical Jio hardware packages still enabled ---"
for pkg in \
  com.jio.remote.btserver \
  com.jio.sdk \
  com.jio.doubletaphome.overlay \
  com.jio.overlay.common \
  com.jio.stb.bluetooth.profile.overlay \
  com.jio.stb.rcuupdate \
  com.jio.stb.settings.provider.overlay \
  com.jio.tvsettings.overlay
do
  PRESENT=$($BOX shell pm list packages | grep "^package:${pkg}$" || true)
  DISABLED=$($BOX shell pm list packages -d | grep "^package:${pkg}$" || true)
  if [ -z "$PRESENT" ]; then
    echo "  ⏭  $pkg — not installed here (skipped)"
  elif [ -z "$DISABLED" ]; then
    echo "  ✅ $pkg — enabled"
    ((PASS++))
  else
    echo "  ❌ $pkg — DISABLED (will break remote or settings)"
    ((FAIL++))
  fi
done

echo ""
echo "--- Fix 5: Debloated Jio packages (disabled or absent) ---"
for pkg in \
  com.rjil.jiobtsetting \
  com.rjil.jiostbsetting \
  com.jio.stb.jioservice \
  com.jio.store \
  com.jio.yt
do
  PRESENT=$($BOX shell pm list packages | grep "^package:${pkg}$" || true)
  DISABLED=$($BOX shell pm list packages -d | grep "^package:${pkg}$" || true)
  if [ -z "$PRESENT" ]; then
    echo "  ✅ $pkg — not installed (gone)"
    ((PASS++))
  elif [ -n "$DISABLED" ]; then
    echo "  ✅ $pkg — disabled"
    ((PASS++))
  else
    echo "  ❌ $pkg — still ENABLED"
    echo "     fix: pm disable-user --user 0 $pkg"
    ((FAIL++))
  fi
done

echo ""
echo "--- Magisk module ---"
SVCSH=$($BOX shell su -c 'test -f /data/adb/modules/jio-fixes/service.sh && echo found' 2>/dev/null || true)
if [ "$SVCSH" = "found" ]; then
  echo "  ✅ jio-fixes/service.sh installed"
  ((PASS++))
else
  echo "  ❌ jio-fixes/service.sh not found"
  ((FAIL++))
fi

REPLACE=$($BOX shell su -c 'test -f /data/adb/modules/jio-fixes/system/priv-app/JioSTBInactivityTimer/.replace && echo found' 2>/dev/null || true)
if [ "$REPLACE" = "found" ]; then
  echo "  ✅ jio-fixes .replace file installed"
  ((PASS++))
else
  echo "  ❌ jio-fixes .replace file not found"
  ((FAIL++))
fi

echo ""
echo "======================================================================"
echo " Results: ${PASS} passed, ${FAIL} failed"
if [ "$FAIL" -eq 0 ]; then
  echo " 🎉 All checks passed! Core Android TV functionality restored."
else
  echo " ⚠️  Some checks failed — see above."
fi
echo "======================================================================"
