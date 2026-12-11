# AGENTS.md — Jio STB JMSB200A (`24.2.61`) Verified Setup & Guardrails

This document records the exact, verified configuration, conservative workflow, and hard-won guardrails for the **Jio STB `JMSB200A` (`MSTB`)** running firmware **`JioSTB-JMSB200A-24.2.61`** (Android 11, ASB `2024-02-05`, active slot `_a`).

---

## 1. Current Device Configuration

- **Bootloader & SELinux:** `ro.boot.vbmeta.device_state=unlocked` (`orange`), `getenforce=Permissive`
- **Root:** **Magisk `v31.1`** (`31.1:MAGISK:R`) flashed to `boot_a` only (`boot_b` untouched stock)
- **Backups (`backup_24.2.61/`):** SHA-256 verified stock `boot_a.img`, `boot_b.img`, `vbmeta_a.img`, `vbmeta_b.img`, `env.img`, plus `magisk_patched_boot_a.img`
- **Boot payload (reset survival, §7):** `boot_a` carries `overlay.d/adb_tcp.rc` +
  `overlay.d/sbin/{bootstrap.sh, jio_network_guard.sh, adbkey.pub, jio-fixes-slim.zip, Magisk.apk}`, flashed and
  reboot-verified on 2026-12-10. The first reset-recovery run exposed that its init script could not
  resolve the Magisk CLI and could not write `/system/etc/hosts`; the updated source now embeds the
  CLI and bind-mounts the hosts list, but those additions have not yet been baked to the device. Rollback image:
  `backups/bake_adb_boot/boot_a_pre_20261210_141323.img` (SHA-256 `E1F3F200…`) — the exact
  pre-payload `boot_a`.
- **Magisk Modules:**
  - `MGM` — Built from `MindTheGapps-11.0.0-arm-ATV` via `MagiskGAppsMaker` template (`MGM-MindTheGapps-11.0.0-arm-ATV.zip`, downloaded on demand by Step 7 from the v1.0.0 GitHub release)
  - `jio-fixes` (`v1.2`) — Auto-fixes `MGM` (`GoogleServicesFramework` moved to `/product/priv-app`, GSF XML merged, 32-bit `lib/arm/*.so` extracted, `package_cache` cleared), enforces the Jio/vendor debloat list, applies AppOps hardening at boot, re-enables TCP ADB on every boot (toggle + port only, no key baked in), pins the Jio heartbeat gate off and drops `com.jio.remote.btserver`'s network by UID. Skips `services.jar`, `PackageInstaller.apk`, and `DroidTvSettings.apk` on `24.2.61`.
- **ADB persistence:** `jio-fixes` re-applies `adb_enabled=1` and `service.adb.tcp.port=5555` then restarts `adbd` on every boot, so `adb connect <IP>:5555` works after a normal reboot with no TV interaction. The module itself bakes no key — but the §7 boot payload now seeds **this PC's** key into `/data/misc/adb/adb_keys`, so there is **no approval prompt on this box any more** (before the payload was flashed, each PC got the "Allow USB debugging" prompt once). Since the module lives in `/data` and `/system` is dm-verity locked, a factory reset would still require the Step 1 Ethernet unlock — which is exactly what §7 removes.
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
  - Jio bloat: `com.jio.product.exploremyremote`, `com.omni.sci`, `com.jio.jiosmartsecurityserver`, `com.omni.touchclient`, `com.android.talkback`, `com.netflix.partnertoken`, `com.reverie.swalekh.abctv`, `com.omni.simplesetup`, `com.jio.stbwidget`, `com.jio.controlcentre`, `com.jio.stb.tifextn`, `com.rjl.mobileremote.receiver`, `com.jio.dialserver`, `com.jio.stb.catv`, `com.jiostb.fti`, `com.media.jio.sso.stb`, **`com.jio.stb.jioservice`**
  - Background/telemetry/app-store slop: `com.jio.store`, `com.jio.yt`, `com.jio.screensaver`, `com.jio.stb.hotellauncher`, `com.jio.appoptimizer`, `com.jio.backgroundscheduler`, `com.jio.smartmemorymanager`, `com.jio.systemstats`, `com.jio.bioscopecontentservice`, `com.jio.adc.aka`, `com.jio.adc.embedded`, `com.jio.stb.remotediagnose`, `com.jio.stbadservice`, `com.rjil.podlogservice`, `com.aksys.jiogamepad`, `com.teamviewer.quicksupport.addon.jio_stb`
  - AOSP/Google leftovers (all idle on `24.2.61` — measured 0 MB RSS, disabled purely to shrink the surface): `com.google.android.marvin.talkback` (Google TalkBack; the AOSP `com.android.talkback` is already off), `com.google.android.backdrop` (ambient screensaver — `Aerial Views` is the configured dream), `com.android.musicfx`, `com.android.bluetoothmidiservice`, `com.android.dynsystem`, `com.android.companiondevicemanager`, `com.android.sharedstoragebackup`, `com.android.backupconfirm`, `com.android.wallpaperbackup`, `com.android.htmlviewer`
