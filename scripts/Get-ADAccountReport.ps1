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

    $base = @{ User = $u.SamAccountName; Name = $u.Name; Department = $u.Department; LastLogon = $u.LastLogonDate }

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

$summary = $findings | Group-Object Finding | Select-Object @{n = 'Finding'; e = { $_.Name } }, Count
$css = @'
<style>
 body { font-family: Segoe UI, Arial, sans-serif; margin: 24px; color: #222; }
 h1 { color: #0b4f8a; } table { border-collapse: collapse; margin-bottom: 24px; }
 th, td { border: 1px solid #ccc; padding: 6px 10px; text-align: left; font-size: 13px; }
 th { background: #0b4f8a; color: #fff; } tr:nth-child(even) { background: #f3f6fa; }
</style>
'@
$body  = "<h1>Northwind AD account report</h1><p>Generated $($now.ToString('yyyy-MM-dd HH:mm')) on $env:COMPUTERNAME - $($users.Count) accounts checked.</p>"
$body += '<h2>Summary</h2>' + ($summary | ConvertTo-Html -Fragment)
$body += '<h2>Findings</h2>' + ($findings | ConvertTo-Html -Fragment)
ConvertTo-Html -Head $css -Body $body -Title 'AD account report' | Set-Content $html -Encoding UTF8

Write-Host "Report: $html ($($findings.Count) findings)" -ForegroundColor Green
$summary | Format-Table -AutoSize
if ($Open) { Invoke-Item $html }
