#Requires -Modules ActiveDirectory
<#
.SYNOPSIS
    Hardware/software inventory of all domain computers via CIM (WinRM), as HTML + CSV.

.DESCRIPTION
    For every enabled computer in OU=Northwind (or -ComputerName):
      model, serial number (for warranty/asset list), CPU, RAM, OS + build, last boot,
      free space on C:, BitLocker status of C:, logged-on user.
    Offline computers are listed too, with their last logon date from AD.
    Uses one CIM session per computer (WinRM, enabled by default on Windows Server, via GPO on clients).

.EXAMPLE
    .\Get-ComputerInventory.ps1 -Open
    .\Get-ComputerInventory.ps1 -ComputerName NW-WS-001, NW-WS-002
#>
[CmdletBinding()]
param(
    [string[]]$ComputerName,
    [string]$OutputDirectory = (Join-Path (Split-Path $PSScriptRoot -Parent) 'output'),
    [int]$TimeoutSeconds = 10,
    [switch]$Open
)

$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\NorthwindTools.psm1') -Force

$searchBase = "OU=Northwind,$((Get-ADDomain).DistinguishedName)"
$adComputers = if ($ComputerName) {
    $ComputerName | ForEach-Object { Get-ADComputer $_ -Properties LastLogonDate, OperatingSystem }
} else {
    Get-ADComputer -Filter 'Enabled -eq $true' -SearchBase $searchBase -Properties LastLogonDate, OperatingSystem
}

$sessionOption = New-CimSessionOption -Protocol Wsman
$inventory = foreach ($pc in $adComputers) {
    $name = $pc.DNSHostName
    if (-not $name) { $name = $pc.Name }
    Write-Progress -Activity 'Inventory' -Status $name
    $session = $null
    try {
        $session = New-CimSession -ComputerName $name -SessionOption $sessionOption -OperationTimeoutSec $TimeoutSeconds -ErrorAction Stop
        $cs   = Get-CimInstance -CimSession $session Win32_ComputerSystem
        $bios = Get-CimInstance -CimSession $session Win32_BIOS
        $os   = Get-CimInstance -CimSession $session Win32_OperatingSystem
        $cpu  = Get-CimInstance -CimSession $session Win32_Processor | Select-Object -First 1
        $disk = Get-CimInstance -CimSession $session Win32_LogicalDisk -Filter "DeviceID='C:'"
        $bl   = Get-CimInstance -CimSession $session -Namespace 'root/CIMV2/Security/MicrosoftVolumeEncryption' `
                  -ClassName Win32_EncryptableVolume -Filter "DriveLetter='C:'" -ErrorAction SilentlyContinue
        $freePct = [math]::Round(100 * $disk.FreeSpace / $disk.Size, 1)

        [pscustomobject]@{
            Computer    = $pc.Name
            Online      = 'Yes'
            Model       = "$($cs.Manufacturer) $($cs.Model)".Trim()
            Serial      = $bios.SerialNumber
            CPU         = $cpu.Name.Trim()
            RAM_GB      = [math]::Round($cs.TotalPhysicalMemory / 1GB)
            OS          = "$($os.Caption -replace 'Microsoft ', '') ($($os.BuildNumber))"
            LastBoot    = $os.LastBootUpTime.ToString('yyyy-MM-dd HH:mm')
            FreeC       = "$freePct %"
            DiskStatus  = Get-NLHealthStatus -Value $freePct -Warning 15 -Critical 5
            BitLocker   = switch ($bl.ProtectionStatus) { 1 { 'OK' } 0 { 'CRIT' } default { 'n/a' } }
            User        = $cs.UserName
        }
    } catch {
        [pscustomobject]@{
            Computer = $pc.Name; Online = 'No'; Model = ''; Serial = ''; CPU = ''; RAM_GB = ''
            OS = $pc.OperatingSystem; LastBoot = ''; FreeC = ''; DiskStatus = 'WARN'; BitLocker = 'n/a'
            User = "Last AD logon: $(if ($pc.LastLogonDate) { $pc.LastLogonDate.ToString('yyyy-MM-dd') } else { 'never' })"
        }
    } finally {
        if ($session) { Remove-CimSession $session }
    }
}
Write-Progress -Activity 'Inventory' -Completed

$inventory = @($inventory | Sort-Object Online, Computer)
if (-not (Test-Path $OutputDirectory)) { New-Item $OutputDirectory -ItemType Directory | Out-Null }
$stamp = '{0:yyyyMMdd}' -f (Get-Date)
$csv = Join-Path $OutputDirectory "inventory-$stamp.csv"
$htmlFile = Join-Path $OutputDirectory "inventory-$stamp.html"
$inventory | Export-Csv $csv -NoTypeInformation -Encoding UTF8 -Delimiter ';'

$attention = @($inventory | Where-Object { $_.DiskStatus -ne 'OK' -or $_.BitLocker -eq 'CRIT' })
$summary = [pscustomobject]@{
    Computers    = $inventory.Count
    Online       = @($inventory | Where-Object Online -eq 'Yes').Count
    NeedAction   = $attention.Count
}
ConvertTo-NLHtmlReport -Title 'Northwind computer inventory' `
    -Sections ([ordered]@{ 'Summary' = $summary; 'Needs attention' = $attention; 'All computers' = $inventory }) |
    Set-Content $htmlFile -Encoding UTF8

$inventory | Format-Table Computer, Online, Model, OS, FreeC, DiskStatus, BitLocker -AutoSize
Write-Host "CSV: $csv`nHTML: $htmlFile" -ForegroundColor Green
if ($Open) { Invoke-Item $htmlFile }