- **AppOps hardening (`service.sh` §7):** `READ/WRITE_CONTACTS`, `READ/WRITE_CALL_LOG`, `READ/SEND/RECEIVE_SMS`, `GET_USAGE_STATS` and `READ_PHONE_STATE` are forced to `ignore` on every Jio/vendor package that must stay installed. `RECORD_AUDIO`, `CAMERA`, `FINE/COARSE_LOCATION` and `SYSTEM_ALERT_WINDOW` are deliberately left at default so the BLE remote's mic, BT scanning and pairing dialogs keep working. `pm revoke` is not usable for this: preinstalled priv-app grants are **system-fixed** and are rejected even for root (`Non-System UID cannot revoke system fixed permission`).
- **Uninstalled (`/data/app`):** `com.jio.media.livetv`, `com.jio.media.jiotvplus`, and the **real YouTube TV app**
  `com.google.android.youtube.tv` — that package name is then re-used by the ATV SmartTube bridge
  (`tools/ATV_SYTV_Bridge.apk`, §4). End state: real YouTube gone, bridge installed.
- **Also disabled:** `com.rjil.jiobtsetting` (Jio's own Bluetooth-settings UI — ATV Settings does BT pairing)
  and `com.rjil.jiostbsetting` (Jio settings ContentProvider — ATV Settings does not use it)
- **Kept Enabled (Protected Hardware/Settings Stack):**
  - `com.jio.remote.btserver`, `com.iwedia.bluetoothconnectionservice`, `com.jio.sdk`
  - `com.jio.doubletaphome.overlay`, `com.jio.overlay.common`, `com.jio.stb.bluetooth.profile.overlay`, `com.jio.stb.settings.provider.overlay`, `com.jio.tvsettings.overlay`
  - `com.jio.stb.jioservice` is **not** in this group: it is Jio's STB service/telemetry endpoint and is
    deliberately **disabled** (§1 Jio bloat list, `DISABLE_PKGS`, `service.sh` disable loop). ATV Settings
    and the BLE remote do not use it — verified on this box with it off. `service.sh` §11 still AppOps-hardens
    it, which is harmless on a disabled package.

---

## 2. Reproducible Menu Workflow (`JIO_STB_MENU.bat`)

Run **`JIO_STB_MENU.bat`** (which executes `scripts/jio_stb_menu.sh`):

1. **Unlock ADB (Step 1):** Built-in Direct Ethernet (`192.168.10.1` + `eth_dhcp_dns.py` + GenieACS + `pass_front.py` + `stage1.sh` from `tools/unlock-toolkit`) or an external captive-lab kit. On success the PC Ethernet adapter is **automatically restored to DHCP** and the Windows firewall profiles are turned back **on** (`eth_net.ps1 -Action restore`); the menu then auto-discovers the box on `:5555`.
2. **Unlock Bootloader (Step 2):** Run `BootEnv set lock 10100000` via `CVE-2024-31317`, verify `hidden_api_blacklist_exemptions` is deleted (`null`), then `adb reboot recovery` and perform **Wipe data/factory reset** with a USB keyboard.
3. **Re-enable ADB & Set SELinux Permissive (Steps 3–4):** Re-run Direct Ethernet ADB unlocker, freeze Jio OTA, then run `BootEnv set EnableSelinux permissive`, verify `hidden_api_blacklist_exemptions == null`, and reboot (`getenforce` = `Permissive`).
4. **Backup & Magisk Setup (Step 5):** With SELinux `Permissive`, pull `boot_a`, `boot_b`, `vbmeta_a`, `vbmeta_b`, and `env` via `rootshell2.jar` (`dd`) into `backups/` with SHA-256 verification. Install `Magisk.apk` and `MaterialFiles.apk`, grant storage permissions, and patch `/sdcard/Download/boot_stock.img` in Magisk on TV.
5. **Flash Patched Boot (Step 6):** Verify `magisk_patched-*.img` is exactly `67108864` bytes (64 MB), flash **only** to active slot `/dev/block/by-name/boot<slot>` via `rootshell2.jar`, reboot, grant `Shell` root in **Magisk → Superuser**, and verify `su -c id` (`uid=0`).
6. **Post-Setup (Step 7):** Install `atv_launcher_pro.apk` & set as default Home, apply safe `pm disable-user` debloat (including Jio Launcher), **replace the real YouTube TV app with the ATV SmartTube bridge** (same package name, so voice search opens SmartTube), flash `MGM.zip` then `jio-fixes.zip`, hide `JioRcuUpdate` & `AtvRemoteService` via `.replace`, and enable `Gboard` (`show_ime_with_hard_keyboard=1`).
7. **Bake reset-survival payload (option `X`):** runs `scripts/bake_adb_boot.ps1` on the target box, injecting
   `boot-payload/` into the active slot's ramdisk so a factory reset costs ~2 minutes instead of Step 1 again
   (see §7). Also offered as **PHASE 6b** of the guided run (`G`), and checked by option `V`.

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
- **Never let a debloat remove the current Home or the only keyboard.** The stock launcher
  (`com.iwedia.ui.rjio.launcher.reliance`) and the stock IME must stay enabled until the replacement
  (ATV Launcher / Gboard) is installed **and verified active**. On a freshly wiped box with no Wi-Fi
  nothing can install, so a blind debloat leaves a black screen with no way to type a Wi-Fi password.
  Every disable path (`boot-payload/bootstrap.sh`, `magisk-module/service.sh`, the menu, the recovery
  script) now resolves Home/IME at runtime, skips them, and rolls the batch back if either disappears;
  `scripts/fix_home_ime.ps1` restores both on a box that already lost them. See §7.9.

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

---

## 7. Boot-image survival payload (`boot-payload/` + `scripts/bake_adb_boot.ps1`)

> **Addendum.** Sections 1–6 unchanged. This section records what a factory reset really
> destroys, and the payload that is baked into the ramdisk to make a reset cost ~2 minutes.

### 7.1 What a factory reset actually destroys

A recovery `wipe data/factory reset` formats `/data`, `/cache` (and `/metadata`). It does **not**
touch `boot_a`, `boot_b`, `vbmeta`, `super` or the `env` partition. Therefore:

| Item | Lives in | Survives a reset |
|---|---|---|
| Bootloader unlock (`BootEnv set lock 10100000`) | `env` | **yes** |
| SELinux permissive (`EnableSelinux permissive`) | `env` | **yes** |
| Magisk in `boot_a` (`magiskinit`, `overlay.d/sbin/magisk.xz`) | `boot_a` | **yes** |
| Magisk **app** `com.topjohnwu.magisk` | `/data/app` | **no** |
| `magisk.db` (root grants, `su_manager`, denylist) | `/data/adb` | **no** (magiskd recreates the binaries, not the grants) |
| `jio-fixes` / `MGM` / `snappy` modules | `/data/adb/modules` | **no** |
| ADB `:5555`, `adb_enabled`, `adb_keys` | `/data` | **no** |
| ATV Launcher, SmartTube, bridge, tvkeys, Gboard | `/data/app` | **no** |
| `user_setup_complete` / `device_provisioned` | `/data` | **no** (setup gate returns) |

So a reset does **not** send you back to Step 1's exploits — unlock, permissive and the patched
boot are permanent. What dies is `/data`. The payload below rebuilds the parts of `/data` that
matter, from the one partition a reset cannot touch.

### 7.2 What gets baked

`scripts/bake_adb_boot.ps1` injects these into the active slot's ramdisk (`overlay.d`, the
documented Magisk mechanism — magiskinit concatenates `overlay.d/*.rc` after `init.rc` and copies
`overlay.d/sbin/*` into its tmpfs, i.e. `/debug_ramdisk`):

