#Requires -Modules ActiveDirectory
<#
.SYNOPSIS
    Finds computer accounts that haven't logged on for a long time, then disables and parks them.

.DESCRIPTION
    Old computer accounts (sold, stolen or reinstalled devices) are a security risk and make
    reports and licence counts wrong. Two-stage cleanup, nothing is deleted:
      Stage 1 (default): REPORT only, nothing changes
      Stage 2 (-Disable): disable + move to OU=Disabled + note in the description
    Deleting is a separate step after a waiting period (e.g. 30 days, BitLocker keys exported first).

    Servers and accounts listed in -Exclude are never touched.

.EXAMPLE
    .\Invoke-StaleComputerCleanup.ps1                       # report only
    .\Invoke-StaleComputerCleanup.ps1 -Disable -TicketNumber REQ-1040 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [ValidateRange(30, 365)][int]$InactiveDays = 90,
    [switch]$Disable,
    [ValidatePattern('^(INC|REQ)-\d+$')][string]$TicketNumber,
    [string[]]$Exclude = @(),
    [string]$OutputDirectory = (Join-Path (Split-Path $PSScriptRoot -Parent) 'output')
)

$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\NorthwindTools.psm1') -Force

if ($Disable -and -not $TicketNumber) { throw '-Disable needs a -TicketNumber (change documentation).' }

$rootDN     = "OU=Northwind,$((Get-ADDomain).DistinguishedName)"
$disabledOU = "OU=Disabled,$rootDN"
$cutoff     = (Get-Date).AddDays(-$InactiveDays)

# lastLogonTimestamp replicates with up to ~14 days delay, which is fine for a 90-day threshold
$stale = Get-ADComputer -Filter 'Enabled -eq $true' -SearchBase $rootDN `
            -Properties LastLogonDate, PasswordLastSet, OperatingSystem, whenCreated, Description |
         Where-Object {
             $_.DistinguishedName -notlike '*OU=Servers,*' -and
             $_.OperatingSystem -notlike '*Server*' -and
             $_.Name -notin $Exclude -and
             $_.whenCreated -lt $cutoff -and
             (-not $_.LastLogonDate -or $_.LastLogonDate -lt $cutoff)
         } |
         Select-Object Name, OperatingSystem,
             @{ n = 'LastLogon'; e = { if ($_.LastLogonDate) { $_.LastLogonDate.ToString('yyyy-MM-dd') } else { 'never' } } },
             @{ n = 'DaysInactive'; e = { if ($_.LastLogonDate) { [int]((Get-Date) - $_.LastLogonDate).TotalDays } else { $null } } },
             @{ n = 'PwdLastSet'; e = { if ($_.PasswordLastSet) { $_.PasswordLastSet.ToString('yyyy-MM-dd') } } },
             DistinguishedName

if (-not (Test-Path $OutputDirectory)) { New-Item $OutputDirectory -ItemType Directory | Out-Null }
$csv = Join-Path $OutputDirectory ('stale-computers-{0:yyyyMMdd}.csv' -f (Get-Date))
@($stale) | Export-Csv $csv -NoTypeInformation -Encoding UTF8 -Delimiter ';'
Write-NLLog "Found $(@($stale).Count) computer(s) inactive > $InactiveDays days -> $csv"
$stale | Format-Table Name, OperatingSystem, LastLogon, DaysInactive -AutoSize

if (-not $Disable) {
    Write-Host 'Report only. Review the list (devices in a drawer? long-term sick leave?), then run with -Disable.' -ForegroundColor Yellow
    return
}

foreach ($pc in $stale) {
    if (-not $PSCmdlet.ShouldProcess($pc.Name, "Disable and move to $disabledOU")) { continue }
    try {
        Disable-ADAccount -Identity $pc.DistinguishedName
        Set-ADComputer -Identity $pc.DistinguishedName -Description ('Disabled {0:yyyy-MM-dd} stale ({1} d) - {2}' -f (Get-Date), $pc.DaysInactive, $TicketNumber)
        Move-ADObject -Identity $pc.DistinguishedName -TargetPath $disabledOU
        Write-NLLog "$($pc.Name) disabled and moved ($TicketNumber)" -Level OK
    } catch {
        Write-NLLog "$($pc.Name) FAILED: $($_.Exception.Message)" -Level ERROR
    }
}
Write-Host 'Before deleting later: export BitLocker recovery keys of these computers (they are stored on the computer object).' -ForegroundColor Yellow
