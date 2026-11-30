<#
.SYNOPSIS
    1st-level "first look" on a Windows client: one command, one report to attach to the ticket.

.DESCRIPTION
    Runs on the user's PC (via Quick Assist / remote session). No admin rights or AD module needed.
    Checks the things behind most help desk tickets:
      - network adapter, IP, gateway, DNS servers (APIPA? public DNS instead of DC?)
      - DNS resolution of the domain and the DC, LDAP/SMB reachability
      - time difference to the DC (Kerberos fails above 5 minutes, see project 10)
      - free disk space on C:, uptime / pending reboot
      - last Group Policy refresh, mapped drives, default printer
    Output: colour summary in the console + an HTML report in %TEMP% (or -OutputPath).

.EXAMPLE
    .\Invoke-ClientDiagnostics.ps1 -TicketNumber INC-1004
    .\Invoke-ClientDiagnostics.ps1 -DomainController nw-dc01.corp.northwind.internal -Open
#>
[CmdletBinding()]
param(
    [string]$TicketNumber = 'n/a',
    [string]$DomainName = 'corp.northwind.internal',
    [string]$DomainController = 'nw-dc01.corp.northwind.internal',
    [string]$ExpectedDnsServer = '10.10.10.10',
    [string]$OutputPath = (Join-Path $env:TEMP ('diag-{0}-{1:yyyyMMdd-HHmm}.html' -f $env:COMPUTERNAME, (Get-Date))),
    [switch]$Open
)

$ErrorActionPreference = 'Continue'
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\NorthwindTools.psm1') -Force

$results = [System.Collections.Generic.List[object]]::new()
function Add-Check([string]$Area, [string]$Check, [string]$Status, [string]$Detail, [string]$Hint = '') {
    $results.Add([pscustomobject]@{ Area = $Area; Check = $Check; Status = $Status; Detail = $Detail; Hint = $Hint })
}

# --- Network ----------------------------------------------------------------
$cfg = Get-NetIPConfiguration -ErrorAction SilentlyContinue |
       Where-Object { $_.NetAdapter.Status -eq 'Up' -and $_.IPv4Address } | Select-Object -First 1
if (-not $cfg) {
    Add-Check 'Network' 'Active adapter' 'CRIT' 'No connected adapter with IPv4' 'Cable / Wi-Fi / docking station? Adapter disabled?'
} else {
    $ip = $cfg.IPv4Address.IPAddress
    $dns = @($cfg.DNSServer | Where-Object AddressFamily -eq 2 | Select-Object -ExpandProperty ServerAddresses)
    Add-Check 'Network' 'Adapter' 'OK' "$($cfg.InterfaceAlias) ($($cfg.NetAdapter.LinkSpeed))"
    if ($ip -like '169.254.*') {
        Add-Check 'Network' 'IP address' 'CRIT' $ip 'APIPA: no DHCP answer. Check VLAN/port, DHCP scope (KB-DE-03, network lab T1)'
    } else {
        Add-Check 'Network' 'IP address' 'OK' "$ip / gateway $($cfg.IPv4DefaultGateway.NextHop)"
    }
    if ($dns -contains $ExpectedDnsServer) {
        Add-Check 'Network' 'DNS servers' 'OK' ($dns -join ', ')
    } else {
        Add-Check 'Network' 'DNS servers' 'CRIT' ($dns -join ', ') "Expected $ExpectedDnsServer. Manually set public DNS? (ticket INC-1004)"
    }
}

# --- Name resolution & DC reachability ---------------------------------------
try {
    $srv = Resolve-DnsName "_ldap._tcp.dc._msdcs.$DomainName" -Type SRV -ErrorAction Stop | Where-Object Type -eq 'SRV' | Select-Object -First 1
    Add-Check 'Domain' 'DC lookup (SRV)' 'OK' $srv.NameTarget
} catch {
    Add-Check 'Domain' 'DC lookup (SRV)' 'CRIT' 'Domain controller not found in DNS' 'DNS server wrong or DC/DNS down'
}
foreach ($port in 389, 445) {
    $name = @{ 389 = 'LDAP (logon)'; 445 = 'SMB (file shares)' }[$port]
    $ok = Test-NetConnection -ComputerName $DomainController -Port $port -InformationLevel Quiet -WarningAction SilentlyContinue
    if ($ok) { Add-Check 'Domain' $name 'OK' "$DomainController`:$port reachable" }
    else     { Add-Check 'Domain' $name 'CRIT' "$DomainController`:$port NOT reachable" 'Off-site without VPN? DC down? Firewall?' }
}

# --- Time skew (Kerberos) -----------------------------------------------------
$w32 = & w32tm.exe /stripchart /computer:$DomainController /samples:1 /dataonly 2>$null | Select-Object -Last 1
if ($w32 -match '([+-]\d+\.\d+)s') {
    $offset = [math]::Abs([double]$Matches[1])
    $status = Get-NLHealthStatus -Value $offset -Warning 60 -Critical 300 -HigherIsWorse
    Add-Check 'Domain' 'Time difference to DC' $status ("{0:N1} s" -f $offset) $(if ($status -ne 'OK') { 'Kerberos fails above 300 s: w32tm /resync (project 10)' })
} else {
    Add-Check 'Domain' 'Time difference to DC' 'WARN' 'Could not measure' 'DC not reachable or w32tm blocked'
}

