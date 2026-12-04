# Firmware Differences: `24.1.39` vs `25.1.9` (JMSB200A)

Both firmware builds run on the same **Jio JMSB200A** hardware (Android TV 11). **Apply all fixes in this repo regardless of which firmware you are on** — the only things that must be built per firmware are `boot.img` and the three patched system binaries (`services.jar`, `PackageInstaller.apk`, `DroidTvSettings.apk`).

---

## Summary Matrix

| Component / Fix | `24.1.39` | `25.1.9` | Notes |
|---|---|---|---|
| **`boot.img` (Magisk root)** | **Firmware-specific** | **Firmware-specific** | Never flash `boot.img` across firmwares or slots. Always pull and patch the target box's own `boot_<slot>.img`. |
| **`services.jar`, `PackageInstaller.apk`, `DroidTvSettings.apk`** | **Firmware-specific** | **Firmware-specific** | Different builds/byte sizes between `24.1.39` and `25.1.9`. Pull from your own box and apply the same [Smali patches](smali_patches.md). |
| **Provisioning flags (`user_setup_complete`, `device_provisioned`, `tv_user_setup_complete`)** | **Apply** | **Apply** | `user_setup_complete=0` occurs whenever initial setup (e.g., Wi-Fi/FTI) was skipped before debloating; setting all three to `1` is safe and needed on both. |
| **Inactivity timer (`jio_inactivity_config` + disable + `.replace`)** | **Apply** | **Apply** | Inactivity timer settings exist in Jio Settings on both firmwares; apply all layers regardless of firmware (harmless if the APK is absent). |
| **Katniss (Google app)** | Older bundled version (`4.9.0`) | Newer bundled version (`7.55+`) | If mic/voice search ignores `KEYCODE_ASSIST`, update Katniss via Play Store / Aurora Store. |
| **Settings → Google Assistant crash** | **Apply** | **Apply** | Disabling `com.android.app.jio.voiceassist` fixes it on both. |
| **`voice_recognition_service` fix (`service.sh`)** | **Apply** | **Apply** | Both need `voice_recognition_service` pointed at `KatnissRecognitionService`. |
| **9 Jio hardware packages allowlist** | **Same** | **Same** | Never disable `com.jio.remote.btserver`, `com.jio.sdk`, or the overlays on either firmware. |
| **Overlays, `bootanimation.zip`, `keylayout`, `system.prop`, `post-fs-data.sh`** | **Universal** | **Universal** | Static RROs (`DoubleTapHomeOverlay.apk`, `TvSettingsOverlay.apk`), bootanim, keylayout, and props work identically on both. |
| **MindTheGapps (`MGM`) fixes** | **Same** | **Same** | Moving GSF to `/product/priv-app` and extracting `armeabi-v7a` `.so` libs into `lib/arm/` applies to both. |
