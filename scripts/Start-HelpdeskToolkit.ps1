<#
.SYNOPSIS
    Menu for the service desk: all scripts of this repo behind one simple text menu.

.DESCRIPTION
    1st-level colleagues don't need to remember script names or parameters. The menu asks for
    the ticket number and the user name, and always offers a -WhatIf preview before a change.

.EXAMPLE
    .\Start-HelpdeskToolkit.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot

function Read-Ticket {
    do { $t = (Read-Host 'Ticket number (e.g. INC-2001 / REQ-1001)').Trim().ToUpper() } until ($t -match '^(INC|REQ)-\d+$')
    $t
}
function Read-User { (Read-Host 'Username (firstname.lastname)').Trim().ToLower() }
function Confirm-Run([scriptblock]$Preview, [scriptblock]$Run) {
    Write-Host "`n--- Preview (-WhatIf) ---" -ForegroundColor Cyan
    & $Preview
    if ((Read-Host "`nRun for real? (y/N)") -eq 'y') { & $Run } else { Write-Host 'Cancelled.' -ForegroundColor Yellow }
}

$menu = [ordered]@{
    '1' = 'Unlock account / reset password'
    '2' = 'Client diagnostics (run on the user''s PC)'
    '3' = 'Onboarding from HR CSV'
    '4' = 'Mover (department change)'
    '5' = 'Offboarding (leaver)'
    '6' = 'AD account hygiene report'
    '7' = 'Computer inventory'
    '8' = 'Stale computer accounts (report)'
    '9' = 'File share access review'
    'Q' = 'Quit'
}

while ($true) {
    Clear-Host
    Write-Host '=============================================' -ForegroundColor DarkCyan
    Write-Host '   Northwind IT - Service Desk Toolkit' -ForegroundColor White
    Write-Host "   $env:USERDOMAIN\$env:USERNAME on $env:COMPUTERNAME" -ForegroundColor DarkGray
    Write-Host '=============================================' -ForegroundColor DarkCyan
    $menu.GetEnumerator() | ForEach-Object { Write-Host ("  [{0}] {1}" -f $_.Key, $_.Value) }
    $choice = (Read-Host "`nChoose").Trim().ToUpper()

    try {
        switch ($choice) {
            '1' {
                $u = Read-User; $t = Read-Ticket
                $unlockOnly = (Read-Host 'Unlock only, no password reset? (Y/n)') -ne 'n'
                & "$here\Reset-HelpdeskPassword.ps1" -SamAccountName $u -TicketNumber $t -UnlockOnly:$unlockOnly
            }
            '2' { & "$here\Invoke-ClientDiagnostics.ps1" -TicketNumber (Read-Ticket) -Open }
            '3' {
                $csv = Read-Host 'Path to CSV'; $t = Read-Ticket
                Confirm-Run { & "$here\New-UserOnboarding.ps1" -CsvPath $csv -TicketNumber $t -WhatIf } `
                            { & "$here\New-UserOnboarding.ps1" -CsvPath $csv -TicketNumber $t }
            }
            '4' {
                $u = Read-User; $d = Read-Host 'New department (Management/Sales/Accounting/Warehouse/IT)'
                $m = Read-Host 'New manager username (Enter = unchanged)'; $t = Read-Ticket
                $p = @{ SamAccountName = $u; NewDepartment = $d; TicketNumber = $t }
                if ($m) { $p.NewManager = $m }
                Confirm-Run { & "$here\Invoke-UserMover.ps1" @p -WhatIf } { & "$here\Invoke-UserMover.ps1" @p -Confirm:$false }
            }
            '5' {
                $u = Read-User; $t = Read-Ticket
                Confirm-Run { & "$here\Invoke-UserOffboarding.ps1" -SamAccountName $u -TicketNumber $t -WhatIf } `
                            { & "$here\Invoke-UserOffboarding.ps1" -SamAccountName $u -TicketNumber $t -Confirm:$false }
            }
            '6' { & "$here\Get-ADAccountReport.ps1" -Open }
            '7' { & "$here\Get-ComputerInventory.ps1" -Open }
            '8' { & "$here\Invoke-StaleComputerCleanup.ps1" }
            '9' { & "$here\Get-AccessReview.ps1" -Open }
            'Q' { return }
            default { Write-Host 'Unknown choice.' -ForegroundColor Yellow }
        }
    } catch {
        Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    }
    Read-Host "`nPress Enter to return to the menu" | Out-Null
}
