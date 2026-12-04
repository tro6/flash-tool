# Jio STB JMSB200A — Complete Beginner-Friendly Setup & Fix Guide

Turn a locked **Jio Set-Top Box (`JMSB200A`)** into a clean, working **Android TV** box (with working Home button, Voice/Mic button, Google Play Store, HDMI-CEC, Bluetooth remote pairing, and no 28-minute sleep popup).

Tested on both firmware **`24.1.39`** and **`25.1.9`**.

---

## Before You Start: What You Need

- A **Windows, Mac, or Linux computer** on the same Wi-Fi/network as your Jio box
- A **USB keyboard** (needed once during Factory Reset)
- `adb` (Android Platform Tools) installed on your computer
- Patience — follow the phases **in exact order**

---

## The Big Picture (All 8 Steps)

> **Short answer:** Flashing `MGM` (GApps) + `jio-fixes.zip` gets you 90% of the way, **but** you still need the steps before Magisk (unlock ADB, unlock bootloader, SELinux permissive, root `boot.img`) and a couple of quick ADB commands after (freezing Jio OTA updates, setting your default launcher, and optional Play Store updates).

Here is the complete order from a brand-new stock box:

1. **Unlock ADB** (built-in Direct Ethernet unlocker, or an external captive-lab kit)
2. **Unlock Bootloader & Factory Reset** (bundled `tools/unlock-toolkit`)
3. **Unlock ADB again** (after reset) **+ freeze Jio OTA updates**
4. **Set SELinux to Permissive & Root with Magisk** (bundled `tools/unlock-toolkit`)
5. **Install your own Home Launcher** (so you have a home screen when Jio's launcher is hidden)
6. **Flash 2 Magisk Zips** (`MGM` GApps first, then **`jio-fixes.zip`** from this repo)
7. **Run final ADB commands** (set default launcher, optional debloat)
8. **Reboot & enjoy** (optionally update Google app & install Android TV Remote from Play Store)

---

## Step-by-Step Walkthrough

### Step 1 — Unlock ADB on Your Stock Box
Use the built-in **Direct Ethernet** unlocker (menu → **1** → **[1]**), or any external captive-lab kit:
- **Direct Ethernet (recommended):** connect a LAN cable straight from your PC to the STB, keep the STB off the internet, and the tool runs a local DHCP/DNS + TR-069 lab for you. When the unlock finishes it **restores your PC Ethernet adapter to DHCP and turns the Windows firewall back on automatically**.
- **External kit:** run its `UNLOCK_ADB_WIFI.bat` / `UNLOCK_ADB_ETHERNET.bat` (Windows) or `mac_captive_lab.py` + `mock_acs_universal.py` (Mac/Linux). Put the kit in `../captive-lab`, `../jiostb` or `~/Downloads` and the menu will find it.
- Once done, accept the **"Allow USB debugging"** popup on your TV screen.
- Test from your computer:
  ```bash
  adb connect YOUR_BOX_IP:5555
  adb -s YOUR_BOX_IP:5555 shell echo ok   # should print: ok
  ```

---

### Step 2 — Unlock Bootloader & Factory Reset
Use the bundled **`tools/unlock-toolkit`** (menu → **2**):
1. Unlock the bootloader:
   ```bash
   tools/unlock-toolkit/unlock.sh unlock
   ```
2. Reboot to recovery and **Wipe data / factory reset** (plug in a USB keyboard to navigate the recovery menu):
   ```bash
   adb -s YOUR_BOX_IP:5555 reboot recovery
   ```

---

### Step 3 — Unlock ADB Again & Freeze Jio Updates
After the factory reset, ADB is turned off again:
1. Run Step 1 again (Direct Ethernet) to re-enable ADB.
2. Freeze Jio's OTA updaters so Jio can never auto-update the box and take away ADB/root (menu → **3** disables `com.jio.httpupdate`, `com.jio.usbupdate` and `com.rjil.jio.stb.commandreceiver`).

---

### Step 4 — Set SELinux Permissive & Install Magisk (Root)
Using the bundled **`tools/unlock-toolkit`** (menu → **4**):
1. Set SELinux to Permissive and reboot:
   ```bash
   tools/unlock-toolkit/unlock.sh selinux
   # wait for box to reboot, then check:
   adb -s YOUR_BOX_IP:5555 shell getenforce   # should print: Permissive
   ```
2. Back up your box's stock `boot.img` using `tools/unlock-toolkit/pull_boot.sh` (note your active slot with `getprop ro.boot.slot_suffix`, e.g. `_a` or `_b`).
   > **Warning:** Never flash a `boot.img` from another box or firmware. Always use your own box's `boot.img`.
3. Install the **Magisk APK** on the box (`adb install Magisk.apk`) and a file manager (like Material Files) so Magisk can pick `boot_stock.img`.
4. Open **Magisk → Install → Select and Patch a File** → pick your `boot_stock.img`.
5. Flash the patched `magisk_patched-*.img` back to `/dev/block/by-name/boot<slot>` using `rootshell2.jar` (`dd`) from `tools/unlock-toolkit`, then reboot.
6. **Grant root to ADB Shell:** Open **Magisk → Superuser** → tap `+` → menu → enable **Show system apps** and **Show core apps** → find **`Shell`** (`com.android.shell`) and toggle it ON.
   - Verify on your computer:
     ```bash
     adb -s YOUR_BOX_IP:5555 shell su -c id   # should print: uid=0(root)
     ```

---

### Step 5 — Install a Home Launcher (Important!)
`jio-fixes.zip` hides the stock Jio launcher. **Install your preferred Android TV launcher now** (e.g., Projectivy Launcher, FLauncher, CleanYourTV, etc.) before flashing `jio-fixes.zip`:
```bash
adb -s YOUR_BOX_IP:5555 install your-launcher.apk
```

---

### Step 6 — Flash the 2 Magisk Zips (GApps + `jio-fixes.zip`)
1. **First, flash GApps (`MGM`):**
   - The menu (Step 7) downloads `MGM-MindTheGapps-11.0.0-arm-ATV.zip` on demand from the
     [release page](https://github.com/tro6/flash-tool/releases/tag/v1.0.0). Doing it by hand: download
     that zip (`MindTheGapps-11.0.0-arm-ATV`, built with `MagiskGAppsMaker`) and flash it.
   - Flash it in **Magisk → Modules → Install from storage** (**do not reboot yet**).
2. **Second, flash `jio-fixes.zip` — it is built from `magisk-module/`, not committed:**
   - The menu builds it automatically (`ensure_jio_fixes_zip`) and then flashes it in Step 7.
   - To do it by hand, build the zip from the module sources first:
     ```bash
     cd magisk-module && python -m zipfile -c ../jio-fixes.zip . && cd ..
     ```
     (or `zip -qr ../jio-fixes.zip .`; `module.prop` and `META-INF/` must sit at the zip root).
   - Flash it in **Magisk → Modules → Install from storage** (or via ADB):
     ```bash
     adb -s YOUR_BOX_IP:5555 push jio-fixes.zip /sdcard/
     adb -s YOUR_BOX_IP:5555 shell su -c 'magisk --install-module /sdcard/jio-fixes.zip'
     ```
3. **Now reboot:**
   ```bash
   adb -s YOUR_BOX_IP:5555 reboot
   ```

#### What `jio-fixes.zip` does for you automatically
- **Auto-fixes `MGM` (GApps):** Moves `GoogleServicesFramework` to `/product/priv-app/`, merges its permissions XML, and extracts the 32-bit `lib/arm/*.so` libraries needed so Play Services, Play Store, Google Cast, and Assistant don't crash.
- **Patches system binaries (on `24.1.39` & `25.1.9`):** Installs firmware-matched `services.jar`, `PackageInstaller.apk`, and `DroidTvSettings.apk` (fixes HDMI-CEC volume, TV remote control of the box, sideloading, BLE remote pairing, mic key routing, and Android TV Remote Service binding) and clears `package_cache`. On any other firmware, it skips those 3 binaries cleanly and still applies all universal fixes.
- **Fixes core bugs on every boot (`service.sh`):**
  - Fixes **Home button** (`user_setup_complete=1`, `device_provisioned=1`, `tv_user_setup_complete=1`)
  - Fixes **Mic / Voice button** (`voice_interaction_service`, `assistant`, and `voice_recognition_service` → Google Katniss + `RECORD_AUDIO` permission)
  - Fixes **Settings → Google Assistant crash** (disables `com.android.app.jio.voiceassist`)
  - Disables Jio's own settings/BT UIs (`com.rjil.jiostbsetting`, `com.rjil.jiobtsetting`) — ATV Settings replaces both
  - Stops the **28-minute sleep popup** (disables `com.jiostb.inactivitytimer` + hides APK + sets timeout to `0`)
  - Disables `SetupWraith` (prevents black screen after GApps) and `com.droidlogic.mictoggle`
  - Turns on **HDMI-CEC**, disables captive portal popups, sets Google Backdrop screensaver, and keeps the 9 critical Jio hardware/Bluetooth remote packages enabled
  - Replaces Jio's boot video with a clean boot animation and mutes the wake chime

---

### Step 7 — Final Manual Commands (After Reboot)
Once your box boots back up, run these quick commands from your computer (or ask an AI agent with ADB access to run them):

1. **Set your installed launcher as the default Home screen:**
   ```bash
   # Replace with your launcher's package/activity (example: Projectivy or CleanYourTV)
   adb -s YOUR_BOX_IP:5555 shell cmd package set-home-activity com.your.launcher/.MainActivity
   ```
2. **(Optional) Disable remaining Jio media/telemetry bloat & verify everything:**
   ```bash
   git clone https://github.com/shivamk11/jio-stb-jmsb200a-fixes
   cd jio-stb-jmsb200a-fixes
   # No IP to edit: the scripts use the first connected adb device.
   # (Optional) BOX_IP=192.168.x.y:5555 ./scripts/apply_all_fixes.sh
   chmod +x scripts/apply_all_fixes.sh scripts/verify_all.sh
   ./scripts/apply_all_fixes.sh
   ./scripts/verify_all.sh
   ```
   *(If you already ran `1CLICK_POST_ADB_SETUP` in Step 3, you can just run `./scripts/verify_all.sh` to confirm all checks pass.)*

---

### Step 8 — Optional Play Store / Community Extras
Everything core now works. If you want these extras:
- **Update Google App (`Katniss`)** from Play Store (especially on `24.1.39`, where the bundled v4.9.0 is old and ignores the mic key until updated).
- **Android TV Remote Service** (`com.google.android.tv.remote.service`): install/update from Play Store if you want to control the box from the Google TV app on your phone (`jio-fixes.zip` already enables the system binding for it).
- **MicBridge** (`dev.dedsec.micbridge`): if your remote's mic button still needs key interception in third-party apps, install MicBridge — `jio-fixes.zip` automatically enables its Accessibility service on boot.
- **Gboard**: the menu runner (`Step 7`) downloads `com.google.android.inputmethod.latin.apkm` on demand,
  installs it, enables it and sets it as the default keyboard (`show_ime_with_hard_keyboard=1`). It only re-installs when you
  explicitly say yes; if the package is already on the box it is left alone.
- **YouTube → SmartTube bridge**: `Step 7` (and `Step 8` of the menu) uninstalls the real YouTube TV app and installs
  the ATV bridge (`ATV_SYTV_Bridge.apk`, downloaded on demand) under the same package name (`com.google.android.youtube.tv`), so the remote's voice
  search opens SmartTube. Real YouTube does not survive the swap; the bridge is a 1.4 MB intent forwarder with no
  permissions and no network access. See `AGENTS.md` §4 for verification and rollback.

---

## Menu-driven runner (bash)

`scripts/jio_stb_menu.sh` walks the whole chain — ADB unlock → bootloader unlock →
factory reset → SELinux permissive → partition backup → Magisk → modules → voice
bridge → tuning — from one numbered menu, with the safety gates enforced in code.

```bash
# Linux / macOS / WSL / Git Bash
./scripts/jio_stb_menu.sh

# non-interactive helpers
./scripts/jio_stb_menu.sh --status     # device + pre-flight report
./scripts/jio_stb_menu.sh --verify     # pass/fail audit
./scripts/jio_stb_menu.sh --paths      # show detected adb / repo / kit paths
```

On Windows, double-click **`JIO_STB_MENU.bat`** (it locates Git Bash).

### Downloadable assets (kept out of the repo)

The large APKs/zips are **not committed**. A step downloads a file from the
[`v1.0.0` release](https://github.com/tro6/flash-tool/releases/tag/v1.0.0) into `tools/` only when
that install is about to happen (an app already on the box is left alone unless you
say yes to a re-install). There is no checksum check. A non-empty local copy is reused
next time:

| Step | Downloads |
|---|---|
| Step 5 — backup + Magisk | `Magisk-v31.1.apk`, `MaterialFiles-v1.7.5.apk` |
| Step 7 — post-setup | `atv_launcher_pro.apk`, `com.google.android.inputmethod.latin.apkm`, `com.google.android.katniss.apkm`, `MGM-MindTheGapps-11.0.0-arm-ATV.zip`, `ATV_SYTV_Bridge.apk` |
| Step 8 — voice bridge | `smarttube_stable.apk`, `ATV_SYTV_Bridge.apk` |
| **P** — curated apps | `atv_launcher_pro.apk`, `smarttube_stable.apk`, `aurora_store.apk`, `browsehere.apk`, `nuvio_tv.apk` |
| **K** — configure remote keys | `tvkeys.apk` |

Spotify and Aerial Views are not sideloaded. Option **P** opens each one in the Play Store
on the TV. Option **K** installs `tvkeys.apk`, then either pushes the default `tools/keys.conf`
or lets you learn key names (`adb shell /data/local/tmp/tvkeys/tvkeys learn`), edit
`keys.conf`, and push that file. To use a fork or mirror,
set `ASSET_BASE_URL=https://…/releases/download/v1.0.0` before starting the menu.

`jio-fixes.zip` is the one payload that is **not** downloaded: the module sources live in
`magisk-module/`, and the menu rebuilds the zip from them (`ensure_jio_fixes_zip`) whenever it is
missing or older than the sources — so the flashable module always matches the code in this repo.

What it enforces for you:

- refuses the CVE when the ASB is `>= 2024-06-01` or
  `hidden_api_blacklist_exemptions != null`
- only writes `boot<active_slot>`, only after a `67108864`-byte check, and
  verifies the read-back SHA-256
- never uses `adb wait-for-device` over Wi-Fi (explicit `adb connect` + boot poll)
- refuses to relock while `su` works, and refuses to flash when the size is wrong
- keeps the critical Jio hardware/remote/settings packages enabled during debloat

Optional reference kit: if a reference-kit folder (e.g. `STB-Comprehensive-Guide-main`) sits next to this
repo (or you pass `--ref <dir>` / set `REF_DIR=`), the menu also offers its
direct-Ethernet TR-069 ADB unlock, curated APKs, `backup.atvl` launcher profile
restore, privacy/DNS pack, aggressive debloat profile (root only) and the
rollback package list (menu options **P** = curated apps/privacy pack and **B** = rollback).

---

## Troubleshooting & Reference Docs

| Doc | What's inside |
|---|---|
| [docs/root_causes.md](docs/root_causes.md) | Deep technical explanation of why Home, Mic, Assistant Settings, and the sleep overlay broke |
| [docs/package_allowlist.md](docs/package_allowlist.md) | Which Jio packages **must never be disabled** (or your remote/settings break) vs ~40 safe to disable |
| [docs/smali_patches.md](docs/smali_patches.md) | All 17 Smali edits in `services.jar`, `PackageInstaller.apk`, and `DroidTvSettings.apk` (if you're on a firmware other than `24.1.39` / `25.1.9`) |
| [docs/firmware_differences.md](docs/firmware_differences.md) | Side-by-side comparison of `24.1.39` vs `25.1.9` |
| [docs/vs-upstream-kits.md](docs/vs-upstream-kits.md) | Package & APK differences compared to the upstream ADB-unlock kit |

---

## Credits
- **[krishnasen2401/jiostb](https://github.com/krishnasen2401/jiostb)** — upstream ADB unlocker & `1CLICK_POST_ADB_SETUP`
- **[JFC-Group/Housekeeping-PoC](https://github.com/JFC-Group/Housekeeping-PoC)** — upstream bootloader unlock, SELinux permissive, and `boot.img` root tools (vendored here as `tools/unlock-toolkit`)