| Ramdisk path | Contents |
|---|---|
| `overlay.d/adb_tcp.rc` | `setprop service.adb.tcp.port 5555` at `early-init`, plus an `adb_bootstrap` oneshot service started at `sys.boot_completed=1` |
| `overlay.d/sbin/bootstrap.sh` | the work, see below |
| `overlay.d/sbin/jio_network_guard.sh` | disables Jio update clients, applies per-UID egress rules, and installs the hostname blocklist |
| `overlay.d/sbin/magisk` | matching `libmagisk.so` extracted from the local APK; invoked by explicit path because init services do not inherit Magisk's shell `PATH` |
| `overlay.d/sbin/jio-hosts` | host list copied from `magisk-module/system/etc/hosts`; the guard bind-mounts it over the read-only system hosts file |
| `overlay.d/sbin/adbkey.pub` | this PC's adb public key (`-NoAdbKey` to omit) |
| `overlay.d/sbin/jio-fixes-slim.zip` | `magisk-module/` **minus** `fw_patches/`, `bootup.bmp`, `system/media/bootanimation.zip`, docs (~1.05 MB). `-NoModule` to omit |
| `overlay.d/sbin/Magisk.apk` | `tools/Magisk-v31.1.apk` (10.7 MB). `-NoApk` to omit |
| `overlay.d/sbin/magisk-env/*` | `busybox`, `magiskboot`, `magiskpolicy`, `magiskinit`, `init-ld`, `util_functions.sh`, `module_installer.sh`, `app_functions.sh`, `boot_patch.sh`, `uninstaller.sh`, `addon.d.sh`, `main.jar` — the files Magisk keeps in `/data/adb/magisk`, extracted from the same APK (~2.6 MB) |

