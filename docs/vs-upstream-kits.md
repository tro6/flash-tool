# Comparison with the upstream ADB-unlock kit (`1CLICK_POST_ADB_SETUP`)

If you ran the upstream `1CLICK_POST_ADB_SETUP` kit ([`jiostb`](https://github.com/krishnasen2401/jiostb)) before using this repo, here is the exact difference in packages and APKs.

---

## 1. Additional Packages Disabled (Beyond the upstream kit)

`1CLICK_POST_ADB_SETUP` (`post_adb_setup.py`) disables ~17 core OTA/telemetry packages (`SAFE_DEBLOAT_PACKAGES`) plus the stock launcher.

### Core Broken / Conflicting Packages (disabled automatically by `jio-fixes.zip`)
| Package | Why we disable it |
|---|---|
| `com.android.app.jio.voiceassist` | Crashes Settings → Google Assistant & hijacks `voice_recognition_service` |
| `com.jiostb.inactivitytimer` | Shows the 28-minute sleep overlay & puts box to sleep (also hidden via `.replace`) |
| `com.google.android.tungsten.setupwraith` | Causes a black screen after flashing GApps (`MGM`) |
| `com.droidlogic.mictoggle` | Conflicts with Google Assistant (`Katniss`) / `MicBridge` |

### Additional Bloat & ISP Packages (in `docs/package_allowlist.md` / `apply_all_fixes.sh`)
- **Kept enabled, same as the upstream kit:**
  - `com.jio.tr069client` — kept enabled so TCP `5555` network ADB stays reliable on boot (OTAs are already frozen via `com.jio.httpupdate`, `com.jio.usbupdate`, and `com.rjil.jio.stb.commandreceiver`).
  - `com.media.jio.sso.stb` — kept enabled in case you use JioTV+ / LiveTV.
- **Disabled here (the upstream kit protects it only for non-GMS boxes):**
  - `com.jio.store` — unnecessary once you have Google Play Store via `MGM` GApps.
- **Extra Jio system/UI & optional media bloat:** `com.jiostb.fti`, `com.rjil.podlogservice`, `com.rjl.mobileremote.receiver`, `com.jio.dialserver`, `com.jio.smartmemorymanager`, `com.jio.stbwidget`, `com.jio.stb.bot`, `com.jio.stb.tifextn`, `com.jio.controlcentre`, `com.jio.product.exploremyremote`, `com.jio.profileutility`, `com.jio.stb.hotellauncher`, `com.jio.rcuupdate` (duplicate; keep `com.jio.stb.rcuupdate`), `com.aksys.jiogamepad`, `com.omni.*`, `com.inn.nvengineer`, `com.android.talkback`, `com.reverie.swalekh.abctv`.
- **Optional Jio/bundled OTT apps:** `com.jio.media.livetv`, `com.jio.media.jiotvplus`, `com.jio.media.jiobeats`, `com.jio.media.jionewsstb`, `com.jio.myjiotv`, `com.jio.yt`, `com.jio.web`, `com.jio.jiocloudpc`, `com.jio.jiocall`, `com.jio.jiopay`, `com.jiotv.sonyliv`, `com.jiostb.jiogames`, `com.jio.stb.catv`, `in.startv.hotstar`, `com.suntv.sunnxt`, `com.zee5.aosp`, `com.etvwin.androidtv`, `com.hoichoi.mitv`.

---

## 2. Packages Explicitly Re-Enabled / Protected

`post_adb_setup.py` itself does not disable these, **but** aggressive debloat scripts and earlier guides often disabled them (which breaks the Bluetooth remote, overlays, and Settings). `jio-fixes.zip` (`service.sh` §10) explicitly runs `pm enable` on all 9 if any were disabled:

- `com.jio.remote.btserver` (Bluetooth remote RFCOMM server)
- `com.jio.sdk` (shared Jio hardware SDK)
- `com.jio.doubletaphome.overlay`, `com.jio.overlay.common`, `com.jio.stb.bluetooth.profile.overlay`, `com.jio.stb.settings.provider.overlay`, `com.jio.tvsettings.overlay`
- `com.jio.stb.rcuupdate` (remote firmware updater)
- `com.iwedia.bluetoothconnectionservice`

> [!NOTE]
> `com.jio.stb.jioservice` is **not** in that protected set — `service.sh` §9 disables it on every boot
> (Jio's STB service/telemetry endpoint; ATV Settings and the BLE remote do not use it). It is in
> `DISABLE_PKGS`, `CRITICAL_PKGS` deliberately leaves it out, and `verify` requires it disabled/absent.

> [!NOTE]
> This repo's module goes one step further than the reference kit: it **disables**
> `com.rjil.jiostbsetting` (Jio settings provider) and `com.rjil.jiobtsetting` (Jio BT-settings UI)
> on boot, because ATV Settings does not use them. They are in `DISABLE_PKGS` and in the
> module's disable loop, not the enable list.

---

## 3. Additional Core APKs / Binaries Installed to Restore Stock Android TV

| Component | Source | Purpose |
|---|---|---|
| Patched `services.jar`, `PackageInstaller.apk`, `DroidTvSettings.apk` | **Not shipped** — optional, see `docs/smali_patches.md` | HDMI-CEC volume & TV-remote control, sideloading, BLE remote pairing, mic key routing, Android TV Remote Service binding. `customize.sh` only applies them from an optional `fw_patches/<build>/` folder; on `24.2.61` they are skipped on purpose |
| `DoubleTapHomeOverlay.apk`, `TvSettingsOverlay.apk` | Included in `jio-fixes.zip` | Double-tap Home → Recent Apps; exposes HDR Policy in Settings |
| `MindTheGapps` (`MGM` Magisk module) | User-flashed, auto-fixed by `jio-fixes.zip` | Play Store (`Tubesky`), Play Services (`PrebuiltGmsCorePano`), GSF, Google Assistant (`Katniss`), Google Cast (`AndroidMediaShell`), Backdrop |
| `dev.dedsec.micbridge` (`MicBridge`) | Bundled in the upstream kit or GitHub; auto-enabled by `jio-fixes.zip` | Routes physical remote mic button to Katniss / third-party apps |
| `com.google.android.tv.remote.service` (Android TV Remote Service) | Play Store | Allows controlling the box from the Google TV phone app |
| Updated `com.google.android.katniss` (Google App for Android TV) | Play Store | Required on `24.1.39` (stock v4.9.0 ignores `KEYCODE_ASSIST`) |
| `com.google.android.inputmethod.latin` (Gboard) | Play Store (optional) | Replaces Jio's default keyboard |
| Custom Home Launcher | User choice (before reboot) | Replaces hidden `JioLauncher` |
