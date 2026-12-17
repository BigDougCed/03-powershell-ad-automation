#Requires -Modules ActiveDirectory
<#
.SYNOPSIS
    Offboards a leaver: disable, scramble password, remove groups, move to Disabled OU.

.DESCRIPTION
    Follows the Northwind leaver checklist:
      1. Export current group memberships (so access can be restored if HR made a mistake)
      2. Disable the account and reset the password to a random value
      3. Remove all group memberships except the primary group (Domain Users)
      4. Clear the manager field, write who/when/ticket into the description
      5. Move the account to OU=Disabled (no GPOs apply; deleted after 30 days)
    Nothing is deleted. Use -WhatIf to preview.

.EXAMPLE
    .\Invoke-UserOffboarding.ps1 -SamAccountName anna.schmidt -TicketNumber REQ-1077 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)][string[]]$SamAccountName,
    [Parameter(Mandatory)][ValidatePattern('^(INC|REQ)-\d+$')][string]$TicketNumber,
    [string]$OutputDirectory = (Join-Path (Split-Path $PSScriptRoot -Parent) 'output')
)

begin {
    $ErrorActionPreference = 'Stop'
    Import-Module ActiveDirectory
    Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\NorthwindTools.psm1') -Force
    $disabledOU = "OU=Disabled,OU=Northwind,$((Get-ADDomain).DistinguishedName)"
    if (-not (Test-Path $OutputDirectory)) { New-Item $OutputDirectory -ItemType Directory | Out-Null }
}

process {
    foreach ($sam in $SamAccountName) {
        try {
            $user = Get-ADUser -Identity $sam -Properties MemberOf, Description, Manager, Title, Department
            if (-not $PSCmdlet.ShouldProcess("$sam ($($user.Name))", 'Offboard user')) { continue }

            # 1. Backup group memberships
            # @() keeps it an array: with ONE group, PowerShell would return a single ADGroup object,
            # and ADGroup.Count is empty (found in the lab: 'removed from  group(s)')
            $groups = @($user.MemberOf | ForEach-Object { Get-ADGroup $_ })
            $backup = Join-Path $OutputDirectory ("offboarding-$sam-{0:yyyyMMdd}.csv" -f (Get-Date))
            $groups | Select-Object Name, GroupScope, DistinguishedName | Export-Csv $backup -NoTypeInformation -Encoding UTF8
            Write-NLLog "$sam : group backup ($($groups.Count) groups) -> $backup"

            # 2. Disable + random password (kills cached credentials on next DC contact)
            Disable-ADAccount -Identity $user
            Set-ADAccountPassword -Identity $user -Reset -NewPassword (ConvertTo-NLSecureString (New-NLRandomPassword -Length 32))
            Write-NLLog "$sam : account disabled, password scrambled" -Level OK

            # 3. Remove group memberships (Domain Users is the primary group, not in MemberOf)
            foreach ($g in $groups) {
                Remove-ADGroupMember -Identity $g -Members $user -Confirm:$false
            }
            Write-NLLog "$sam : removed from $($groups.Count) group(s)" -Level OK

            # 4. Audit trail in the account itself
            $note = 'DISABLED {0:yyyy-MM-dd} by {1} - {2} - was: {3}, {4}' -f (Get-Date), [Environment]::UserName, $TicketNumber, $user.Title, $user.Department
            Set-ADUser -Identity $user -Description $note -Clear Manager

            # 5. Move to Disabled OU
            Move-ADObject -Identity $user.DistinguishedName -TargetPath $disabledOU
            Write-NLLog "$sam : moved to $disabledOU" -Level OK

            [pscustomobject]@{ User = $sam; Status = 'Offboarded'; GroupsRemoved = $groups.Count; Backup = $backup }
        } catch {
            Write-NLLog "$sam : FAILED - $($_.Exception.Message)" -Level ERROR
            [pscustomobject]@{ User = $sam; Status = "Failed: $($_.Exception.Message)"; GroupsRemoved = 0; Backup = $null }
        }
    }
}

end {
    Write-NLLog "Offboarding run finished (ticket $TicketNumber). Remaining manual steps: M365 licence/mailbox (project 04), device wipe (project 05), hardware return."
}
