#Requires -Modules ActiveDirectory
<#
.SYNOPSIS
    Weekly AD hygiene report (HTML + CSV): inactive, locked, expiring and risky accounts.

.DESCRIPTION
    Findings:
      - Inactive   : enabled accounts with no logon for -InactiveDays (default 90)
      - Locked     : currently locked-out accounts
      - Expiring   : passwords expiring within -ExpiryWarningDays (default 14)
      - NeverExpire: accounts with "password never expires" (should only be service accounts)
      - NeverLogged: enabled accounts that never logged on and are older than 14 days
      - Cleanup    : accounts in OU=Disabled for more than 30 days (ready for deletion review)
    Note: LastLogonDate (lastLogonTimestamp) replicates with up to ~14 days delay - fine for this purpose.

.EXAMPLE
    .\Get-ADAccountReport.ps1
    .\Get-ADAccountReport.ps1 -InactiveDays 60 -Open
#>
[CmdletBinding()]
param(
    [int]$InactiveDays = 90,
    [int]$ExpiryWarningDays = 14,
    [string]$OutputDirectory = (Join-Path (Split-Path $PSScriptRoot -Parent) 'output'),
    [switch]$Open
)

$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\NorthwindTools.psm1') -Force

$domain = Get-ADDomain
$searchBase = "OU=Northwind,$($domain.DistinguishedName)"
$disabledOU = "OU=Disabled,$searchBase"
$now = Get-Date

$users = Get-ADUser -Filter * -SearchBase $searchBase -Properties LastLogonDate, PasswordLastSet, PasswordNeverExpires,
          LockedOut, Enabled, whenCreated, whenChanged, Department, 'msDS-UserPasswordExpiryTimeComputed'

$findings = foreach ($u in $users) {
    $expiry = $null
    $raw = $u.'msDS-UserPasswordExpiryTimeComputed'
    if ($raw -and $raw -gt 0 -and $raw -lt [datetime]::MaxValue.ToFileTime()) { $expiry = [datetime]::FromFileTime($raw) }

    $base = @{ User = $u.SamAccountName; Name = $u.Name; Department = $u.Department
              LastLogon = if ($u.LastLogonDate) { $u.LastLogonDate.ToString('yyyy-MM-dd HH:mm') } else { 'never' } }

    if ($u.DistinguishedName -like "*$disabledOU") {
        if ($u.whenChanged -lt $now.AddDays(-30)) {
            [pscustomobject]($base + @{ Finding = 'Cleanup'; Detail = "In Disabled OU since $($u.whenChanged.ToString('yyyy-MM-dd'))" })
        }
        continue
    }
    if (-not $u.Enabled) { continue }

    if ($u.LockedOut) {
        [pscustomobject]($base + @{ Finding = 'Locked'; Detail = 'Account is locked out' })
    }
    if ($u.LastLogonDate -and $u.LastLogonDate -lt $now.AddDays(-$InactiveDays)) {
        [pscustomobject]($base + @{ Finding = 'Inactive'; Detail = "No logon for $([int]($now - $u.LastLogonDate).TotalDays) days" })
    }
    if (-not $u.LastLogonDate -and $u.whenCreated -lt $now.AddDays(-14)) {
        [pscustomobject]($base + @{ Finding = 'NeverLogged'; Detail = "Created $($u.whenCreated.ToString('yyyy-MM-dd')), never logged on" })
    }
    if ($u.PasswordNeverExpires -and $u.DistinguishedName -notlike '*OU=ServiceAccounts*') {
        [pscustomobject]($base + @{ Finding = 'NeverExpire'; Detail = 'Password never expires (not a service account)' })
    }
    if ($expiry -and $expiry -gt $now -and $expiry -lt $now.AddDays($ExpiryWarningDays)) {
        [pscustomobject]($base + @{ Finding = 'Expiring'; Detail = "Password expires $($expiry.ToString('yyyy-MM-dd'))" })
    }
}

$findings = @($findings | Sort-Object Finding, User | Select-Object Finding, User, Name, Department, LastLogon, Detail)

if (-not (Test-Path $OutputDirectory)) { New-Item $OutputDirectory -ItemType Directory | Out-Null }
$stamp = '{0:yyyyMMdd}' -f $now
$csv  = Join-Path $OutputDirectory "ad-report-$stamp.csv"
$html = Join-Path $OutputDirectory "ad-report-$stamp.html"
$findings | Export-Csv $csv -NoTypeInformation -Encoding UTF8 -Delimiter ';'

$summary = @($findings | Group-Object Finding | Select-Object @{n = 'Finding'; e = { $_.Name } }, Count)

# All accounts, so the report is useful even when there are no findings (found in the lab: a new domain
# has nothing to report, and an empty page looked like an error)
$overview = $users | Sort-Object Department, Name | ForEach-Object {
    $raw = $_.'msDS-UserPasswordExpiryTimeComputed'
    $exp = if ($raw -and $raw -gt 0 -and $raw -lt [datetime]::MaxValue.ToFileTime()) { [datetime]::FromFileTime($raw).ToString('yyyy-MM-dd') }
           elseif ($raw -eq 0) { 'must change at next logon' } else { 'never' }
    [pscustomobject]@{
        User           = $_.SamAccountName
        Name           = $_.Name
        Department     = $_.Department
        Status         = if ($_.DistinguishedName -like "*$disabledOU") { 'WARN' } elseif ($_.LockedOut) { 'CRIT' } elseif ($_.Enabled) { 'OK' } else { 'WARN' }
        Note           = if ($_.DistinguishedName -like "*$disabledOU") { 'Leaver (OU=Disabled)' } elseif ($_.LockedOut) { 'Locked out' } elseif (-not $_.Enabled) { 'Disabled' } else { '' }
        LastLogon      = if ($_.LastLogonDate) { $_.LastLogonDate.ToString('yyyy-MM-dd HH:mm') } else { 'never' }
        PasswordExpiry = $exp
    }
}

$subtitle = 'Generated {0:yyyy-MM-dd HH:mm} on {1} - {2} accounts checked - inactive > {3} days, password expiring within {4} days' -f $now, $env:COMPUTERNAME, @($users).Count, $InactiveDays, $ExpiryWarningDays
ConvertTo-NLHtmlReport -Title 'Northwind AD account report' -Subtitle $subtitle -Sections ([ordered]@{
    'Summary'              = $summary
    'Findings'             = $findings
    'All accounts checked' = $overview
}) | Set-Content $html -Encoding UTF8

Write-Host "Report: $html ($($findings.Count) findings)" -ForegroundColor Green
$summary | Format-Table -AutoSize
if ($Open) { Invoke-Item $html }
