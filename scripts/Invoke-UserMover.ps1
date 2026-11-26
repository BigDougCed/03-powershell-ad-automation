#Requires -Modules ActiveDirectory
<#
.SYNOPSIS
    Mover process: an employee changes department (e.g. Warehouse -> Sales).

.DESCRIPTION
    The forgotten part of joiner/mover/leaver. If movers keep their old groups, they collect
    access over the years ("permission creep"). This script:
      1. backs up the current group memberships (CSV)
      2. removes the OLD department group GG_<OldDept> (and optionally all other GG_ groups)
      3. adds the NEW department group GG_<NewDept>
      4. moves the account to OU=<NewDept>,OU=Users,OU=NordLicht
      5. updates department, title and manager and documents the ticket in the description
    Supports -WhatIf / -Confirm.

.EXAMPLE
    .\Invoke-UserMover.ps1 -SamAccountName sophie.krueger -NewDepartment Sales -NewTitle 'Vertriebsassistentin' `
        -NewManager anna.schmidt -TicketNumber REQ-1031 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)][string]$SamAccountName,
    [Parameter(Mandatory)][ValidateSet('Management', 'Sales', 'Accounting', 'Warehouse', 'IT')][string]$NewDepartment,
    [string]$NewTitle,
    [string]$NewManager,
    [Parameter(Mandatory)][ValidatePattern('^(INC|REQ)-\d+$')][string]$TicketNumber,
    # Also remove every other GG_* role group (except GG_AllStaff), not just the old department group
    [switch]$ResetRoleGroups,
    [string]$OutputDirectory = (Join-Path (Split-Path $PSScriptRoot -Parent) 'output')
)

$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\NordLichtTools.psm1') -Force

$rootDN = "OU=NordLicht,$((Get-ADDomain).DistinguishedName)"
$user = Get-ADUser -Identity $SamAccountName -Properties Department, Title, Manager, MemberOf, Description
$oldDepartment = $user.Department

if ($oldDepartment -eq $NewDepartment) { throw "$SamAccountName is already in $NewDepartment." }
if (-not $PSCmdlet.ShouldProcess("$($user.Name): $oldDepartment -> $NewDepartment", 'Move user to new department')) { return }

# 1. Backup
if (-not (Test-Path $OutputDirectory)) { New-Item $OutputDirectory -ItemType Directory | Out-Null }
$groups = @($user.MemberOf | ForEach-Object { Get-ADGroup $_ })
$backup = Join-Path $OutputDirectory ("mover-$SamAccountName-{0:yyyyMMdd-HHmm}.csv" -f (Get-Date))
$groups | Select-Object Name, GroupScope, DistinguishedName | Export-Csv $backup -NoTypeInformation -Encoding UTF8
Write-NLLog "$SamAccountName : group backup ($($groups.Count)) -> $backup"

# 2. Remove old access
$toRemove = if ($ResetRoleGroups) {
    $groups | Where-Object { $_.Name -like 'GG_*' -and $_.Name -ne 'GG_AllStaff' }
} else {
    $groups | Where-Object Name -eq "GG_$oldDepartment"
}
foreach ($g in $toRemove) {
    Remove-ADGroupMember -Identity $g -Members $user -Confirm:$false
    Write-NLLog "$SamAccountName : removed from $($g.Name)" -Level OK
}

# 3. New access
Add-ADGroupMember -Identity "GG_$NewDepartment" -Members $user
Write-NLLog "$SamAccountName : added to GG_$NewDepartment" -Level OK

# 4. Move OU
$targetOU = "OU=$NewDepartment,OU=Users,$rootDN"
Move-ADObject -Identity $user.DistinguishedName -TargetPath $targetOU
Write-NLLog "$SamAccountName : moved to $targetOU" -Level OK

# 5. Attributes + audit note
$set = @{ Identity = $SamAccountName; Department = $NewDepartment
          Description = ('Moved {0:yyyy-MM-dd} {1} -> {2} - {3}' -f (Get-Date), $oldDepartment, $NewDepartment, $TicketNumber) }
if ($NewTitle) { $set.Title = $NewTitle }
if ($NewManager) { $set.Manager = (Get-ADUser -Identity $NewManager).DistinguishedName }
Set-ADUser @set
Write-NLLog "$SamAccountName : department/title/manager updated ($TicketNumber)" -Level OK

Write-Host "`nDone. Tell the user to SIGN OUT and back in: new group memberships only apply to a new logon token." -ForegroundColor Yellow
Write-Host 'Check also: shared mailboxes, Teams channels and application roles from the old department (project 04).' -ForegroundColor Yellow