`bootstrap.sh` runs every boot, is fully idempotent, and never aborts the boot:

1. `settings put global adb_enabled 1` + `service.adb.tcp.port 5555` (the port alone does **not**
   start adbd on a blank settings DB — this does);
2. appends the baked key to `/data/misc/adb/adb_keys` (`system:shell 0640`) → no
   "Allow USB debugging?" prompt, ever;
3. `setprop ctl.restart adbd` so the key is loaded immediately;
4. invoke the bundled Magisk CLI by its ramdisk path and upsert `(uid 2000, policy 2, until 0)` →
   `adb shell su` works with no approval tap (a reset leaves `magisk.db` with an empty policy table);
5. `user_setup_complete=1` + `device_provisioned=1` → skips the setup/provisioning gate;
6. applies the **whole** `DISABLE_PKGS` debloat list (voice assist, Jio telemetry, Play-store slop,
   AOSP leftovers …) straight from the ramdisk, so a wipe lands debloated even if the module below
   cannot be installed. Only packages that are present *and* still enabled are touched; one log line
   lists what changed. The stock **Home** and the stock **keyboard** are deliberately not in that
   list and are never removed by it: the loop skips whatever currently answers the Home intent or is
   the default/only IME, and if a batch ever ends with no Home or no IME it re-enables the whole
   batch. See 7.9;
7. **seeds `/data/adb/magisk`** from `overlay.d/sbin/magisk-env` when it is missing. This is what
   makes `magisk --install-module` work on a wiped box: with an empty `/data/adb/magisk` Magisk
   aborts with `Incomplete Magisk install` (see 7.8);
8. the bundled Magisk CLI installs `jio-fixes-slim.zip` when `jio-fixes` is missing **or** when the
   baked `versionCode` differs from the installed one, guarded by the marker
   `/data/adb/.payload_jio_fixes_done` (so a deliberate uninstall stays uninstalled, while a reset —
   which wipes the marker — re-arms it). `customize.sh` still runs, so the Widevine/Cast patch, MGM
   fixer and perms happen exactly as in Step 7;
9. `pm install -r -g Magisk.apk` only if the app is missing, guarded by
   `/data/adb/.payload_magisk_apk_done`;
10. final `ctl.restart adbd`, then the self-heal pass (curl): ATV Launcher, **MGM**, Gboard,
    SmartTube + bridge, tvkeys, BrowseHere, Nuvio, Katniss, and the Play-store picks for
    Spotify/Prime/Netflix/Aerial Views. Launcher/keyboard swaps happen **after** those installs, via
    `swap_home_if_ready` / `swap_ime_if_ready` (see 7.9).

