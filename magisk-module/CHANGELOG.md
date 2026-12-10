# Changelog — jio-fixes hybrid v1.3.2 (versionCode 34)

## Workspace update — keep Jio Store and Jio YT disabled

- Added `com.jio.store` and `com.jio.yt` to the boot-time disable loop and the
  every-boot disabled-state enforcement loop. Removed them from the AppOps list,
  which is reserved for installed packages that remain enabled.
- Added `com.jio.yt` to the menu's normal and reference debloat lists; the menu
  verifier now expects both Jio apps disabled or absent. The stock-Jio rollback
  continues to re-enable Store intentionally.

Base: `jio-fixes-current` v1.2 (versionCode 3)
Source of merged features: `jio-fixes-new` v1.29 (versionCode 31)

## v1.3.2 — Google sign-in fix (bundled TV Play services/Play Store only)

- Pins `com.google.android.gms` (PrebuiltGmsCorePano) and `com.android.vending`
  (Tubesky) to the MGM-bundled Android TV builds. Play Store's Finsky updater was
  replacing them with phone builds within seconds of boot, and the phone store then
  crashed with `IllegalStateException: GMS compliance not supported on this form
  factor`, making Google sign-in impossible.
- Reverts Play-installed updates on install (`customize.sh`) and on every boot
  (`service.sh`), disables Finsky's self-update/triggered-update services, and
  restricts Play Store background execution so the official phone builds cannot be
  installed again. The foreground bundled store still works.

## v1.3.1 corrections (preserve base customizations)

- Restored the base module's custom `system/media/bootanimation.zip` (2.49 MB); v1.3 had
  replaced it with the 485 KB stock animation.
- Restored `bootup.bmp`, empty `system/vendor/etc/bootvideo{,.zip}`, and the ODM splash
  write logic in `customize.sh` (U-Boot logo at `/mnt/vendor/odm_ext/logo_files/bootup.bmp`).
- Baked the BLE voice-key mapping into the module: patched
  `system/usr/keylayout/Vendor_057a_Product_*.kl` (`VOICE_ASSIST → ASSIST`) so the flasher's
  post-install keylayout step survives a module reflash.

## Added

- `fw_patches/23.1.11/` — patched `services.jar`, `PackageInstaller.apk`, `DroidTvSettings.apk`.
- `fw_patches/24.1.39/` and `fw_patches/25.1.9/` — pre-patched binaries from new.
- `fix_mgm.sh` — shared MindTheGapps fixer (GSF move + privapp-permissions merge + 32-bit lib
  extraction with `.extracted` stamps and retry logic).
- `system/app/JioBtAudioHelper/JioBtAudioHelper.apk` + `lib/arm/libirlearn.so`.
- `system/etc/hosts` — blocks `jiodeviceheartbeat-v4/v6`, `dev-jiodeviceheartbeat-*`,
  `acs.oss.jio.com`, `iotacs.jioconnect.com`, `auth.push.jio.com`, `ndelivery.push.jio.com`.
- `system/priv-app/{AKA,inputsource,JioAppOptimizer,JioCommandReceiver,JioSTBSetup,JioTalkback,PODLogService}/.replace`.
- `ro.audio.flinger_standbytime_ms=60000` in `system.prop` (BT A2DP cold-start fix).
- `README.md` (hybrid documentation).

## Modified

- `customize.sh` — now selects `23.1.11` too; applies the Widevine `libwvhidl.so` signRSA patch;
  sources `fix_mgm.sh`; clears package_cache + dalvik-cache (services.jar, JioBtAudioHelper,
  PackageInstaller, DroidTvSettings) + overlay resource-cache; sets exec perms for the new scripts.
- `post-fs-data.sh` — sets bootvideo props (preserved), runs `fix_mgm.sh` before magic_mount and
  clears package_cache when MGM changed, then restarts bootanim.
- `system.prop` — combined: current CEC prop + both bootvideo props + new A2DP standby timeout.
- `service.sh`
  - bounded `sys.boot_completed` wait (300 s) via `pkg_in` helper.
  - current TCP ADB, heartbeat gate, BTRemoteServer iptables, provisioning, voice, CEC/captive,
    inactivity, debloat, restore and AppOps blocks preserved.
  - added `send_action_app_error=0` (global + secure) and `activity_starts_logging_enabled=0`.
  - added Backdrop `active_dream`/`saved_config_dream` only on the non-AerialViews fallback path.
  - added `JioBtAudioHelper` enable/grants/start and `stop lnt_dtvkit`.
  - added telemetry debloat: `com.google.android.feedback`, `com.google.android.syncadapters.calendar`,
    `com.android.providers.calendar`, `com.android.music`.
- `module.prop` — version `v1.3-hybrid` / `versionCode 32`, updated description. `id=jio-fixes` unchanged.

## Intentionally preserved (from current)

- `system/usr/keylayout/Vendor_2717_Product_32b9.kl` — byte-identical, untouched.
- `system/media/bootanimation.zip` — current animation kept exactly (new's 2.17 MB ATV11 zip not used).
- `system/product/overlay/DoubleTapHomeOverlay.apk` — current overlay kept (remote mappings untouched).
- `system/product/overlay/TvSettingsOverlay.apk` — unchanged.
- `system/priv-app/JioSTBInactivityTimer/.replace` — current copy kept.
- Google Assistant / Katniss voice service settings and `RECORD_AUDIO` grant — unchanged.
- Debloat/restore lists: `com.jio.remote.btserver` and `com.jio.sdk` remain enabled.
- `com.jio.stb.jioservice`, `com.jio.stb.rcuupdate` and duplicate `com.jio.rcuupdate` are now
  disabled (removed from the re-enable list) for maximum device independence. The heartbeat
  props and host blocks remain as belt-and-braces.
- `com.jio.universalsetup` is re-enabled and guarded by the `irlearn.xml` (`dbdelete111=true`)
  safeguard so learned IR codes survive first run. `JioBtAudioHelper` keeps the Kehwin SDK,
  `libirlearn.so`, `ir_db` and `GlobalKeyReceiver`.

## Intentionally excluded (from new)

- `Vendor_057a_Product_00b7.kl` (Airtel/Omni BLE remote) and all non-stock remote support.
- `system/priv-app/JioSDKService/.replace` (conflicts with current enabling `com.jio.sdk`).
- New `DoubleTapHomeOverlay.apk` (contains new remote key routing).
- New `bootanimation.zip`.
- Disabling of `com.jio.remote.btserver` (kept enabled for the BT remote).
- MicBridge accessibility service and its configuration.
- One-time `.boot_config_applied` gate (current re-applies settings every boot; preserved).

## Known interaction to watch

- `fw_patches/*/services.jar` comes from `jio-fixes-new` and its GlobalKeyManager routing
  reads `res/xml/global_keys.xml` from the DoubleTapHome overlay. This build keeps the
  **current** overlay (which has no `global_keys.xml`) per the "do not change remote
  mappings" instruction, so the extra F7-F12 shortcut mappings are not added and the
  stock keylayout behaviour is unchanged. Swapping in new's overlay would enable them
  but would also change remote mappings.
- `system/etc/hosts` blocks Jio telemetry/push endpoints. If a Jio service needs
  `auth.push.jio.com` or `ndelivery.push.jio.com` to sign in, remove those two lines.
