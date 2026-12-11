<#
.SYNOPSIS
    Bakes a survival payload into the active boot_<slot> Magisk ramdisk so a factory
    reset no longer sends you back to Step 1.

.DESCRIPTION
    A factory reset formats /data and /cache. It never touches boot_a, and it never
    touches the `env` partition, so the bootloader unlock, SELinux permissive and the
    Magisk-patched boot all survive. Everything else (/data/adb: Magisk app, magisk.db,
    modules, adb keys, settings) is gone.

    This script packs that "everything else" into the ramdisk, where Magisk's own
    overlay.d mechanism picks it up on every boot - including the first boot after a
    wipe, before /data has anything in it.

    Payload (all optional except the rc + bootstrap):
      overlay.d/adb_tcp.rc          init trigger, starts network guard + bootstrap
      overlay.d/sbin/bootstrap.sh   re-asserts adb on :5555, adb key, shell su grant,
                                    provisioning flags, and reinstalls the module/app once
      overlay.d/sbin/magisk         Magisk CLI extracted from the local APK; boot scripts call it by path
      overlay.d/sbin/jio_network_guard.sh blocks Jio hosts and app-UID egress from first boot
      overlay.d/sbin/jio-hosts      host list copied from the jio-fixes module source
      overlay.d/sbin/adbkey.pub     this PC's adb public key (no on-screen prompt)
      overlay.d/sbin/jio-fixes-slim.zip  module minus fw_patches/bootup.bmp/bootanimation
      overlay.d/sbin/Magisk.apk     Magisk app, reinstalled only if missing
      overlay.d/sbin/magisk-env/    busybox + magiskboot/magiskpolicy/magiskinit/init-ld
                                    + util_functions.sh & friends, seeded into
                                    /data/adb/magisk because a wipe empties it and
                                    `magisk --install-module` refuses to run without
                                    it ("Incomplete Magisk install")

    Flow (nothing is written to the boot partition before you have a local backup):
      1. prepare -> dump boot<slot>, verify 64 MB + Magisk marker, inject the payload,
                    repack, round-trip verify every entry, leave images in
                    /data/local/tmp/bake_adb_out/
      2. backup  -> pull pre/new images into backups/bake_adb_boot/ with SHA-256
      3. flash   -> dd + fsync, sync, re-read the partition and compare byte for byte

    SECURITY: this makes the box promptless-root for the baked key and gives the adb
    shell uid permanent root. Trusted LAN only. Undo with -Revert.

.PARAMETER Ip
    Optional STB IP address. Omit to use the only connected adb device.

.PARAMETER Device
    Optional adb serial when more than one device is attached.

.PARAMETER Adb
    Path to adb.exe. Auto-detected (repo tools/platform-tools, PATH, SDK).

.PARAMETER NoAdbKey
    Do not bake this PC's adb public key (keeps the on-screen approval prompt).

.PARAMETER NoModule
    Do not bake jio-fixes-slim.zip (no module self-reinstall).

.PARAMETER NoApk
    Do not bake Magisk.apk (saves ~10.7 MB of tmpfs/RAM). The local APK is still
    required as the source for the small Magisk CLI binary baked into the ramdisk.

.PARAMETER DryRun
    Prepare + backup + verify only. Nothing is written to the boot partition.

.PARAMETER Revert
    Remove the whole payload from the ramdisk and reflash (fails if it is not there).

.PARAMETER Yes
    Skip the interactive "type flash to continue" confirmation.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\bake_adb_boot.ps1 -DryRun

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\bake_adb_boot.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\bake_adb_boot.ps1 -Revert
#>
param(
    [string]$Ip = "",
    [string]$Device = "",
    [string]$Adb = "",
    [switch]$NoAdbKey,
    [switch]$NoModule,
    [switch]$NoApk,
    [switch]$DryRun,
    [switch]$Revert,
    [switch]$Yes
)

$ErrorActionPreference = "Stop"
$addTypeOk = $true
try { Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop } catch { $addTypeOk = $false }

$ExpectedBootBytes = 67108864  # 64 MB guardrail for JMSB200A (24.2.61)
$RepoRoot = Split-Path -Parent $PSScriptRoot
$DevRoot = "/data/local/tmp/boot_payload"
$DevOut = "/data/local/tmp/bake_adb_out"
$DevScript = "/data/local/tmp/bake_adb.sh"

