# AGENTS.md — Jio STB JMSB200A (`24.2.61`) Verified Setup & Guardrails

This document records the exact, verified configuration, conservative workflow, and hard-won guardrails for the **Jio STB `JMSB200A` (`MSTB`)** running firmware **`JioSTB-JMSB200A-24.2.61`** (Android 11, ASB `2024-02-05`, active slot `_a`).

---

## 1. Current Device Configuration

- **Bootloader & SELinux:** `ro.boot.vbmeta.device_state=unlocked` (`orange`), `getenforce=Permissive`
- **Root:** **Magisk `v31.1`** (`31.1:MAGISK:R`) flashed to `boot_a` only (`boot_b` untouched stock)
- **Backups (`backup_24.2.61/`):** SHA-256 verified stock `boot_a.img`, `boot_b.img`, `vbmeta_a.img`, `vbmeta_b.img`, `env.img`, plus `magisk_patched_boot_a.img`
- **Magisk Modules:**
  - `MGM` — Built from `MindTheGapps-11.0.0-arm-ATV` via `MagiskGAppsMaker` template (`MGM-MindTheGapps-11.0.0-arm-ATV.zip`, downloaded on demand by Step 7 from the v1.0.0 GitHub release)
  - `jio-fixes` (`v1.2`) — Auto-fixes `MGM` (`GoogleServicesFramework` moved to `/product/priv-app`, GSF XML merged, 32-bit `lib/arm/*.so` extracted, `package_cache` cleared), enforces the Jio/vendor debloat list, applies AppOps hardening at boot, re-enables TCP ADB on every boot (toggle + port only, no key baked in), pins the Jio heartbeat gate off and drops `com.jio.remote.btserver`'s network by UID. Skips `services.jar`, `PackageInstaller.apk`, and `DroidTvSettings.apk` on `24.2.61`.
- **ADB persistence:** `jio-fixes` re-applies `adb_enabled=1` and `service.adb.tcp.port=5555` then restarts `adbd` on every boot, so `adb connect <IP>:5555` works after a normal reboot with no TV interaction. No key is baked in — each PC still gets the "Allow USB debugging" prompt. Since the module lives in `/data` and `/system` is dm-verity locked, a factory reset still requires the Step 1 Ethernet unlock.
- **Home Launcher:** **ATV Launcher Pro** (`ca.dstudio.atvlauncher.pro/ca.dstudio.atvlauncher.screens.launcher.LauncherActivity`) set as default Home, with `READ_EXTERNAL_STORAGE`, `WRITE_EXTERNAL_STORAGE`, `MANAGE_EXTERNAL_STORAGE=allow`, and `LauncherNotificationListenerService` enabled.
- **Google Apps & Voice:**
  - `com.google.android.katniss` updated via Play Store (`7.55.87+964183260.01`)
  - `/data/adb/modules/jio-fixes/system/usr/keylayout/Vendor_057a_Product_00ad.kl` maps `key 217   ASSIST` (native BLE mic works without `MicBridge`)
- **Keyboard / IME:** **Gboard** (`com.google.android.inputmethod.latin/com.android.inputmethod.latin.LatinIME`) enabled & set as default, with `show_ime_with_hard_keyboard=1`.
- **Android TV Remote Service:** `com.google.android.tv.remote.service` disabled (`disabled-user`) and hidden via `/data/adb/modules/jio-fixes/system/product/priv-app/AtvRemoteService/.replace`.
- **Magisk `.replace` Overlays (Safe Set Only):**
  - `/data/adb/modules/jio-fixes/system/priv-app/JioLauncher/.replace`
  - `/data/adb/modules/jio-fixes/system/priv-app/JioSTBInactivityTimer/.replace`
  - `/data/adb/modules/jio-fixes/system/priv-app/JioRcuUpdate/.replace` (removed from `service.sh` `pm enable` loop)
  - `/data/adb/modules/jio-fixes/system/product/priv-app/AtvRemoteService/.replace`