# --- Disk, uptime, reboot -----------------------------------------------------
$c = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'"
$freePct = [math]::Round(100 * $c.FreeSpace / $c.Size, 1)
$status = Get-NLHealthStatus -Value $freePct -Warning 15 -Critical 5
Add-Check 'System' 'Free space C:' $status ("{0} % ({1:N1} GB)" -f $freePct, ($c.FreeSpace / 1GB)) $(if ($status -ne 'OK') { 'Storage Sense, OneDrive Files On-Demand (ticket INC-1012)' })

$os = Get-CimInstance Win32_OperatingSystem
$uptimeDays = [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalDays, 1)
$status = Get-NLHealthStatus -Value $uptimeDays -Warning 7 -Critical 30 -HigherIsWorse
Add-Check 'System' 'Uptime' $status "$uptimeDays days (last boot $($os.LastBootUpTime.ToString('yyyy-MM-dd HH:mm')))" $(if ($status -ne 'OK') { 'Restart pending for a long time: ask the user to restart' })
Add-Check 'System' 'OS' 'OK' "$($os.Caption) build $($os.BuildNumber)"

$pending = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
           (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
Add-Check 'System' 'Reboot pending' $(if ($pending) { 'WARN' } else { 'OK' }) $(if ($pending) { 'Yes' } else { 'No' }) $(if ($pending) { 'Updates waiting for a restart' })

# --- Group Policy, drives, printer -------------------------------------------
$gpKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Group Policy\State\Machine\Extension-List\{00000000-0000-0000-0000-000000000000}'
$gp = Get-ItemProperty $gpKey -ErrorAction SilentlyContinue
if ($gp -and $gp.EndTimeHi) {
    # DWORDs come back as signed Int32: mask the low part to 32 bits before combining
    $last = [datetime]::FromFileTime(([int64]$gp.EndTimeHi -shl 32) -bor ([int64]$gp.EndTimeLo -band 4294967295L))
    $hours = [math]::Round(((Get-Date) - $last).TotalHours, 1)
    $status = Get-NLHealthStatus -Value $hours -Warning 24 -Critical 168 -HigherIsWorse
    Add-Check 'Policy' 'Last computer GPO refresh' $status "$($last.ToString('yyyy-MM-dd HH:mm')) ($hours h ago)" $(if ($status -ne 'OK') { 'gpupdate /force; check DC reachability' })
} else {
    Add-Check 'Policy' 'Last computer GPO refresh' 'WARN' 'Unknown' 'Not domain-joined, or never processed'
}

$drives = @(Get-CimInstance Win32_MappedLogicalDisk -ErrorAction SilentlyContinue | ForEach-Object { "$($_.DeviceID) $($_.ProviderName)" })
Add-Check 'User' 'Mapped drives' $(if ($drives) { 'OK' } else { 'WARN' }) $(if ($drives) { $drives -join '; ' } else { 'none' }) $(if (-not $drives) { 'Group membership? Sign out/in? (KB-DE-03)' })

$printer = Get-CimInstance Win32_Printer -Filter 'Default=TRUE' -ErrorAction SilentlyContinue
Add-Check 'User' 'Default printer' 'OK' $(if ($printer) { $printer.Name } else { 'none' })

# --- Output -------------------------------------------------------------------
$colors = @{ OK = 'Green'; WARN = 'Yellow'; CRIT = 'Red' }
Write-Host "`n=== Client diagnostics: $env:COMPUTERNAME / $env:USERNAME / $TicketNumber ===" -ForegroundColor Cyan
foreach ($r in $results) {
    Write-Host ('[{0,-4}] {1,-8} {2,-28} {3}' -f $r.Status, $r.Area, $r.Check, $r.Detail) -ForegroundColor $colors[$r.Status]
    if ($r.Hint) { Write-Host ('       -> {0}' -f $r.Hint) -ForegroundColor DarkGray }
}

$summary = $results | Group-Object Status | ForEach-Object { [pscustomobject]@{ Status = $_.Name; Count = $_.Count } }
$html = ConvertTo-NLHtmlReport -Title "Client diagnostics $env:COMPUTERNAME" `
          -Subtitle ('User {0} - ticket {1} - {2:yyyy-MM-dd HH:mm}' -f $env:USERNAME, $TicketNumber, (Get-Date)) `
          -Sections ([ordered]@{ 'Summary' = $summary; 'Checks' = $results })
Set-Content -Path $OutputPath -Value $html -Encoding UTF8
Write-Host "`nReport: $OutputPath  (attach it to the ticket)" -ForegroundColor Cyan
if ($Open) { Invoke-Item $OutputPath }