# Entries baked into the ramdisk: mode, ramdisk path, payload file name.
# overlay.d/sbin already exists in a Magisk-patched ramdisk (Magisk puts its own
# binaries there); the mkdir below is a no-op that keeps this script standalone.
$Entries = @(
    @{ Mode = "0644"; Dest = "overlay.d/adb_tcp.rc";             File = "adb_tcp.rc" }
    @{ Mode = "0755"; Dest = "overlay.d/sbin/bootstrap.sh";      File = "bootstrap.sh" }
    @{ Mode = "0755"; Dest = "overlay.d/sbin/magisk";            File = "magisk" }
    @{ Mode = "0755"; Dest = "overlay.d/sbin/jio_network_guard.sh"; File = "jio_network_guard.sh" }
    @{ Mode = "0644"; Dest = "overlay.d/sbin/jio-hosts";          File = "jio-hosts" }
)
if (-not $NoAdbKey) { $Entries += @{ Mode = "0644"; Dest = "overlay.d/sbin/adbkey.pub";           File = "adbkey.pub" } }
if (-not $NoModule) { $Entries += @{ Mode = "0644"; Dest = "overlay.d/sbin/jio-fixes-slim.zip";   File = "jio-fixes-slim.zip" } }
if (-not $NoApk)    { $Entries += @{ Mode = "0644"; Dest = "overlay.d/sbin/Magisk.apk";           File = "Magisk.apk" } }
if (Test-Path (Join-Path $RepoRoot "boot-payload\curl"))        { $Entries += @{ Mode = "0755"; Dest = "overlay.d/sbin/curl";        File = "curl" } }
if (Test-Path (Join-Path $RepoRoot "boot-payload\backup.atvl")) { $Entries += @{ Mode = "0644"; Dest = "overlay.d/sbin/backup.atvl"; File = "backup.atvl" } }
# /data/adb/magisk seed (see $MagiskEnvEntries): bootstrap.sh copies whatever is
# missing, which is what makes `magisk --install-module` work after a wipe.
foreach ($e in $MagiskEnvEntries) {
    $envMode = if ($e.Name -eq "main.jar") { "0644" } else { "0755" }
    $Entries += @{ Mode = $envMode; Dest = "overlay.d/sbin/magisk-env/$($e.Name)"; File = "magisk-env/$($e.Name)" }
}

# -----------------------------------------------------------------------------
# adb resolution (same order as scripts/tune_stb.ps1)
# -----------------------------------------------------------------------------
function Resolve-Adb {
    param([string]$Explicit)
    if ($Explicit) {
        if (-not (Test-Path $Explicit)) { throw "adb not found at $Explicit" }
        return (Resolve-Path $Explicit).Path
    }
    $bundled = Join-Path $RepoRoot "tools\platform-tools\adb.exe"
    if (Test-Path $bundled) { return $bundled }
    $cmd = Get-Command adb.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($c in @(
        "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe",
        "$env:USERPROFILE\Downloads\platform-tools-latest-windows\platform-tools\adb.exe",
        "C:\platform-tools\adb.exe",
        "$env:USERPROFILE\platform-tools\adb.exe")) {
        if (Test-Path $c) { return $c }
    }
    throw "adb.exe not found. Pass -Adb <path>."
}

$adbPath = Resolve-Adb -Explicit $Adb
Write-Host "adb      : $adbPath" -ForegroundColor DarkGray

function Invoke-Adb {
    # NOTE: never name this parameter $Args - that is a read-only automatic
    # variable in PowerShell and silently drops every argument.
    param([string[]]$AdbArgs, [switch]$AllowFail)
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $out = ((& $adbPath @AdbArgs 2>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" }
        }) -join "`n")
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    $out = $out.Trim()
    if ($code -ne 0 -and -not $AllowFail) {
        throw "adb $($AdbArgs -join ' ') failed (exit $code): $out"
    }
    return $out
}

# -----------------------------------------------------------------------------
# Device selection
# -----------------------------------------------------------------------------
$targetArgs = @()
if ($Ip) {
    Write-Host "Connecting to ${Ip}:5555..." -ForegroundColor Cyan
    Invoke-Adb @("connect", "${Ip}:5555") -AllowFail | Out-Null
    $Device = "${Ip}:5555"
}

