# Smali Patches & MindTheGapps Fixes

Because `services.jar`, `PackageInstaller.apk`, and `DroidTvSettings.apk` are firmware-specific binaries, you should **pull them from your own box** (`adb pull`), decompile with `apktool`, apply the edits below, rebuild, and v3-sign the APKs with `uber-apk-signer`.

Place the patched files into `magisk-module/system/` before zipping and flashing:
- `magisk-module/system/framework/services.jar`
- `magisk-module/system/priv-app/PackageInstaller/PackageInstaller.apk` (with an empty `.replace` file in the same folder)
- `magisk-module/system/system_ext/priv-app/DroidTvSettings/DroidTvSettings.apk` (with an empty `.replace` file in the same folder)

> [!TIP]
> Clear `/data/system/package_cache/*` before rebooting after installing or updating `jio-fixes` so Android re-scans the patched system APKs cleanly.

---

## 1. `PackageInstaller.apk` (1 edit)

Stock Jio firmware suppresses sideloaded APK installs by default.

- **`com/android/packageinstaller/InstallStart.smali`**:
  - Change `mSuppressAppInstall` initialization from `const/4 v0, 0x1` to `const/4 v0, 0x0`.

---

## 2. `services.jar` (10 edits)

Fixes HDMI-CEC volume passthrough, TV-remote-to-STB control, Jio remote mic hijacking, global key swallowing, Google TV phone app remote binding, and system signature verification for patched `DroidTvSettings.apk`.

### HDMI-CEC & Audio Volume
1. **`com/android/server/audio/AudioService.smali` → `passthroughToTv(...)`**:
   - Replace `if-nez v1, :cond_4` (the `hal_param_cec_control_tv=1` gate) with `goto :cond_4` so PCM audio also forwards volume keys to HDMI-CEC.
2. **`com/android/server/audio/AudioService.smali` → `passthroughToTv(...)` (`:cond_4`)**:
   - Check `mHdmiCecEnabled` instead of `mHdmiCecSink` so CEC volume control still works when TV display-status polling hasn't completed after boot.
3. **`com/android/server/audio/AudioService.smali` → `passthroughToTv(...)` (`:cond_f`, `"passthroughToTv cec disabled or tv no support cec!"`)**:
   - Return `0x0` (`const/4 v2, 0x0` / `return v2`) instead of `0x1` so turning **CEC volume control** OFF falls through to Android's local 0–100 `STREAM_MUSIC` volume slider.
4. **`com/android/server/audio/AudioService.smali` → `showPassthroughWarning()V`**:
   - Insert `return-void` at method start to eliminate the *"set up universal remote in settings"* toast.
5. **`com/android/server/hdmi/HdmiCecLocalDevice.smali` → `<init>`**:
   - Change `mIsVolumeOverCecDisabled` from `const/4 v0, 0x1` to `const/4 v0, 0x0`.
6. **`com/android/server/hdmi/HdmiCecLocalDevice.smali` → `handleUserControlPressed(...)`**:
   - Replace Jio's `"Don't process remote control command"` stub with standard AOSP `HdmiCecKeycode.cecKeycodeAndParamsToAndroidKey` + `injectKeyEvent` + `isRepeatableKey` repeat timer so your TV remote controls the STB over HDMI-CEC.

### Remote Keys & Google TV Remote Service
7. **`com/android/server/policy/PhoneWindowManager.smali` → `interceptKeyBeforeQueueing(...)` (`:cond_1b`)**:
   - Replace `if-ne v12, v5, :cond_21` (`0xe7 = KEYCODE_VOICE_ASSIST`) with `goto :cond_21` so Jio's `Jio_Accessories_Vendor_ID_List` + `GlobalKeyManager` check does not hijack the Jio remote's mic button away from Google Assistant.
8. **`com/android/server/policy/GlobalKeyManager.smali` → `handleGlobalKey(...)`**:
   - Return `false` (`0x0`) when `ComponentName.getPackageName()` is `"com.iwedia.ui.rjio.launcher.reliance"` so disabled/uninstalled Jio launcher hotkeys (`F4–F12`, `M`, `U`, `TV`, `HELP`) are not swallowed.
