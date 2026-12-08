<#
.SYNOPSIS
    Installs + applies the "snappy" pack on the Jio STB JMSB200A over ADB.

.DESCRIPTION
    Pushes magisk-module-snappy/ to /data/adb/modules/snappy and runs the module's
    own service.sh right away, so you get the tuning now and Magisk re-applies the
    exact same thing on every boot.

    Userland only: framework settings + ART compile + cache trim. No /sys, no
    /proc, no system or app file is written, nothing is disabled or uninstalled.

    All privileged work happens inside shell scripts pushed to /data/local/tmp and
    invoked as a single token ("su -M -c /path/script.sh"). Inline multi-command
    strings are avoided on purpose: adb strips the inner quotes, which silently
    runs everything after the first ';' as the unprivileged shell user.

.PARAMETER Device
    ADB target, "IP:PORT" or a serial. Default 192.168.1.182:5555

.PARAMETER Adb
    Path to adb.exe. Auto-detected when omitted.

.PARAMETER SkipCompile
    Skip the one-shot AOT compile (also writes the flag so boot skips it).

.PARAMETER Revert
    Run the module's uninstall.sh, then remove the module directory.

.PARAMETER Force
    Re-install even when the module is already present. Without it an existing
    install is left untouched (nothing is re-pushed or re-run).

.EXAMPLE
    .\scripts\tune_stb.ps1
    .\scripts\tune_stb.ps1 -SkipCompile
    .\scripts\tune_stb.ps1 -Force
    .\scripts\tune_stb.ps1 -Revert
#>
[CmdletBinding()]
param(
    [string]$Device = "192.168.1.182:5555",
    [string]$Adb,
    [switch]$SkipCompile,
    [switch]$Revert,
    [switch]$Force
)

$ErrorActionPreference = "Continue"

$repoRoot  = Split-Path -Parent $PSScriptRoot
$moduleDir = Join-Path $repoRoot "magisk-module-snappy"
if (-not (Test-Path $moduleDir)) { throw "Module folder not found: $moduleDir" }

function Resolve-Adb {
    param([string]$Explicit)
    if ($Explicit) {
        if (-not (Test-Path $Explicit)) { throw "adb not found at $Explicit" }
        return $Explicit
    }
    $bundled = Join-Path $repoRoot "tools\platform-tools\adb.exe"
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

$adb = Resolve-Adb -Explicit $Adb
Write-Host "adb    : $adb"
Write-Host "target : $Device"

& $adb connect $Device | Out-Null
$state = ((& $adb -s $Device get-state 2>&1) -join " ")
if ($state -notmatch "device") { throw "Device $Device is not in 'device' state ($state)." }

function Sh([string]$Command) {
    ((& $adb -s $Device shell $Command 2>&1) -join "`n").Trim()
}

$stage   = "/data/local/tmp/snappy_stage"
$tmpDir  = Join-Path $env:TEMP "snappy"
New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null

function Push-Script([string]$LocalPath, [string]$RemoteName) {
    $remote = "/data/local/tmp/$RemoteName"
    & $adb -s $Device push $LocalPath $remote | Out-Null
    Sh "chmod 755 $remote" | Out-Null
    return $remote
}

Write-Host ""
Write-Host "=== BEFORE ===" -ForegroundColor Cyan
Write-Host (Sh "getprop ro.product.model; getprop ro.build.version.release")
Write-Host (Sh "free -m | head -3")
Write-Host ("animations : " + (Sh "settings get global window_animation_scale") + " / " + (Sh "settings get global transition_animation_scale") + " / " + (Sh "settings get global animator_duration_scale"))
Write-Host ("freezer    : " + (Sh "settings get global cached_apps_freezer"))

if ($Revert) {
    Write-Host ""
    Write-Host "=== REVERTING ===" -ForegroundColor Yellow
    $revert = @'
#!/system/bin/sh
sh /data/local/tmp/snappy_stage/uninstall.sh
rm -rf /data/adb/modules/snappy /data/local/tmp/snappy_stage
echo "module removed"
'@
    $p = Join-Path $tmpDir "snappy_revert.sh"
    Set-Content -Path $p -Value $revert -Encoding ASCII
    & $adb -s $Device shell "mkdir -p $stage" | Out-Null
    & $adb -s $Device push (Join-Path $moduleDir "uninstall.sh") "$stage/uninstall.sh" | Out-Null
    $remote = Push-Script $p "snappy_revert.sh"
    Sh "su -M -c $remote"
    Write-Host ""
    Write-Host ("animations : " + (Sh "settings get global window_animation_scale") + " / " + (Sh "settings get global transition_animation_scale") + " / " + (Sh "settings get global animator_duration_scale"))
    Write-Host ("freezer    : " + (Sh "settings get global cached_apps_freezer"))
    Write-Host "Reverted. Reboot to fully restore the freezer state." -ForegroundColor Green
    return
}

Write-Host ""
Write-Host "=== INSTALLING MODULE ===" -ForegroundColor Cyan

# Idempotent by default: never re-push or re-run an existing install unless -Force.
# (/data/adb is root-only, so ask su instead of the app-shell user.)
$installed = (Sh "su -M -c 'test -f /data/adb/modules/snappy/module.prop && echo yes'") -match "yes"
if ($installed -and -not $Force) {
    Write-Host ""
    Write-Host "snappy is already installed - nothing was changed." -ForegroundColor Yellow
    Write-Host "  Magisk re-applies it on every boot."
    Write-Host "  Re-apply now : .\scripts\tune_stb.ps1 -Force"
    Write-Host "  Remove       : .\scripts\tune_stb.ps1 -Revert"
    return
}

Sh "rm -rf $stage; mkdir -p $stage" | Out-Null
foreach ($f in @("module.prop", "service.sh", "uninstall.sh")) {
    & $adb -s $Device push (Join-Path $moduleDir $f) "$stage/$f" | Out-Null
    Write-Host "      staged $f"
}

$apply = @'
#!/system/bin/sh
STAGE=/data/local/tmp/snappy_stage
MOD=/data/adb/modules/snappy
rm -rf "$MOD"
mkdir -p "$MOD"
cp "$STAGE/module.prop" "$STAGE/service.sh" "$STAGE/uninstall.sh" "$MOD/"
chown -R 0:0 "$MOD"
chmod 644 "$MOD/module.prop"
chmod 755 "$MOD/service.sh" "$MOD/uninstall.sh"
if [ "$1" = "skipcompile" ]; then
  touch /data/adb/snappy_aot_v1
fi
echo "--- installed ---"
ls -l "$MOD"
echo "--- service.sh ---"
SNAPPY_NOW=1 sh "$MOD/service.sh"
echo "--- log ---"
cat /data/local/tmp/snappy.log 2>/dev/null | tail -10
'@
$p = Join-Path $tmpDir "snappy_apply.sh"
Set-Content -Path $p -Value $apply -Encoding ASCII
$remote = Push-Script $p "snappy_apply.sh"

$arg = if ($SkipCompile) { " skipcompile" } else { "" }
Sh "su -M -c $remote$arg"

Write-Host ""
Write-Host "=== AFTER ===" -ForegroundColor Cyan
Write-Host (Sh "free -m | head -3")
Write-Host ("animations : " + (Sh "settings get global window_animation_scale") + " / " + (Sh "settings get global transition_animation_scale") + " / " + (Sh "settings get global animator_duration_scale"))
Write-Host ("freezer    : " + (Sh "settings get global cached_apps_freezer"))
Write-Host ""
Write-Host "Reboot once to activate the cached-app freezer." -ForegroundColor Green