- **Disabled via `pm disable-user --user 0` (NOT `.replace`d):**
  - OTA / remote command: `com.jio.httpupdate`, `com.jio.usbupdate`, `com.jio.tr069client`, `com.rjil.jio.stb.commandreceiver`, `com.jio.universalsetup`
  - Voice / vendor UI: `com.android.app.jio.voiceassist`, `com.google.android.tungsten.setupwraith`, `com.droidlogic.mictoggle`
  - Jio bloat: `com.jio.product.exploremyremote`, `com.omni.sci`, `com.jio.jiosmartsecurityserver`, `com.omni.touchclient`, `com.android.talkback`, `com.netflix.partnertoken`, `com.reverie.swalekh.abctv`, `com.omni.simplesetup`, `com.jio.stbwidget`, `com.jio.controlcentre`, `com.jio.stb.tifextn`, `com.rjl.mobileremote.receiver`, `com.jio.dialserver`, `com.jio.stb.catv`, `com.jiostb.fti`, `com.media.jio.sso.stb`
  - Background/telemetry/app-store slop: `com.jio.store`, `com.jio.screensaver`, `com.jio.stb.hotellauncher`, `com.jio.appoptimizer`, `com.jio.backgroundscheduler`, `com.jio.smartmemorymanager`, `com.jio.systemstats`, `com.jio.bioscopecontentservice`, `com.jio.adc.aka`, `com.jio.adc.embedded`, `com.jio.stb.remotediagnose`, `com.jio.stbadservice`, `com.rjil.podlogservice`, `com.aksys.jiogamepad`, `com.teamviewer.quicksupport.addon.jio_stb`
- **AppOps hardening (`service.sh` §7):** `READ/WRITE_CONTACTS`, `READ/WRITE_CALL_LOG`, `READ/SEND/RECEIVE_SMS`, `GET_USAGE_STATS` and `READ_PHONE_STATE` are forced to `ignore` on every Jio/vendor package that must stay installed. `RECORD_AUDIO`, `CAMERA`, `FINE/COARSE_LOCATION` and `SYSTEM_ALERT_WINDOW` are deliberately left at default so the BLE remote's mic, BT scanning and pairing dialogs keep working. `pm revoke` is not usable for this: preinstalled priv-app grants are **system-fixed** and are rejected even for root (`Non-System UID cannot revoke system fixed permission`).
- **Uninstalled (`/data/app`):** `com.jio.media.livetv`, `com.jio.media.jiotvplus`, and the **real YouTube TV app**
  `com.google.android.youtube.tv` — that package name is then re-used by the ATV SmartTube bridge
  (`tools/ATV_SYTV_Bridge.apk`, §4). End state: real YouTube gone, bridge installed.