if ($Device) {
    $targetArgs = @("-s", $Device)
} else {
    $online = @()
    foreach ($line in (Invoke-Adb @("devices") -AllowFail) -split "`r?`n") {
        if ($line -match "^(\S+)\s+device$") { $online += $Matches[1] }
    }
    if ($online.Count -eq 0) { throw "No authorized ADB device. Connect first, or pass -Ip <BOX_IP>." }
    if ($online.Count -gt 1) { throw "Multiple devices attached ($($online -join ', ')). Pass -Device <serial>." }
    $Device = $online[0]
    $targetArgs = @("-s", $Device)
}
Write-Host "device   : $Device" -ForegroundColor DarkGray

function Sh {
    param([string]$Command)
    return (Invoke-Adb ($targetArgs + @("shell", $Command)))
}

# -----------------------------------------------------------------------------
# Preconditions
# -----------------------------------------------------------------------------
$model = Sh "getprop ro.product.model"
$firmware = Sh "getprop ro.build.display.id"
Write-Host "model    : $model" -ForegroundColor DarkGray
Write-Host "firmware : $firmware" -ForegroundColor DarkGray
if ($model -notmatch 'JMSB200A') {
    throw "Unsupported device model '$model'. This payload was verified only for JMSB200A. Nothing was flashed."
}
if ($firmware -notmatch '^JioSTB-JMSB200A-24\.2\.61$') {
    Write-Host "Firmware differs from the reference build; continuing only if the live boot image passes all structural checks below." -ForegroundColor Yellow
}

$state = Sh "getprop ro.boot.vbmeta.device_state"
if ($state -ne "unlocked") {
    throw "Bootloader is not unlocked (ro.boot.vbmeta.device_state=$state). Refusing."
}

$idOut = Sh "su -c id"
# Root: `su` can be off PATH until /data/adb/magisk has been seeded (it lives in
# Magisk's tmpfs, /debug_ramdisk, which is not in adbd's PATH). Use whichever
# form actually returns uid=0 for every later command.
$Su = "su"
if ($idOut -notmatch "uid=0") {
    $idOut = Sh "/debug_ramdisk/su -c id"
    if ($idOut -match "uid=0") { $Su = "/debug_ramdisk/su" }
}
if ($idOut -notmatch "uid=0") {
    throw "Root access (su) required. Output: $idOut"
}
Write-Host "su       : $Su" -ForegroundColor DarkGray

$slot = Sh "getprop ro.boot.slot_suffix"
if ($slot -notin @("_a", "_b")) {
    throw "Unexpected active slot suffix: '$slot' (expected _a or _b)."
}
$bootDev = "/dev/block/by-name/boot$slot"
Write-Host "slot     : $slot  -> $bootDev" -ForegroundColor DarkGray

$abi = Sh "getprop ro.product.cpu.abi"
switch -Wildcard ($abi) {
    "arm64*" { $magiskLib = "lib/arm64-v8a/libmagisk.so"; break }
    "armeabi*" { $magiskLib = "lib/armeabi-v7a/libmagisk.so"; break }
    default { throw "Unsupported CPU ABI '$abi'; cannot embed Magisk CLI safely." }
}
$magiskAbiDir = ($magiskLib -replace '/[^/]+$', '')

# Files Magisk normally keeps in /data/adb/magisk. A factory reset wipes that
# directory, and `magisk --install-module` then refuses to run ("Incomplete
# Magisk install") until the Magisk app is opened - which killed the jio-fixes
# and MGM installs after a wipe. Bake them and let bootstrap.sh seed them.
$MagiskEnvEntries = @(
    @{ Name = "busybox";        Entry = "$magiskAbiDir/libbusybox.so" }
    @{ Name = "magiskboot";     Entry = "$magiskAbiDir/libmagiskboot.so" }
    @{ Name = "magiskpolicy";   Entry = "$magiskAbiDir/libmagiskpolicy.so" }
    @{ Name = "magiskinit";     Entry = "$magiskAbiDir/libmagiskinit.so" }
    @{ Name = "init-ld";        Entry = "$magiskAbiDir/libinit-ld.so" }
    @{ Name = "util_functions.sh";   Entry = "assets/util_functions.sh" }
    @{ Name = "module_installer.sh"; Entry = "assets/module_installer.sh" }
    @{ Name = "app_functions.sh";    Entry = "assets/app_functions.sh" }
    @{ Name = "boot_patch.sh";       Entry = "assets/boot_patch.sh" }
    @{ Name = "uninstaller.sh";      Entry = "assets/uninstaller.sh" }
    @{ Name = "addon.d.sh";          Entry = "assets/addon.d.sh" }
    @{ Name = "main.jar";            Entry = "assets/main.jar" }
)
$magiskApk = Join-Path $RepoRoot "tools\Magisk-v31.1.apk"
if (-not (Test-Path $magiskApk)) {
    $magiskApk = (Get-ChildItem (Join-Path $RepoRoot "tools") -Filter "Magisk*.apk" -ErrorAction SilentlyContinue |
                  Sort-Object Length -Descending | Select-Object -First 1).FullName
}
if (-not $magiskApk -or -not (Test-Path $magiskApk)) {
    throw "A Magisk APK is required to embed the matching Magisk CLI, even with -NoApk. Put Magisk*.apk in tools\."
}
Write-Host "Magisk CLI: $magiskLib from $(Split-Path -Leaf $magiskApk)" -ForegroundColor DarkGray

