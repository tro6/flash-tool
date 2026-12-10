# Package Allowlist — What to Keep vs Disable

> [!CAUTION]
> **Read the "Must Keep" section before running any debloat script.** Disabling the wrong packages kills the Bluetooth remote.

---

## Must Keep Enabled

These packages control Bluetooth remote, UI overlays, and settings. Do not disable them.

| Package | What breaks if disabled |
|---|---|
| `com.jio.remote.btserver` | Bluetooth remote stops working entirely |
| `com.jio.sdk` | Cascades to other Jio hardware components |
| `com.jio.doubletaphome.overlay` | Home button double-tap behaviour |
| `com.jio.overlay.common` | Common UI overlays used by settings |
| `com.jio.stb.bluetooth.profile.overlay` | BT profile configuration |
| `com.jio.stb.rcuupdate` | Remote firmware update mechanism |
| `com.jio.stb.settings.provider.overlay` | Settings ContentProvider |
| `com.jio.tvsettings.overlay` | TV settings pages |
| `com.iwedia.bluetoothconnectionservice` | Bluetooth connection service for the BLE remote |

To re-enable any of these after accidentally disabling:
```bash
adb shell pm enable <package>
```

---

## Safe to Disable

Use `adb shell pm disable-user --user 0 <package>` for all of these.

> [!NOTE]
> Most of these are system-signed priv-apps and cannot be uninstalled — only disabled. `adb uninstall` will fail. That's expected.

### Jio Voice & AI (disable these — they break core Android TV voice)
| Package | Notes |
|---|---|
| `com.android.app.jio.voiceassist` | **Causes Settings → Google Assistant to crash. Disable this first.** |
| `com.jio.stb.bot` | Jio STB bot |
| `com.jio.adc.aka` | Jio AI assistant component |
| `com.jio.adc.embedded` | Jio AI embedded component |

### Jio System Services
| Package | Notes |
|---|---|
| `com.jiostb.inactivitytimer` | **The 28-min sleep overlay. Disable this.** |
| `com.jiostb.fti` | First-time-install / setup wizard (safe to disable after setup) |
| `com.jio.universalsetup` | Setup wizard component |
| `com.jio.screensaver` | Jio screensaver |
| `com.jio.appoptimizer` | Jio app optimizer |
| `com.jio.backgroundscheduler` | Jio background scheduler |
| `com.jio.dialserver` | Jio dial server |
| `com.jio.httpupdate` | Jio HTTP OTA update client |
| `com.jio.smartmemorymanager` | Jio RAM manager |
| `com.jio.stbadservice` | Jio ad service |
| `com.jio.stb.remotediagnose` | Remote diagnostics (ISP access) |
| `com.jio.stb.jioservice` | Jio STB background service / telemetry endpoint. Not used by ATV Settings or the BLE remote — disabled on this box with both working |
| `com.jio.stb.tifextn` | TV Input Framework extension |
| `com.jio.stbwidget` | Jio STB widget |
| `com.jio.systemstats` | Jio system telemetry |
| `com.jio.usbupdate` | USB firmware update |
| `com.jio.controlcentre` | Jio Control Centre |
| `com.jio.product.exploremyremote` | "Explore my remote" tutorial |
| `com.jio.profileutility` | Profile utility |
| `com.jio.stb.hotellauncher` | Hotel mode launcher |
| `com.jio.rcuupdate` | Duplicate RCU update entry |
| `com.rjil.jio.stb.commandreceiver` | ISP command receiver |
| `com.rjil.podlogservice` | Log uploader |
| `com.rjl.mobileremote.receiver` | Mobile remote receiver |
| `com.aksys.jiogamepad` | Jio gamepad |
| `com.omni.sci` | OEM component |
| `com.omni.simplesetup` | OEM setup |
| `com.inn.nvengineer` | OEM component |
| `com.droidlogic.mictoggle` | Droidlogic mic toggle (redundant with Katniss) |
| `com.rjil.jiobtsetting` | Jio's own Bluetooth-settings UI (ATV Settings handles BT pairing) |
| `com.rjil.jiostbsetting` | Jio settings ContentProvider (ATV Settings does not use it) |
| `com.iwedia.ui.rjio.launcher.reliance` | Old Reliance/Jio FTI launcher |

### AOSP / Google leftovers (idle on this firmware — disabled to shrink the surface)
| Package | Notes |
|---|---|
| `com.google.android.marvin.talkback` | Google TalkBack. The AOSP `com.android.talkback` is already disabled |
| `com.google.android.backdrop` | Google TV ambient screensaver. `Aerial Views` is the configured dream |
| `com.android.musicfx` | Equalizer UI, unused on TV |
| `com.android.bluetoothmidiservice` | BLE-MIDI, no MIDI peripherals here |
| `com.android.dynsystem` | Dynamic System Updates (DSU) |
| `com.android.companiondevicemanager` | Watch/companion pairing |
| `com.android.sharedstoragebackup` | Local backup transport |
| `com.android.backupconfirm` | Backup confirm dialog |
| `com.android.wallpaperbackup` | Wallpaper backup (no wallpaper on ATV) |
| `com.android.htmlviewer` | Only `file://`/`data:` HTML handler — re-enable if a settings license/help link stops opening |

Measured with `ps -A -o RSS,NAME` on `24.2.61`: none of the ten was running, so disabling them frees **no RAM** — they are disabled only to remove attack/update surface. The heavy hitters are `com.android.vending` (~300 MB with `:background`), `com.google.android.tv.remote.service` (~86 MB, keep — see AGENTS §6.1), `com.droidlogic.tvinput` (~85 MB, **do not disable**, serves HDMI1–4) and `com.android.providers.tv` (~88 MB).

### Jio Media Apps (optional — disable if you use your own apps)

The main debloat and the `jio-fixes` boot module disable `com.jio.yt` and
`com.jio.store` on every boot. The rollback-to-stock-Jio menu option enables
these again intentionally.

| Package |
|---|
| `com.jio.media.livetv` |
| `com.jio.media.jiotvplus` |
| `com.jio.media.jiobeats` |
| `com.jio.myjiotv` |
| `com.jio.yt` |
| `com.jio.store` |
| `com.jio.web` |
| `com.jio.jiocloudpc` |
| `com.jio.jiocall` |
| `com.jio.jiopay` |
| `com.jiotv.sonyliv` |
| `com.jiostb.jiogames` |
| `com.jio.stb.catv` |
| `com.jio.bioscopecontentservice` |
| `com.netflix.partnertoken` |

---

## Cannot Be Disabled (SecurityException)

| Package | Workaround |
|---|---|
| `com.jio.jiosmartsecurityserver` | Add a Magisk `.replace` file at the system APK path |