**Not** baked, cannot be: `tools/jio-fixes.zip`'s `fw_patches/` (skipped on `24.2.61` anyway),
`bootup.bmp` (the custom U-Boot splash is already written to `/mnt/vendor/odm_ext`, which survives),
and **MGM** (165 MB — bigger than the whole boot partition). MGM is instead fetched **by the box over
curl** from `https://github.com/tro6/flash-tool/releases/download/v1.0.0/MGM-MindTheGapps-11.0.0-arm-ATV.zip`
(900 s cap, `-f` so an HTML error page is never treated as a zip) and installed with the now-working
`magisk --install-module`. Nothing is taken from the PC: every asset in the `v1.0.0` release
(`atv_launcher_pro`, `ATV_SYTV_Bridge`, `browsehere`, Gboard `.apkm`, Katniss `.apkm`,
`MaterialFiles-v1.7.5`, `nuvio_tv`, `smarttube_stable`, `tvkeys`, `keys.conf`) is curl'd by the box
itself, and the self-heal pass waits up to ~2 minutes for Wi-Fi/DHCP before giving up for that boot.
`aurora_store.apk` is the one deliberate skip (a second store conflicts with Play Store). Module
staging means the Google stack appears one reboot after the payload's first boot.

### 7.3 Apply / revert / verify

```powershell
# from the menu: option X (Steps 8b), or phase 6b of the guided run (G)
./JIO_STB_MENU.bat          # -> X

# manual, same thing (the menu just calls this with -Device <target>)
# build, inject, pull images to backups\bake_adb_boot\, verify — writes nothing
powershell -ExecutionPolicy Bypass -File .\scripts\bake_adb_boot.ps1 -DryRun

# same, then asks you to type 'flash'
powershell -ExecutionPolicy Bypass -File .\scripts\bake_adb_boot.ps1

# minimal payloads
... -NoApk            # 10.7 MB less tmpfs/RAM
... -NoModule         # no module self-reinstall
... -NoAdbKey         # keep the on-screen approval prompt

# remove the whole payload and reflash
powershell -ExecutionPolicy Bypass -File .\scripts\bake_adb_boot.ps1 -Revert
```