9. **`com/android/server/tv/TvRemoteProviderWatcher.smali` → `<init>`**:
   - Add `"com.google.android.tv.remote.service"` to `mUnbundledServicePackages` so `TvRemoteService` binds `AtvRemoteProviderService` (fixing Google TV phone app remote input and preventing `AtvRemoteService` crashes).

### Signature Bypass for Patched Settings
10. **`com/android/server/pm/PackageManagerServiceUtils.smali` → `verifySignatures(...)`**:
    - Return `false` (`0x0`) when `pkgSetting.name` is `"com.android.tv.settings"`, allowing the patched `DroidTvSettings.apk` to keep `android.uid.system`.

---

## 3. `DroidTvSettings.apk` (6 edits)

Adds the **CEC volume control** toggle and fixes Bluetooth LE accessory/remote pairing.

1. **`res/xml/hdmicec.xml`**:
   - Add `SwitchPreference` `key_cec_volume_control` (**CEC volume control**).
2. **`com/android/tv/settings/tvoption/HdmiCecFragment.smali`**:
   - Initialize `key_cec_volume_control` from `Settings.Global.hdmi_cec_volume_control_enabled` in `onCreatePreferences` and persist toggles in `onPreferenceTreeClick`.
3. **`com/android/tv/settings/util/bluetooth/BluetoothScanner$Receiver.smali` → `IntentFilter` & `onReceive(...)`**:
   - Also listen for `android.bluetooth.device.action.NAME_CHANGED`, and only show unnamed (`getName() == null`) BLE devices by MAC address when `EXTRA_RSSI >= -85` dBm so distant beacons don't clutter the list.
4. **`com/android/tv/settings/accessories/InputDeviceCriteria.smali` → `isMatchingDeviceClass(...)`**:
   - Return `1` for any `0x500` (`PERIPHERAL`) device class.
5. **`com/android/tv/settings/accessories/BluetoothDevicePairer.smali` → `getBluetoothConnector()`**:
   - Fall back to `BluetoothInputDeviceConnector` (`:cond_0`) when `BluetoothClass` is `null` or not `0x400`/`0x500` so third-party BLE HID remotes can pair.
6. **`com/android/tv/settings/util/bluetooth/BluetoothDeviceCriteria.smali` → `isMatchingDevice(...)`**:
   - Allow `BluetoothClass == null`, `0`, or `0x1f00` (`UNCATEGORIZED`) so BLE devices aren't filtered out before appearing in **Add accessory**.

---

## 4. MindTheGapps (`MGM`) Module Fixes

If you use `MagiskGAppsMaker` with `MindTheGapps-11.0.0-arm-ATV`, apply these fixes inside the `MGM` Magisk module before/after flashing:

1. **Prevent SetupWraith black screen & fix Home key:**
   ```sh
   pm disable com.google.android.tungsten.setupwraith
   settings put secure tv_user_setup_complete 1
   ```
2. **Make `GoogleServicesFramework` (`com.google.android.gsf`) a proper `/product/priv-app`:**
   - Move `GoogleServicesFramework.apk` from `MGM/system/system_ext/priv-app/GoogleServicesFramework/` to `MGM/system/product/priv-app/GoogleServicesFramework/`.
   - Append the `<privapp-permissions package="com.google.android.gsf">` block from `MGM/system/system_ext/etc/permissions/privapp-permissions-google-se.xml` into `MGM/system/product/etc/permissions/privapp-permissions-google-p.xml`.
3. **Extract missing 32-bit `lib/armeabi-v7a/*.so` libraries into `lib/arm/`** for all 4 `MGM` priv-apps:
   - `PrebuiltGmsCorePano` (fixes `NativeCrypto.SSL_CTX_new` crash)
   - `AndroidMediaShell` (Google Cast)
   - `Katniss` (Google Assistant)
   - `Tubesky` (Google Play Store)
