#Requires -Modules ActiveDirectory
<#
.SYNOPSIS
    1st-level help desk tool: show account status, unlock, and reset a password.

.DESCRIPTION
    The most common help desk ticket ("I'm locked out / forgot my password"), done safely:
      - shows Enabled / LockedOut / last bad password / password age so you can explain the cause
      - unlocks the account
      - optionally sets a temporary password (+ change at next logon) and shows it once
      - logs who did what for which ticket
    Verify the caller's identity (callback / manager confirmation) BEFORE running this.

.EXAMPLE
    .\Reset-HelpdeskPassword.ps1 -SamAccountName anna.schmidt -TicketNumber INC-2031 -UnlockOnly
    .\Reset-HelpdeskPassword.ps1 -SamAccountName anna.schmidt -TicketNumber INC-2031
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)][string]$SamAccountName,
    [Parameter(Mandatory)][ValidatePattern('^(INC|REQ)-\d+$')][string]$TicketNumber,
    [switch]$UnlockOnly
)

$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\NorthwindTools.psm1') -Force

$user = Get-ADUser -Identity $SamAccountName -Properties Enabled, LockedOut, LastBadPasswordAttempt, BadLogonCount,
                                                       PasswordLastSet, PasswordExpired, LastLogonDate, Department

Write-Host "`n=== Account status: $($user.Name) ($SamAccountName) ===" -ForegroundColor Cyan
[pscustomobject]@{
    Department          = $user.Department
    Enabled             = $user.Enabled
    LockedOut           = $user.LockedOut
    BadLogonCount       = $user.BadLogonCount
    LastBadPassword     = $user.LastBadPasswordAttempt
    PasswordLastSet     = $user.PasswordLastSet
    PasswordExpired     = $user.PasswordExpired
    LastLogon           = $user.LastLogonDate
} | Format-List

if (-not $user.Enabled) {
    Write-NLLog "$SamAccountName is DISABLED - not unlocking. Check with HR/manager (leaver?) - $TicketNumber" -Level WARN
    return
}

if ($user.LockedOut -and $PSCmdlet.ShouldProcess($SamAccountName, 'Unlock account')) {
    Unlock-ADAccount -Identity $user
    Write-NLLog "$SamAccountName unlocked - $TicketNumber" -Level OK
} elseif (-not $user.LockedOut) {
    Write-Host 'Account is not locked.' -ForegroundColor Gray
}

if ($UnlockOnly) { return }

if ($PSCmdlet.ShouldProcess($SamAccountName, 'Reset password (temporary, must change at next logon)')) {
    $temp = New-NLRandomPassword -Length 14
    Set-ADAccountPassword -Identity $user -Reset -NewPassword (ConvertTo-NLSecureString $temp)
    Set-ADUser -Identity $user -ChangePasswordAtLogon $true
    Write-NLLog "$SamAccountName password reset (temporary) - $TicketNumber" -Level OK

    Write-Host "`nTemporary password (tell the user by phone, do NOT put it in the ticket):" -ForegroundColor Yellow
    Write-Host "    $temp`n" -ForegroundColor Yellow
    Write-Host 'User must choose a new password at next logon. If they use a laptop off-site, they need a VPN/line-of-sight to the DC first.' -ForegroundColor Gray
}