The script is two-phase on purpose: it dumps `boot<slot>`, injects, repacks, **round-trip
unpacks the new image and checks every entry + `.backup/.magisk` + `init`**, pulls both images to
`backups\bake_adb_boot\` with SHA-256, and only then writes — with `dd conv=fsync`, a re-read of the
partition and a byte-for-byte compare. It refuses to run unless the bootloader is unlocked, `su`
gives uid 0, the slot suffix is `_a`/`_b`, the dump is exactly `67108864` bytes and the ramdisk
carries the Magisk marker. Two extra gates before the write: the partition must still hash-match the
image it just backed up, and the box refuses to write anything except the exact file whose SHA-256
was pulled to the PC.

Verify after a reboot:

```bat
adb connect <BOX_IP>:5555
adb shell cat /data/local/tmp/boot_payload.log
adb shell su -c 'magisk --sqlite "select uid,policy from policies"'   :: expect 2000|2
adb shell getprop service.adb.tcp.port                                :: 5555
```

### 7.4 Size / RAM

`overlay.d/sbin` is a tmpfs, so every baked byte is RAM. Full payload is about 20.6 MB (1.05 MB module
+ 10.7 MB APK + 0.4 MB Magisk CLI + 2.6 MB `magisk-env` seed + curl/backup.atvl, plus small scripts and
hosts file). The repacked image stays exactly `67108864` bytes (magiskboot pads); the boot partition is
64 MB and the image content is ~39 MB with the full payload, ~28 MB without the APK.

### 7.5 Security trade-off

The baked key is **promptless** and uid 2000 gets **permanent root** — with no app, no tap and no
`/data` state. Anyone who can reach `:5555` on the LAN gets root. Trusted network only, and
`-Revert` when you no longer want it. This deliberately relaxes the "`ro.adb.secure=1` prompt"
model described in section 1.

### 7.6 Verified vs unverified

**Flashed to `boot_a` on 2026-12-10 and verified by a real reboot.**

Pre-flash parity proof (the reason the write is safe): unpacking both the live `boot_a` and the
repacked image gives a **byte-identical kernel** (sha256 `9d461c57…`, 19,972,104 bytes once
decompressed), and `init`, `.backup/.magisk`, `overlay.d/sbin/magisk.xz` and
`overlay.d/sbin/init-ld.xz` are all identical too. The only difference is the five added payload
files. The header's `KERNEL_SZ` changes (8314260 → 8262955) purely because `magiskboot` recompresses
the kernel at a different level — the decompressed bytes are unchanged, which is why that number is
not a red flag.

Verified after the flash + reboot: the init glue fires (`overlay.d/adb_tcp.rc` →
`adb_bootstrap` at `sys.boot_completed=1`), the bootstrap runs from the real runtime path
(`/debug_ramdisk`), the log shows `boot payload done`, ADB is back on `:5555` with
`adb_enabled=1` and **no approval prompt**, and `su -c id` still returns `uid=0`. Earlier, before
the flash: the sqlite upsert lands (`uid=2000|policy=2`); `/data/misc/adb/adb_keys` keeps the key
idempotently; `magisk --install-module jio-fixes-slim.zip` runs `customize.sh` and stages a correct
`modules_update/jio-fixes` (staged copy removed after the test).

**Not** verified: an actual factory reset with the payload flashed. Do one throwaway reset before
depending on it — that is the only way to confirm the reset path end to end. The remaining unknown
is narrow: whether `adb_enabled` coming back as `1` plus the key seed is enough for adbd to listen
on a `/data` that is completely empty at first boot.

### 7.7 Gotcha: `restart` is an init command, not a shell binary

`restart adbd` works inside an `.rc` action but fails from a shell script
(`restart: inaccessible or not found`) — the service is started by init, never by `sh`. From a
script, the equivalent is `setprop ctl.restart adbd`, which works both from a shell and from an
init-started service. `bootstrap.sh` uses only the `ctl.restart` form.

### 7.8 Bug found 2026-12-11: "Incomplete Magisk install" disabled the whole reset path

A factory reset left the box *not* debloated (voice assist, Jio store/telemetry and the rest still
running) and with **no Play Store**: `com.android.vending` was simply absent. Root cause found in the
boot log (`/data/local/tmp/boot_payload.log`):

```
2015-01-01 00:02:45 installing jio-fixes from payload (/debug_ramdisk/jio-fixes-slim.zip)
Incomplete Magisk install
2015-01-01 00:02:45 WARN: magisk --install-module failed
```

`magisk --install-module` (Magisk v31) refuses to run unless `/data/adb/magisk` exists, holds
`util_functions.sh` and has an executable `busybox` there — with `/data` freshly wiped that directory
is **empty** until the Magisk app is opened by hand, so:

- `jio-fixes` never installed ⇒ the 56-package debloat list, AppOps hardening and the `.replace`
  overlays never ran (only the payload's own short list of 8 packages did);
- `MGM` (GApps/Play Store) never installed ⇒ no Play Store, and since the Play-store pick loop is
  gated on `com.android.vending`, no Netflix/Spotify/Prime prompts either;
- the same failure hit the MGM retry inside the self-heal pass, which is why it looked silent.

Fix, both halves already in the scripts above: the payload now **seeds `/data/adb/magisk`** from
`overlay.d/sbin/magisk-env/` before any `--install-module` call, and it applies the **full debloat
list itself**, so it no longer depends on the module to be debloated. `bake_adb_boot.ps1` also falls
back to `/debug_ramdisk/su` and to `magisk-env/magiskboot` so it still works while `/data/adb/magisk`
is empty.

Verified on the live box (before rebaking): seeding those files, then
`/debug_ramdisk/magisk --install-module /debug_ramdisk/jio-fixes-slim.zip` prints
`- Extracting module files … - Done` and stages `modules_update/jio-fixes` instead of aborting.
Not yet verified end-to-end: a real reboot with the new payload (user flashes/reboots by hand).

### 7.9 Bug found 2026-12-11 (2): the debloat removed the Home and the keyboard

The first boot with the new payload on a **freshly reset, still offline** box came up with no
launcher and no on-screen keyboard, i.e. nothing to press and no way to type a Wi-Fi password.

Cause: `bootstrap.sh` applied the whole `DISABLE_PKGS` list at step 6, and
`com.iwedia.ui.rjio.launcher.reliance` was in that list. That is fine in Step 7, where ATV Launcher
has just been installed, but at boot time the replacement only arrives in the *self-heal* pass —
which needs `curl`, i.e. internet, i.e. a Wi-Fi network the user cannot join without the keyboard.
The same "install order" assumption existed in `magisk-module/service.sh`, which disabled the stock
launcher on every boot regardless of what was installed.

Rule now enforced everywhere (`bootstrap.sh`, `service.sh`, the menu's two debloat loops and
`recover_after_factory_reset.sh`):

1. the stock launcher and the stock IME are **not** in the blind list;
2. the list itself is filtered at runtime — nothing that currently answers the Home intent, and
   nothing that is the default or only IME, is ever disabled (`home_pkg`, `ime_pkgs`,
   `keep_home_ime`);
3. the swap is gated: `swap_home_if_ready` re-checks that `cmd package resolve-activity … HOME`
   actually returns `ca.dstudio.atvlauncher.pro` before touching the stock launcher, and
   `swap_ime_if_ready` re-checks that `secure default_input_method` is Gboard before touching the
   stock keyboard; if the check fails the stock package simply stays;
4. if a batch ever ends with no Home or no IME, the whole batch is rolled back (`pm enable`), and a
   final step re-enables the snapshot taken at boot (`final: Home='…' ime='…'` lines in the log);
5. uninstall-era state is recoverable without a re-flash:
   `powershell -ExecutionPolicy Bypass -File .\scripts\fix_home_ime.ps1` re-enables every IME
   package (`ime list -a -s`, disabled ones included) plus the stock launcher, then re-selects
   ATV Launcher / Gboard when they exist.

Reading the payload log after the next reset should show `debloat kept (in use): …`,
`home: ATV Launcher not installed - stock Home kept` and `ime: Gboard not installed - stock
keyboard kept` instead of a dead box.

The guard logic is covered by a local, device-free test:

```bash
bash scripts/tests/test_home_ime_guard.sh
```

It extracts the real debloat/swap block out of `bootstrap.sh` and runs it against stubbed
`pm`/`cmd`/`ime`/`settings`/`ip` commands for four states: fresh offline box (stock Home/IME must
survive), replacements active (stock Home/IME retired), Android rejecting ATV as Home (stock kept),
and a polluted list that names the live Home/IME (guarded). All four pass.



### 7.10 Bug found 2026-12-11 (3): the Home readiness probe could never pass

`bootstrap.sh` and `magisk-module/service.sh` decided "is ATV Launcher the Home?" with

```bash
cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME
```

which answers with the **highest-priority intent filter**, not with the activity the Home button
opens. A Home chosen with `cmd package set-home-activity` lives in the preferred-activities table,
and `resolve-activity` ignores it. On this firmware the stock Jio launcher has `priority=2` and ATV
Launcher `priority=0`, so the probe returned `com.iwedia.ui.rjio.launcher.reliance` **even though
ATV Launcher was selected and `dumpsys package` showed it as the preferred `MAIN` activity with
`mAlways=true`**. Result: `home: Home resolves to 'com.iwedia...' - stock launcher kept` on every
boot, i.e. the guard was safe but permanently unsatisfiable - the stock launcher would never be
retired.

Fix: `home_pkg()` now reads the preferred-activities record first
(`dumpsys package` -> `Preferred Activities User 0:` -> `android.intent.action.MAIN:` -> first
`pkg/cls`) and only falls back to `resolve-activity` when there is no preferred Home. Same probe in
`service.sh` (`_home_pkg`) for §9b and the last-resort restore. Verified on the live box: the new
`home_pkg()` returns `ca.dstudio.atvlauncher.pro` while `resolve-activity` still says the stock
launcher.

Two related fixes in the same pass:

- **`wait_pkg`**: `pm list packages` can still report a package as absent in the same second it was
  installed - seen in `boot_payload.log` as `self-heal installed ca.dstudio.atvlauncher.pro` followed
  one second later by `home: ATV Launcher not installed - stock Home kept`. The swap checks now
  re-read the package list (5 x 2 s) before giving up, and the Home/IME selection is re-verified for
  ~10 s because the preferred-activity write is not visible to `dumpsys` instantly.
- **`unzip_bin()`**: the Gboard/Katniss `.apkm` unpack used a hard-coded
  `/data/adb/magisk/busybox`, which a freshly wiped box does not have yet at self-heal time - the log
  showed `WARN: could not unpack Gboard apkm` / `... Katniss apkm` and the stock keyboard was
  therefore correctly (but unnecessarily) kept. It now resolves
  `/data/adb/magisk/busybox` -> `<payload>/magisk-env/busybox` -> `unzip` on `PATH`.

`scripts/tests/test_home_ime_guard.sh` gained two cases for the probe: a dumpsys block with ATV
Launcher preferred must win over `resolve-activity`, and an empty dumpsys must fall back to it.
Both pass together with the four original guard cases.
