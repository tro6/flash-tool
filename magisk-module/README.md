# Jio JMSB200A Fixes — Hybrid (v1.3)

Magisk module for the Jio JMSB200A Android TV STB. This build uses **jio-fixes-current v1.2 as the base**
and selectively integrates features from **jio-fixes-new v1.29**.

Supported firmware: `23.1.11`, `24.1.39`, `25.1.9` (pre-patched binaries in `fw_patches/`), with a
universal fallback for other builds.

## What is preserved from `jio-fixes-current`

- Existing TV keylayout / stock remote mapping (`Vendor_2717_Product_32b9.kl`) — unchanged.
- Existing boot animation (`system/media/bootanimation.zip`) — unchanged.
- Current Google Assistant / Katniss voice setup and grants — unchanged.
- TCP ADB on boot, Jio heartbeat gate, BTRemoteServer iptables drop.
- AppOps permission hardening and the aggressive debloat + package-restore logic.
- Boot-time disable enforcement for `com.jio.store` and `com.jio.yt`, along with the other
  packages in `service.sh`; Bluetooth remote services remain enabled.

## What was merged from `jio-fixes-new`

- Cast/Widevine `signRSA` patch (`libwvhidl.so` → `u:r:priv_app:`).
- Firmware `23.1.11` support and all `fw_patches/` (`23.1.11`, `24.1.39`, `25.1.9`).
- `fix_mgm.sh` shared MGM (MindTheGapps) fixer, used on install and pre-mount.
- `JioBtAudioHelper` app (stock Jio BLE remote BT/IR volume auto-switch) + runtime grants.
- Bluetooth A2DP standby fix (`ro.audio.flinger_standbytime_ms=60000`).
- Dalvik + resource-cache cleanup during install.
- Extra telemetry debloat package disables and Jio endpoint `hosts` blocklist.
- Android error-reporting / activity-logging silencing.
- Extra bloat `.replace` hides (AKA, inputsource, JioAppOptimizer, JioCommandReceiver,
  JioSTBSetup, JioTalkback, PODLogService).
- `stop lnt_dtvkit` for the unused Live TV daemon.

## Intentionally NOT merged

- Airtel / Fire TV / Omni remote support (`Vendor_057a_Product_00b7.kl`, Omni handling in overlay).
- `JioSDKService` `.replace` (current keeps `com.jio.sdk` enabled).
- New boot animation and `DoubleTapHomeOverlay.apk` (would change remote key mappings).
- New debloat of `com.jio.remote.btserver` (current keeps it enabled — it is the BLE remote server).
  `com.jio.stb.jioservice`, `com.jio.stb.rcuupdate` and the duplicate `com.jio.rcuupdate` are **not**
  held back: this module disables all three (see `CHANGELOG.md`).
- New debloat of `com.jio.remote.btserver`, `com.jio.stb.jioservice`, `com.jio.stb.rcuupdate`
  (current keeps these enabled).
- MicBridge accessibility service (explicitly excluded).
- `com.jio.universalsetup` `irlearn.xml` fix (current disables that package outright).

See `CHANGELOG.md` for the full component-by-component list.