- **Also disabled:** `com.rjil.jiobtsetting` (Jio's own Bluetooth-settings UI — ATV Settings does BT pairing)
  and `com.rjil.jiostbsetting` (Jio settings ContentProvider — ATV Settings does not use it)
- **Kept Enabled (Protected Hardware/Settings Stack):**
  - `com.jio.remote.btserver`, `com.iwedia.bluetoothconnectionservice`, `com.jio.sdk`, `com.jio.stb.jioservice`
  - `com.jio.doubletaphome.overlay`, `com.jio.overlay.common`, `com.jio.stb.bluetooth.profile.overlay`, `com.jio.stb.settings.provider.overlay`, `com.jio.tvsettings.overlay`

---

## 2. Reproducible Menu Workflow (`JIO_STB_MENU.bat`)

Run **`JIO_STB_MENU.bat`** (which executes `scripts/jio_stb_menu.sh`):

1. **Unlock ADB (Step 1):** Built-in Direct Ethernet (`192.168.10.1` + `eth_dhcp_dns.py` + GenieACS + `pass_front.py` + `stage1.sh` from `tools/unlock-toolkit`) or an external captive-lab kit. On success the PC Ethernet adapter is **automatically restored to DHCP** and the Windows firewall profiles are turned back **on** (`eth_net.ps1 -Action restore`); the menu then auto-discovers the box on `:5555`.
2. **Unlock Bootloader (Step 2):** Run `BootEnv set lock 10100000` via `CVE-2024-31317`, verify `hidden_api_blacklist_exemptions` is deleted (`null`), then `adb reboot recovery` and perform **Wipe data/factory reset** with a USB keyboard.
3. **Re-enable ADB & Set SELinux Permissive (Steps 3–4):** Re-run Direct Ethernet ADB unlocker, freeze Jio OTA, then run `BootEnv set EnableSelinux permissive`, verify `hidden_api_blacklist_exemptions == null`, and reboot (`getenforce` = `Permissive`).
4. **Backup & Magisk Setup (Step 5):** With SELinux `Permissive`, pull `boot_a`, `boot_b`, `vbmeta_a`, `vbmeta_b`, and `env` via `rootshell2.jar` (`dd`) into `backups/` with SHA-256 verification. Install `Magisk.apk` and `MaterialFiles.apk`, grant storage permissions, and patch `/sdcard/Download/boot_stock.img` in Magisk on TV.
5. **Flash Patched Boot (Step 6):** Verify `magisk_patched-*.img` is exactly `67108864` bytes (64 MB), flash **only** to active slot `/dev/block/by-name/boot<slot>` via `rootshell2.jar`, reboot, grant `Shell` root in **Magisk → Superuser**, and verify `su -c id` (`uid=0`).
6. **Post-Setup (Step 7):** Install `atv_launcher_pro.apk` & set as default Home, apply safe `pm disable-user` debloat (including Jio Launcher), **replace the real YouTube TV app with the ATV SmartTube bridge** (same package name, so voice search opens SmartTube), flash `MGM.zip` then `jio-fixes.zip`, hide `JioRcuUpdate` & `AtvRemoteService` via `.replace`, and enable `Gboard` (`show_ime_with_hard_keyboard=1`).

> Large assets (`Magisk`, `MaterialFiles`, `MGM`, `ATV_SYTV_Bridge`, `smarttube`, launcher, Gboard,
> Katniss, curated apps) are **not committed**. The step that is about to install one calls
> `ensure_asset`, which downloads `https://github.com/tro6/flash-tool/releases/download/v1.0.0/<file>`
> into `tools/` with no checksum check and reuses a non-empty local copy on later runs
> (`ASSET_BASE_URL=` overrides the mirror). An app already on the box is not downloaded again
> unless that step's re-install prompt is answered yes. Spotify and Aerial Views are opened
> in the Play Store on the TV (option **P**), not downloaded. Option **K** downloads
> `tvkeys.apk` from that release and installs it, then pushes `tools/keys.conf`
> (default layout, or after `tvkeys learn` and a local edit).
> `tools/jio-fixes.zip` is likewise not committed: `ensure_jio_fixes_zip` builds it from `magisk-module/`
> whenever the zip is missing or older than the sources, so the flashed module always matches the repo.
> `.gitignore` excludes `tools/*.apk`, `tools/*.apkm`, `tools/*.zip` and `logs/`.

---

## 3. Critical Safety Guardrails (Do Not Violate)

- **Never leave `hidden_api_blacklist_exemptions` non-null across a reboot** — causes an immediate Zygote bootloop.
- **Never use `adb wait-for-device` with Wi-Fi ADB** — always reconnect explicitly with `adb connect <IP>:5555` after `adb reboot`.
- **Never `.replace` the 21 Jio `/system/priv-app/` directories blindly** — hiding them via `.replace` breaks the BLE remote's `aml_alsa_input_read` voice stream; keep them as `disabled-user` instead.
- **Never flash `boot.img` across different firmwares or slots** — always pull and patch the target box's own active slot `boot_<slot>.img` and verify it is `67108864` bytes before `dd`.
- **Never relock the bootloader** while Magisk or any modified image is flashed (causes AVB brick; burn mode is disabled).

---

## 4. Voice Search → SmartTube Bridge (`ATV_SYTV_Bridge.apk`)

> **Addendum.** Sections 1–3 above are unchanged. This section only appends the extra step that makes the
> remote's voice search open SmartTube instead of the (uninstalled) YouTube TV app.

- **APK (downloaded on demand):** `ATV_SYTV_Bridge.apk` — `1,422,056` bytes, fetched into `tools/` from
  `https://github.com/tro6/flash-tool/releases/download/v1.0.0/ATV_SYTV_Bridge.apk` only when the
  bridge is about to be installed. The menu does not hash-check it.
- **Origin:** official SmartTube README link `https://kutt.to/stn_bridge_atv` (ATV bridge by `yuliskov`)
- **Installed identity:** package `com.google.android.youtube.tv`, `versionName=3.4`, `versionCode=44`,
  `minSdk=17`, `targetSdk=36`, single component
  `com.google.android.youtube.tv/com.liskovsoft.amazonsmartyoutubetv.LauncherBridgeActivity`
- **Why it spoofs the YouTube package:** `com.google.android.katniss` (Google TV voice search) resolves
  voice results against the **YouTube TV** package. Real YouTube TV is uninstalled in workflow step 6, so
  this stub is installed under that exact package name and immediately forwards the incoming intent to
  SmartTube (`org.smarttube.stable`, or `org.smarttube.beta`).
- **It is not YouTube.** 1.4 MB, one `classes.dex`, **zero requested permissions** (in particular no
  `android.permission.INTERNET`), no native libs, no network URLs — it cannot play or fetch video, it only
  fires an intent at SmartTube. The "YouTube" branding is only a package-name/icon stub.

### 4.1 Prerequisites

1. SmartTube installed — `org.smarttube.stable` (downloaded on demand as `smarttube_stable.apk`,
   `35,393,792` bytes, only when it is not already installed; the menu installs it, or by hand
   after the download: `adb install -r tools\smarttube_stable.apk`).
2. Real `com.google.android.youtube.tv` uninstalled — the menu does this for you in **Step 7**
   (`ensure_youtube_bridge`: `pm uninstall --user 0 com.google.android.youtube.tv`, then re-install the bridge).
   Doing it by hand is still fine; if the real app is still present the bridge refuses to install
   (signature/package conflict).

### 4.2 Install (over network ADB)

```bat
adb connect <BOX_IP>:5555
adb devices            :: must show "<BOX_IP>:5555  device"
adb install -r tools\ATV_SYTV_Bridge.apk
:: -> Performing Streamed Install / Success
```

### 4.3 Verify

```bat
adb shell pm list packages -f | findstr /i "youtube.tv"
adb shell dumpsys package com.google.android.youtube.tv | findstr /i "versionName codePath"

:: forwarding test: the bridge must hand off to SmartTube's BrowseActivity
adb shell am start -a android.intent.action.VIEW -d https://www.youtube.com -p com.google.android.youtube.tv
adb shell dumpsys activity activities | findstr mResumedActivity
:: expected: org.smarttube.stable/com.liskovsoft.smartyoutubetv2.tv.ui.browse.BrowseActivity
```

Then press/hold the remote mic and say **"youtube &lt;query&gt;"** (e.g. "youtube cute cats"). On some boxes you must say the word
"youtube" explicitly for `katniss` to route the query through the bridge.

### 4.4 Known side effect

- This build also declares `MAIN` + `LEANBACK_LAUNCHER`, so a **"YouTube" tile shows up in ATV Launcher Pro**
  (tapping it just opens SmartTube). Hide/remove the tile if unwanted — but do **not** disable or uninstall
  the package, or voice search routing breaks again.

### 4.5 Rollback

```bat
adb uninstall com.google.android.youtube.tv
```

---

## 5. Snappy — responsiveness pack (`magisk-module-snappy/` + `scripts/tune_stb.ps1`)

> **Addendum.** Sections 1–4 are unchanged. This section records the extra tuning applied on top of them.

### 5.1 Measured baseline (this box, `24.2.61`, before tuning)

| Metric | Value |
|---|---|
| RAM | 1990 MB total, **90–137 MB free**, ~200 MB swap in use |
| Load average | ~5.0 on 4 cores |
| Animation scales | `1.0` / `1.0` / `null` |
| `cached_apps_freezer` | `null` (disabled) |
| Top PSS | Play Store **202 MB**, Spotify 122 MB, ATV Launcher 101 MB, GMS 76 MB, `katniss` 74 + 72 MB |
| Display | 1920×1080 @ 59.94 Hz — already optimal, nothing to gain |
| `com.google.android.tv.remote.service` | **running (19 MB)** — see 6.1 |

### 5.2 What the module does (userland only)

1. `window/transition/animator_duration_scale` → `0`
2. `cached_apps_freezer` → `enabled` (Android 11: background apps are **frozen, not killed**, so they resume instantly and the box stops thrashing its 2 GB — frozen apps keep their state, so Spotify background playback keeps working)
3. One-shot AOT compile (`cmd package compile -m speed -f`) of `ca.dstudio.atvlauncher.pro`, `org.smarttube.stable`, `com.google.android.katniss`, `com.google.android.inputmethod.latin`, `com.android.tv.settings` — guarded by `/data/adb/snappy_aot_v1`
4. `pm trim-caches 4096M`

### 5.3 Deliberately NOT done

- **No `/sys` and no `/proc` writes.** `read_ahead_kb`, `scaling_min_freq`, `vm.*` are read-only in this kernel/su namespace and were dropped on purpose: zero chance of touching kernel or system state.
- **No CPU governor change** (stays `schedutil`), no thermal/power risk.
- **Nothing disabled, uninstalled or background-restricted.** No `appops`, no `force-stop`, no `.replace` additions.
- No `fstrim` / `bg-dexopt-job` scheduling.

### 5.4 Files

| Path | Purpose |
|---|---|
| `magisk-module-snappy/module.prop` | module metadata |
| `magisk-module-snappy/service.sh` | late_start: boot wait → animations, freezer, AOT, trim |
| `magisk-module-snappy/uninstall.sh` | restores animation scales + freezer |
| `scripts/tune_stb.ps1` | stages those 3 files into `/data/adb/modules/snappy` over ADB **and** runs the service immediately (`-SkipCompile`, `-Revert`) |

No zip is shipped or built for snappy: `tune_stb.ps1` pushes the three source files straight into the
module directory, so there is nothing to flash and nothing stale to keep in sync.

There is **no `post-fs-data.sh`** on purpose: nothing runs before Zygote, so boot cannot be affected.

### 5.5 Apply / revert

```powershell
# apply now + persist across boots
powershell -ExecutionPolicy Bypass -File .\scripts\tune_stb.ps1

# skip the one-shot AOT compile
powershell -ExecutionPolicy Bypass -File .\scripts\tune_stb.ps1 -SkipCompile

# undo everything and remove the module
powershell -ExecutionPolicy Bypass -File .\scripts\tune_stb.ps1 -Revert
```

Alternative: push the three files by hand to `/data/adb/modules/snappy/` (the script does exactly that).

### 5.6 Verify

```bat
adb shell settings get global cached_apps_freezer     :: enabled
adb shell settings get global window_animation_scale  :: 0
adb shell su -M -c /data/local/tmp/snappy_check.sh    :: module + perms
adb shell cat /data/local/tmp/snappy.log              :: module log
```

### 5.7 Result after applying

- Free RAM **90 MB → 238 MB immediately, 376 MB after the AOT compile settled**, animations `0 / 0 / 0`, freezer `enabled` (the Google TV Remote service is left enabled — see 6.1)
- **Reboot once** to activate the cached-app freezer (it is read at framework start)

### 5.8 Three ADB gotchas learned the hard way

- **`adb shell` strips inner double quotes.** `su -c "a; b; c"` runs only `a` as root and everything after the first `;` as the unprivileged `shell` user — which looks like "root is denied". Always push a script and call it as a single token: `adb shell su -M -c /data/local/tmp/script.sh`.
- **Plain Magisk `su` gets a mount namespace where `/proc/sys` and `/sys` are read-only.** `su -M` (mount master) is required for those paths — another reason the pack avoids them entirely.
- **Magisk `su` blocks on backgrounded subshells that inherit its IPC FDs (`fd 3+`).** Running `service.sh` over `adb shell su ...` hung for 330s on the post-boot Play Store `sleep` loop even with `0/1/2` redirected. Background subshells in `magisk-module-snappy/service.sh` now close `3>&-`..`9>&-` with `</dev/null >/dev/null 2>&1` and `trap '' HUP`, and live runs pass `SNAPPY_NOW=1` to skip the boot delay and stop Play Store immediately.

---

## 6. Loose ends closed on this box (2026-12-02)

### 6.1 `com.google.android.tv.remote.service` — found live, then re-enabled on request

The documented `.replace` overlay cannot hide it because on this box it is installed as a **`/data/app`** copy (Play-updated), not `/product/priv-app`. It was found running (~19 MB) and was briefly disabled with:

```bat
adb shell pm disable-user --user 0 com.google.android.tv.remote.service
adb shell am force-stop com.google.android.tv.remote.service
```

**Reverted on 2026-12-02 at the user's request** — the package is enabled again and no longer appears in `pm list packages -d`:

```bat
adb shell pm enable com.google.android.tv.remote.service
:: enabled=1, absent from "pm list packages -d"
```

So the "disabled-user" note in section 1 does **not** apply to this box for this package. Do not re-disable it unless the Google TV Remote service is specifically unwanted.

### 6.2 `com.rjil.jiostbsetting` is debloated on purpose

The Jio settings ContentProvider `com.rjil.jiostbsetting` is part of the debloat list on
this setup (ATV Settings does not use it) and the BLE remote / Settings keep working:

- `scripts/jio_stb_menu.sh` → `DISABLE_PKGS` (applied by Step 7), not in `CRITICAL_PKGS`;
- `magisk-module/service.sh` → in the boot-time **disable** loop (durable across reboots);
- verifiers (`jio_stb_menu.sh` Step V and `scripts/verify_all.sh`) expect it **disabled or
  absent**, exactly like `com.rjil.jiobtsetting`; an enabled state is the failure;
- option **B** (rollback) still re-enables it deliberately (`ROLLBACK_PKGS`).

### 6.3 YouTube stub tile visibility

The ATV bridge declares `MAIN` + `LEANBACK_LAUNCHER`, so it shows as a "YouTube" tile. Toggle it **without** touching the package:

**ATV Launcher Pro → gear icon → Launcher Settings → Hidden Apps → tick/untick "ATV SmartTube Bridge"**

This is a launcher preference only. **Never** `pm disable`/`pm uninstall` `com.google.android.youtube.tv` — that is the bridge that makes voice search open SmartTube (section 4).

