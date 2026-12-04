<#
.SYNOPSIS
    Manage Windows Ethernet adapter + firewall state for Direct Ethernet Jio STB unlock.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\eth_net.ps1 -Action list
    powershell -ExecutionPolicy Bypass -File .\scripts\eth_net.ps1 -Action setup -Adapter "Ethernet"
    powershell -ExecutionPolicy Bypass -File .\scripts\eth_net.ps1 -Action restore

.NOTES
    -Action restore puts the adapter back on DHCP and enables the Windows firewall
    (the setup step disables it only for the duration of the unlock). Pass
    -RestoreStatic to put back the saved static IPv4/DNS instead of DHCP.
#>
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("list", "setup", "restore")]
    [string]$Action,

    [string]$Adapter = "",
    [string]$Ip = "192.168.10.1",
    [string]$SubnetMask = "255.255.255.0",
    [string]$StateFile = "",
    [switch]$RestoreStatic
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$logsDir = Join-Path $repoRoot "logs"
if (-not (Test-Path $logsDir)) { New-Item -ItemType Directory -Path $logsDir -Force | Out-Null }
if (-not $StateFile) {
    $StateFile = Join-Path $logsDir "eth_prev_state.json"
}
$logFile = Join-Path $logsDir "eth_net.log"

function Write-Log([string]$msg) {
    $line = "[{0}] {1}" -f (Get-Date -Format "HH:mm:ss"), $msg
    Add-Content -Path $logFile -Value $line -Encoding UTF8
}

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-SelfElevate {
    $argList = @(
        "-NoLogo", "-NoProfile", "-ExecutionPolicy", "Bypass",
        "-File", "`"$PSCommandPath`"",
        "-Action", $Action,
        "-Ip", $Ip,
        "-SubnetMask", $SubnetMask,
        "-StateFile", "`"$StateFile`""
    )
    if ($Adapter) {
        $argList += @("-Adapter", "`"$Adapter`"")
    }
    if ($RestoreStatic) {
        $argList += "-RestoreStatic"
    }
    $proc = Start-Process -FilePath "powershell.exe" -ArgumentList $argList -Verb RunAs -Wait -PassThru -WindowStyle Hidden
    exit $proc.ExitCode
}

function Get-EthAdapters {
    Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object {
        $_.InterfaceDescription -notmatch "Wi-Fi|Wireless|WLAN|802\.11|Bluetooth"
    } | Sort-Object -Property @{Expression = { $_.Status -eq "Up" }; Descending = $true }, Name
}

if ($Action -eq "list") {
    $adapters = @(Get-EthAdapters)
    if ($adapters.Count -eq 0) {
        $adapters = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
            $_.Name -match "Ethernet" -or $_.InterfaceDescription -match "Ethernet|Realtek|Intel|Killer|ASIX|TP-Link|USB"
        })
    }
    foreach ($a in $adapters) {
        Write-Output ("{0}|{1}|{2}|{3}" -f $a.Name, $a.Status, $a.LinkSpeed, $a.InterfaceDescription)
    }
    exit 0
}

if (-not (Test-IsAdmin)) {
    Invoke-SelfElevate
}

$fwGroup = "JioSTB_Eth_Unlock"

try {
    if ($Action -eq "setup") {
        if (-not $Adapter) {
            throw "Adapter name is required for -Action setup."
        }
        Write-Log "setup start: Adapter='$Adapter' Ip=$Ip"

        $nic = Get-NetAdapter -Name $Adapter -ErrorAction Stop

        # Save previous IPv4 + firewall state once so restore puts everything back cleanly
        if (-not (Test-Path $StateFile)) {
            $ipif = Get-NetIPInterface -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
            $curIp = Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Where-Object { $_.PrefixOrigin -ne "WellKnown" } | Select-Object -First 1
            $curGw = Get-NetRoute -InterfaceIndex $nic.ifIndex -DestinationPrefix "0.0.0.0/0" -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Select-Object -First 1
            $curDns = (Get-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses

            $fwMap = [ordered]@{}
            foreach ($prof in (Get-NetFirewallProfile -ErrorAction SilentlyContinue)) {
                $fwMap[[string]$prof.Name] = [bool]$prof.Enabled
            }

            $state = [ordered]@{
                Adapter          = $Adapter
                Dhcp             = if ($ipif) { [string]$ipif.Dhcp } else { "Enabled" }
                IPAddress        = if ($curIp) { [string]$curIp.IPAddress } else { "" }
                PrefixLength     = if ($curIp) { [int]$curIp.PrefixLength } else { 24 }
                Gateway          = if ($curGw) { [string]$curGw.NextHop } else { "" }
                Dns              = @($curDns)
                FirewallProfiles = $fwMap
            }
            $state | ConvertTo-Json -Depth 4 | Set-Content -Path $StateFile -Encoding UTF8
            Write-Log "saved previous state to $StateFile"
        } else {
            # Backfill FirewallProfiles if state file came from an earlier partial run
            $existingState = Get-Content -Path $StateFile -Raw | ConvertFrom-Json
            if (-not $existingState.PSObject.Properties["FirewallProfiles"]) {
                $fwMap = [ordered]@{}
                foreach ($prof in (Get-NetFirewallProfile -ErrorAction SilentlyContinue)) {
                    $fwMap[[string]$prof.Name] = [bool]$prof.Enabled
                }
                $existingState | Add-Member -NotePropertyName "FirewallProfiles" -NotePropertyValue $fwMap
                $existingState | ConvertTo-Json -Depth 4 | Set-Content -Path $StateFile -Encoding UTF8
                Write-Log "added FirewallProfiles to existing $StateFile"
            }
        }

        # Set static IPv4 + DNS cleanly via NetTCPIP cmdlets
        Set-NetIPInterface -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -Dhcp Disabled -ErrorAction SilentlyContinue
        Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -ne $Ip } |
            Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue

        $existing = Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -IPAddress $Ip -ErrorAction SilentlyContinue
        if (-not $existing) {
            New-NetIPAddress -InterfaceIndex $nic.ifIndex -IPAddress $Ip -PrefixLength 24 -ErrorAction Stop | Out-Null
        }
        Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses @($Ip) -ErrorAction Stop
        Write-Log "configured $Adapter -> $Ip/24, DNS=$Ip"

        # Add allow rules AND temporarily disable Windows Firewall so DHCP/DNS/CWMP aren't blocked
        Get-NetFirewallRule -Group $fwGroup -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
        New-NetFirewallRule -DisplayName "JioSTB DHCP (UDP 67)"   -Group $fwGroup -Direction Inbound -Protocol UDP -LocalPort 67        -Action Allow -Profile Any | Out-Null
        New-NetFirewallRule -DisplayName "JioSTB DNS (UDP 53)"    -Group $fwGroup -Direction Inbound -Protocol UDP -LocalPort 53        -Action Allow -Profile Any | Out-Null
        New-NetFirewallRule -DisplayName "JioSTB CWMP (TCP 8443)" -Group $fwGroup -Direction Inbound -Protocol TCP -LocalPort 8443,9443 -Action Allow -Profile Any | Out-Null
        Set-NetFirewallProfile -Profile Domain,Private,Public -Enabled False -ErrorAction Stop
        Write-Log "firewall temporarily disabled + rules added ($fwGroup)"

        Write-Output "Configured $Adapter -> $Ip ($SubnetMask) and temporarily disabled Windows Firewall."
        exit 0
    }

    if ($Action -eq "restore") {
        Write-Log "restore start: Adapter='$Adapter'"
        Get-NetFirewallRule -Group $fwGroup -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue

        # Always turn the firewall back on: setup disabled it only for the unlock.
        Set-NetFirewallProfile -Profile Domain,Private,Public -Enabled True -ErrorAction SilentlyContinue
        Write-Log "Windows Firewall profiles enabled"

        $state = $null
        if (Test-Path $StateFile) {
            $state = Get-Content -Path $StateFile -Raw | ConvertFrom-Json
        }

        $targetAdapter = $Adapter
        if (-not $targetAdapter -and $state) { $targetAdapter = [string]$state.Adapter }
        $nic = if ($targetAdapter) { Get-NetAdapter -Name $targetAdapter -ErrorAction SilentlyContinue } else { $null }
        if (-not $nic -and $state) {
            # Adapter was renamed/removed: fall back to the first physical Ethernet NIC.
            $nic = @(Get-EthAdapters) | Select-Object -First 1
        }

        if ($nic) {
            Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue

            $useStatic = $RestoreStatic -and $state -and ([string]$state.Dhcp -ne "Enabled") -and ([string]$state.IPAddress)
            if ($useStatic) {
                Set-NetIPInterface -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -Dhcp Disabled -ErrorAction SilentlyContinue
                $newIpArgs = @{
                    InterfaceIndex = $nic.ifIndex
                    IPAddress      = [string]$state.IPAddress
                    PrefixLength   = [int]$state.PrefixLength
                }
                if ($state.Gateway) { $newIpArgs.DefaultGateway = [string]$state.Gateway }
                New-NetIPAddress @newIpArgs | Out-Null
                if ($state.Dns -and $state.Dns.Count -gt 0) {
                    Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses @($state.Dns) | Out-Null
                } else {
                    Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ResetServerAddresses -ErrorAction SilentlyContinue
                }
                Write-Log "restored $($nic.Name) to $($state.IPAddress)/$($state.PrefixLength)"
            } else {
                Set-NetIPInterface -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -Dhcp Enabled -ErrorAction SilentlyContinue
                Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ResetServerAddresses -ErrorAction SilentlyContinue
                Write-Log "restored $($nic.Name) to DHCP"
            }
        } else {
            Write-Log "no Ethernet adapter found to restore"
        }

        Remove-Item -Path $StateFile -Force -ErrorAction SilentlyContinue
        Write-Output "Windows Firewall enabled; Ethernet adapter restored."
        exit 0
    }
} catch {
    Write-Log ("ERROR: " + $_.Exception.Message)
    Write-Error $_.Exception.Message
    exit 1
}