# -----------------------------------------------------------------------------
# Local payload staging
# -----------------------------------------------------------------------------
$stage = Join-Path ([System.IO.Path]::GetTempPath()) ("boot_payload_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory -Force -Path $stage | Out-Null

function Add-ZipEntry {
    param($Zip, [System.IO.FileInfo]$File, [string]$Root)
    $rel = $File.FullName.Substring($Root.Length + 1).Replace('\', '/')
    $entry = $Zip.CreateEntry($rel, [System.IO.Compression.CompressionLevel]::Optimal)
    if ($rel -match '\.sh$|(^|/)update-binary$') { $entry.ExternalAttributes = (0x81ED -shl 16) }
    else { $entry.ExternalAttributes = (0x81A4 -shl 16) }
    $out = $entry.Open()
    $in = [System.IO.File]::OpenRead($File.FullName)
    try { $in.CopyTo($out) } finally { $in.Dispose(); $out.Dispose() }
}

try {
    # --- rc + bootstrap ------------------------------------------------------
    $apkZip = [System.IO.Compression.ZipFile]::OpenRead($magiskApk)
    try {
        $magiskEntry = $apkZip.GetEntry($magiskLib)
        if (-not $magiskEntry) { throw "Magisk APK is missing $magiskLib." }
        $magiskOut = [System.IO.File]::Create((Join-Path $stage "magisk"))
        $magiskIn = $magiskEntry.Open()
        try { $magiskIn.CopyTo($magiskOut) } finally { $magiskIn.Dispose(); $magiskOut.Dispose() }

        # /data/adb/magisk seed files (busybox, magiskboot, util_functions.sh, ...)
        $envStage = Join-Path $stage "magisk-env"
        New-Item -ItemType Directory -Force -Path $envStage | Out-Null
        foreach ($e in $MagiskEnvEntries) {
            $src = $apkZip.GetEntry($e.Entry)
            if (-not $src) { throw "Magisk APK is missing $($e.Entry)." }
            $destFile = Join-Path $envStage $e.Name
            $outF = [System.IO.File]::Create($destFile)
            $inF = $src.Open()
            try { $inF.CopyTo($outF) } finally { $inF.Dispose(); $outF.Dispose() }
            if ((Get-Item $destFile).Length -lt 64) { throw "Extracted $($e.Entry) is unexpectedly small." }
        }
    } finally { $apkZip.Dispose() }
    if ((Get-Item (Join-Path $stage "magisk")).Length -lt 100KB) {
        throw "Extracted Magisk CLI is unexpectedly small; refusing to bake it."
    }
    Copy-Item (Join-Path $RepoRoot "boot-payload\adb_tcp.rc") $stage
    Copy-Item (Join-Path $RepoRoot "boot-payload\bootstrap.sh") $stage
    Copy-Item (Join-Path $RepoRoot "boot-payload\jio_network_guard.sh") $stage
    Copy-Item (Join-Path $RepoRoot "magisk-module\system\etc\hosts") (Join-Path $stage "jio-hosts")
    if (Test-Path (Join-Path $RepoRoot "boot-payload\curl"))        { Copy-Item (Join-Path $RepoRoot "boot-payload\curl") $stage }
    if (Test-Path (Join-Path $RepoRoot "boot-payload\backup.atvl")) { Copy-Item (Join-Path $RepoRoot "boot-payload\backup.atvl") $stage }
    # force LF: init and sh both dislike CRLF
    foreach ($f in @("adb_tcp.rc", "bootstrap.sh", "jio_network_guard.sh", "jio-hosts")) {
        $p = Join-Path $stage $f
        $txt = [System.IO.File]::ReadAllText($p) -replace "`r`n", "`n"
        [System.IO.File]::WriteAllText($p, $txt, (New-Object System.Text.UTF8Encoding($false)))
    }

    # --- adb public key ------------------------------------------------------
    if (-not $NoAdbKey) {
        $pub = Join-Path $env:USERPROFILE ".android\adbkey.pub"
        if (-not (Test-Path $pub)) {
            Write-Host "Generating an adb keypair (none found)..." -ForegroundColor Yellow
            New-Item -ItemType Directory -Force -Path (Split-Path $pub) | Out-Null
            & $adbPath keygen ($pub -replace '\.pub$', '') | Out-Null
        }
        if (-not (Test-Path $pub)) { throw "No adb public key at $pub" }
        Copy-Item $pub (Join-Path $stage "adbkey.pub")
        Write-Host "adb key  : $pub" -ForegroundColor DarkGray
    }

    # --- slim jio-fixes module ----------------------------------------------
    if (-not $NoModule) {
        $modSrc = Join-Path $RepoRoot "magisk-module"
        $modZip = Join-Path $stage "jio-fixes-slim.zip"
        $excludeDirs = @("fw_patches")
        $excludeFiles = @("bootup.bmp", "CHANGELOG.md", "README.md")
        if (-not $addTypeOk) { throw "System.IO.Compression.FileSystem unavailable; cannot build the module zip." }
        $zip = [System.IO.Compression.ZipFile]::Open($modZip, 'Create')
        try {
            foreach ($f in Get-ChildItem $modSrc -Recurse -File) {
                $rel = $f.FullName.Substring($modSrc.Length + 1).Replace('\', '/')
                $skip = $false
                foreach ($d in $excludeDirs) { if ($rel -like "$d/*") { $skip = $true } }
                foreach ($x in $excludeFiles) { if ($rel -eq $x) { $skip = $true } }
                if ($skip) { continue }
                Add-ZipEntry -Zip $zip -File $f -Root $modSrc
            }
        } finally { $zip.Dispose() }
        Write-Host ("module   : jio-fixes-slim.zip ({0:N0} bytes)" -f (Get-Item $modZip).Length) -ForegroundColor DarkGray
    }

    # --- Magisk app ----------------------------------------------------------
    if (-not $NoApk) {
        Copy-Item $magiskApk (Join-Path $stage "Magisk.apk")
        Write-Host ("apk      : {0} ({1:N0} bytes)" -f (Split-Path -Leaf $magiskApk), (Get-Item $magiskApk).Length) -ForegroundColor DarkGray
    }

    $payloadBytes = (Get-ChildItem $stage -File -Recurse | Measure-Object Length -Sum).Sum
    Write-Host ("payload  : {0:N0} bytes total" -f $payloadBytes) -ForegroundColor DarkGray
    if ($payloadBytes -gt 40MB) {
        throw ("Payload is {0:N0} bytes; the boot partition only has ~45 MB of slack. Use -NoApk." -f $payloadBytes)
    }

    # -------------------------------------------------------------------------
    # Device-side script
    # -------------------------------------------------------------------------
    $mode = if ($Revert) { "revert" } else { "apply" }
    $manifest = ($Entries | ForEach-Object { "$($_.Mode) $($_.Dest) $DevRoot/$($_.File)" }) -join "`n"

    $deviceScript = @'
#!/system/bin/sh
# prepare | flash — generated by scripts/bake_adb_boot.ps1
set -eu
# phase comes from argv ("flash") so the SAME baked default (apply/revert) is used
# for the prepare call and the flash call - baking the phase in made step 3
# silently repeat step 1.
MODE=${1:-__MODE__}
W=/data/local/tmp/bake_adb_work
OUT=__OUT__
PAY=__PAYLOAD__
MB=/data/adb/magisk/magiskboot
[ -x "$MB" ] || MB="$PAY/magisk-env/magiskboot"
DEV=__DEV__
EXPECTED=__EXPECTED__
NEWSHA=__NEWSHA__

fail() { echo "FAIL: $*" >&2; exit 1; }

same_file() {
    if command -v cmp >/dev/null 2>&1; then
        cmp -s "$1" "$2" && return 0 || return 1
    fi
    [ "$(sha256sum < "$1" | cut -d' ' -f1)" = "$(sha256sum < "$2" | cut -d' ' -f1)" ]
}

# ---------------------------------------------------------------- flash phase
if [ "$MODE" = "flash" ]; then
    [ -f "$OUT/boot_new.img" ] || fail "boot_new.img missing - run the script without -Yes first"
    mkdir -p "$W"
    SZ=$(wc -c < "$OUT/boot_new.img")
    [ "$SZ" -eq "$EXPECTED" ] || fail "boot_new.img is $SZ bytes, expected $EXPECTED"
    # the image staged on the box must be the exact one that was pulled and hashed
    if [ "$NEWSHA" != "none" ]; then
        GOT=$(sha256sum "$OUT/boot_new.img" | cut -d' ' -f1 | tr 'A-Z' 'a-z')
        [ "$GOT" = "$NEWSHA" ] || fail "staged boot_new.img hash mismatch (got $GOT, expected $NEWSHA) - re-run prepare"
    fi
    dd if="$OUT/boot_new.img" of="$DEV" bs=4096 conv=fsync || fail "dd to $DEV failed"
    sync
    echo "Verifying written partition..."
    dd if="$DEV" of="$W/verify.img" bs=4096 || fail "re-read of $DEV failed"
    same_file "$OUT/boot_new.img" "$W/verify.img" || fail "partition content does not match boot_new.img"
    echo "VERIFY_OK"
    rm -rf "$W" "$OUT" "$PAY"
    echo "FLASH_DONE"
    exit 0
fi

# -------------------------------------------------------------- prepare phase
[ -x "$MB" ] || fail "$MB not found or not executable"
[ -e "$DEV" ] || fail "$DEV not found"
[ -f "$PAY/manifest.txt" ] || fail "payload manifest missing at $PAY/manifest.txt"
rm -rf "$W" "$OUT"
mkdir -p "$W" "$OUT"
cd "$W"

echo "Dumping $DEV ..."
dd if="$DEV" of=boot_pre.img bs=4096 || fail "dump of $DEV failed"
SZ=$(wc -c < boot_pre.img)
[ "$SZ" -eq "$EXPECTED" ] || fail "dump is $SZ bytes, expected $EXPECTED"

echo "Unpacking..."
"$MB" unpack boot_pre.img > unpack.log 2>&1 || { cat unpack.log >&2; fail "magiskboot unpack failed"; }
[ -f ramdisk.cpio ] || fail "magiskboot unpack produced no ramdisk.cpio"

# overlay.d is only honoured by magiskinit, so the boot must already be patched.
"$MB" cpio ramdisk.cpio "exists .backup/.magisk" >/dev/null 2>&1 || \
    fail "boot__SLOT__ has no Magisk ramdisk (.backup/.magisk missing): the payload would be ignored"

if [ "$MODE" = "revert" ]; then
    echo "Removing payload entries ..."
    ANY=0
    while read -r M DEST SRC; do
        [ -n "$DEST" ] || continue
        if "$MB" cpio ramdisk.cpio "exists $DEST" >/dev/null 2>&1; then
            ANY=1
            "$MB" cpio ramdisk.cpio "rm $DEST" >/dev/null 2>&1 || true
            "$MB" cpio ramdisk.cpio "exists $DEST" >/dev/null 2>&1 && fail "could not remove $DEST"
        fi
    done < "$PAY/manifest.txt"
    [ "$ANY" -eq 1 ] || fail "no payload entries found in the ramdisk - nothing to revert"
else
    echo "Injecting payload entries ..."
    "$MB" cpio ramdisk.cpio "mkdir 0750 overlay.d" "mkdir 0750 overlay.d/sbin" "mkdir 0750 overlay.d/sbin/magisk-env" >/dev/null 2>&1 || true
    while read -r M DEST SRC; do
        [ -n "$DEST" ] || continue
        [ -f "$SRC" ] || fail "payload file missing: $SRC"
        "$MB" cpio ramdisk.cpio "add $M $DEST $SRC" >/dev/null 2>&1 || true
        "$MB" cpio ramdisk.cpio "exists $DEST" >/dev/null 2>&1 || fail "$DEST was not added to the ramdisk"
    done < "$PAY/manifest.txt"
fi

echo "Repacking..."
"$MB" repack boot_pre.img boot_new.img > repack.log 2>&1 || { cat repack.log >&2; fail "magiskboot repack failed"; }
SZ=$(wc -c < boot_new.img)
[ "$SZ" -eq "$EXPECTED" ] || fail "repacked image is $SZ bytes, expected $EXPECTED (partition size)"

echo "Round-trip verifying repacked image..."
mkdir -p rt && cd rt
"$MB" unpack ../boot_new.img > /dev/null 2>&1 || fail "round-trip unpack of boot_new.img failed"
"$MB" cpio ramdisk.cpio "exists .backup/.magisk" >/dev/null 2>&1 || fail "repacked ramdisk lost the Magisk marker"
"$MB" cpio ramdisk.cpio "exists init" >/dev/null 2>&1 || fail "repacked ramdisk has no init"
if [ "$MODE" = "revert" ]; then
    while read -r M DEST SRC; do
        [ -n "$DEST" ] || continue
        "$MB" cpio ramdisk.cpio "exists $DEST" >/dev/null 2>&1 && fail "$DEST survived the revert"
    done < "$PAY/manifest.txt"
else
    while read -r M DEST SRC; do
        [ -n "$DEST" ] || continue
        "$MB" cpio ramdisk.cpio "exists $DEST" >/dev/null 2>&1 || fail "$DEST missing from the repacked ramdisk"
    done < "$PAY/manifest.txt"
fi
cd ..

mv boot_pre.img "$OUT/boot_pre.img"
mv boot_new.img "$OUT/boot_new.img"
cd /
rm -rf "$W"
echo "PREPARE_OK size=$SZ"
'@

    # __NEWSHA__ stays a placeholder here: the hash of boot_new.img is only known
    # after the pull in step 2, so the script is pushed a second time before the
    # flash call with the real value (and "none" for the prepare call).
    $scriptBody = $deviceScript.Replace("__MODE__", $mode).
        Replace("__OUT__", $DevOut).
        Replace("__PAYLOAD__", $DevRoot).
        Replace("__DEV__", $bootDev).
        Replace("__EXPECTED__", "$ExpectedBootBytes").
        Replace("__SLOT__", $slot)

    $tempSh = Join-Path $stage "_bake_adb.sh"
    function Write-DeviceScript {
        param([string]$Sha)
        [System.IO.File]::WriteAllText($tempSh, ($scriptBody.Replace("__NEWSHA__", $Sha) -replace "`r`n", "`n"), (New-Object System.Text.UTF8Encoding($false)))
    }
    Write-DeviceScript -Sha "none"
    # trailing newline matters: `while read` drops a final line without one
    [System.IO.File]::WriteAllText((Join-Path $stage "manifest.txt"), (($manifest -replace "`r`n", "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))

    $backupDir = Join-Path $RepoRoot "backups\bake_adb_boot"

    # --- push payload --------------------------------------------------------
    Write-Host "`n[1/3] Pushing payload and preparing patched boot image..." -ForegroundColor Cyan
    Invoke-Adb ($targetArgs + @("shell", "rm", "-rf", $DevRoot)) -AllowFail | Out-Null
    Invoke-Adb ($targetArgs + @("shell", "mkdir", "-p", $DevRoot)) | Out-Null
    Invoke-Adb ($targetArgs + @("shell", "mkdir", "-p", "$DevRoot/magisk-env")) -AllowFail | Out-Null
    if (-not $Revert) {
        foreach ($e in $Entries) {
            $src = Join-Path $stage $e.File
            Invoke-Adb ($targetArgs + @("push", $src, "$DevRoot/$($e.File)")) | Out-Null
        }
    }
    Invoke-Adb ($targetArgs + @("push", (Join-Path $stage "manifest.txt"), "$DevRoot/manifest.txt")) | Out-Null
    Invoke-Adb ($targetArgs + @("push", $tempSh, $DevScript)) | Out-Null
    Invoke-Adb ($targetArgs + @("shell", "chmod", "755", $DevScript)) | Out-Null

    $out = Invoke-Adb ($targetArgs + @("shell", "$Su -M -c $DevScript")) -AllowFail
    ($out -split "`r?`n") | Where-Object { $_ } | ForEach-Object { Write-Host "  $_" }
    if ($out -notmatch "PREPARE_OK") {
        throw "Device prepare step failed. Boot partition was NOT touched."
    }

    # --- backup + verify -----------------------------------------------------
    Write-Host "`n[2/3] Pulling images into backups\bake_adb_boot ..." -ForegroundColor Cyan
    New-Item -ItemType Directory -Force -Path $backupDir | Out-Null
    $stamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $tag = if ($Revert) { "revert" } else { "payload" }
    $localPre = Join-Path $backupDir "boot${slot}_pre_$stamp.img"
    $localNew = Join-Path $backupDir "boot${slot}_${tag}_$stamp.img"
    Invoke-Adb ($targetArgs + @("pull", "$DevOut/boot_pre.img", $localPre)) | Out-Null
    Invoke-Adb ($targetArgs + @("pull", "$DevOut/boot_new.img", $localNew)) | Out-Null

    $preLen = (Get-Item $localPre).Length
    if ($preLen -ne $ExpectedBootBytes) { throw "pre image is $preLen bytes (expected $ExpectedBootBytes). Aborting." }
    $newLen = (Get-Item $localNew).Length
    if ($newLen -ne $ExpectedBootBytes) { throw "new image is $newLen bytes, expected $ExpectedBootBytes. Aborting." }

    foreach ($img in @($localPre, $localNew)) {
        Write-Host ("  {0}  {1}  {2:N0} bytes" -f (Split-Path -Leaf $img), (Get-FileHash -Algorithm SHA256 $img).Hash, (Get-Item $img).Length)
    }
    Write-Host "  backup dir: $backupDir" -ForegroundColor DarkGray

    if ($DryRun) {
        Write-Host "`nDry run complete. Nothing was written to boot$slot." -ForegroundColor Yellow
        Write-Host "The patched image stays at $DevOut/boot_new.img on the box." -ForegroundColor Yellow
        return
    }

    # --- flash ---------------------------------------------------------------
    if (-not $Yes) {
        Write-Host "`nThis writes a repacked boot image to $bootDev." -ForegroundColor Yellow
        Write-Host "There is no burn mode on this box: an interrupted write can brick it." -ForegroundColor Yellow
        $ans = Read-Host "Type 'flash' to continue"
        if ($ans -ne "flash") {
            Write-Host "Aborted. Nothing was flashed; boot$slot is unchanged." -ForegroundColor Yellow
            return
        }
    }

    Write-Host "`n[3/3] Flashing boot$slot ..." -ForegroundColor Cyan

    $preSha = (Get-FileHash -Algorithm SHA256 $localPre).Hash
    # sha256sum on the box prints lowercase; keep the comparison in one case
    $newSha = (Get-FileHash -Algorithm SHA256 $localNew).Hash.ToLowerInvariant()

    # The partition must still hold exactly what was backed up. If anything
    # changed in between, stop: the rollback image would no longer be a rollback.
    $devSha = (Sh "$Su -M -c 'sha256sum $bootDev'")
    $devSha = ($devSha -split '\s+')[0].ToUpper()
    if ($devSha -ne $preSha) {
        throw "boot$slot changed since the backup (device $devSha, backup $preSha). Nothing flashed. Re-run to rebuild from the current image."
    }

    # Re-push the device script with the hash of the pulled image, so the box
    # refuses to write anything except that exact file.
    Write-DeviceScript -Sha $newSha
    Invoke-Adb ($targetArgs + @("push", $tempSh, $DevScript)) | Out-Null
    Invoke-Adb ($targetArgs + @("shell", "chmod", "755", $DevScript)) | Out-Null

    $out = Invoke-Adb ($targetArgs + @("shell", "$Su -M -c '$DevScript flash'")) -AllowFail
    ($out -split "`r?`n") | Where-Object { $_ } | ForEach-Object { Write-Host "  $_" }
    if ($out -notmatch "FLASH_DONE" -or $out -match "FAIL:") {
        throw "Flash step reported a failure. Recover with the backup: $localPre"
    }

    if ($Revert) {
        Write-Host "`nPayload removed from boot$slot." -ForegroundColor Green
    } else {
        Write-Host "`nDone. Payload baked into boot$slot." -ForegroundColor Green
        Write-Host "Reboot, then: adb connect <BOX_IP>:5555  (no approval prompt for this PC)."
        Write-Host "Payload log on the box: /data/local/tmp/boot_payload.log"
    }
    Write-Host "Rollback image: $localPre" -ForegroundColor DarkGray
} finally {
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $stage
}
