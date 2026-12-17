#Requires -Modules ActiveDirectory
<#
.SYNOPSIS
    Creates new AD users from a CSV file (HR new-hire list).

.DESCRIPTION
    For every row:
      - builds a unique logon name (firstname.lastname, umlauts transliterated)
      - creates the user in OU=<Department>,OU=Users,OU=Northwind with title, department, manager
      - sets a random initial password + "change password at next logon"
      - adds the user to GG_<Department> (AGDLP: all share access follows from that)
    Writes an audit log and a hand-over CSV with the initial passwords.
    The hand-over file contains secrets: give it to the manager securely and delete it.

.PARAMETER CsvPath
    CSV with columns FirstName, LastName, Department, Title, Manager (sAMAccountName), StartDate (yyyy-MM-dd)

.EXAMPLE
    .\New-UserOnboarding.ps1 -CsvPath ..\data\new-hires.csv -WhatIf
    .\New-UserOnboarding.ps1 -CsvPath ..\data\new-hires.csv -TicketNumber REQ-1042
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateScript({ Test-Path $_ -PathType Leaf })][string]$CsvPath,
    [string]$TicketNumber = 'n/a',
    [string]$OutputDirectory = (Join-Path (Split-Path $PSScriptRoot -Parent) 'output'),
    # Create a second account even if a person with the same first and last name already exists
    [switch]$AllowDuplicateName
)

$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\NorthwindTools.psm1') -Force

$domain  = Get-ADDomain
$rootDN  = "OU=Northwind,$($domain.DistinguishedName)"
$upnSuffix = $domain.DNSRoot
$requiredColumns = 'FirstName', 'LastName', 'Department', 'Title', 'Manager', 'StartDate'

$rows = Import-Csv -Path $CsvPath -Encoding UTF8
$missing = $requiredColumns | Where-Object { $_ -notin $rows[0].PSObject.Properties.Name }
if ($missing) { throw "CSV is missing column(s): $($missing -join ', ')" }

# Pre-flight: validate EVERY row before creating anything (lesson from ticket INC-1005)
$departments = Get-ADOrganizationalUnit -SearchBase "OU=Users,$rootDN" -SearchScope OneLevel -Filter * |
               Select-Object -ExpandProperty Name
$invalid = for ($i = 0; $i -lt $rows.Count; $i++) {
    $problems = @(Test-NLNewHireRow -Row $rows[$i] -AllowedDepartments $departments)
    foreach ($p in $problems) { [pscustomobject]@{ Line = $i + 2; Name = "$($rows[$i].FirstName) $($rows[$i].LastName)"; Problem = $p } }
}
if ($invalid) {
    $invalid | Format-Table -AutoSize | Out-String | Write-Host -ForegroundColor Red
    throw "CSV validation failed: $(@($invalid).Count) problem(s). Nothing was created. Fix the file and run again."
}

Write-NLLog "Onboarding started: $($rows.Count) row(s) from $CsvPath, ticket $TicketNumber"
$handover = [System.Collections.Generic.List[object]]::new()

foreach ($row in $rows) {
    try {
        $ouPath = "OU=$($row.Department),OU=Users,$rootDN"
        if (-not (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$ouPath'" -ErrorAction SilentlyContinue)) {
            throw "Department OU not found: $ouPath"
        }

        # Same person already in AD? (HR often sends a row twice, or the account was created by hand)
        $existing = Get-ADUser -Filter "GivenName -eq '$($row.FirstName)' -and Surname -eq '$($row.LastName)'" -Properties Department -ErrorAction SilentlyContinue
        if ($existing -and -not $AllowDuplicateName) {
            Write-NLLog "SKIPPED $($row.FirstName) $($row.LastName): already exists as $(@($existing.SamAccountName) -join ', ') ($(@($existing.Department) -join ', ')). Check with HR; use -AllowDuplicateName for a different person with the same name" -Level WARN
            continue
        }

        # Unique logon name: anna.schmidt, anna.schmidt2, anna.schmidt3 ...
        $base = ConvertTo-NLUsername -FirstName $row.FirstName -LastName $row.LastName -MaxLength 18
        $sam  = $base; $n = 1
        while (Get-ADUser -Filter "SamAccountName -eq '$sam'" -ErrorAction SilentlyContinue) { $n++; $sam = "$base$n" }

        $manager = $null
        if ($row.Manager) {
            $manager = Get-ADUser -Filter "SamAccountName -eq '$($row.Manager)'" -ErrorAction SilentlyContinue
            if (-not $manager) { Write-NLLog "Manager '$($row.Manager)' not found for $sam - field left empty" -Level WARN }
        }

        $password = New-NLRandomPassword -Length 16
        $params = @{
            Name                  = "$($row.FirstName) $($row.LastName)"
            GivenName             = $row.FirstName
            Surname               = $row.LastName
            DisplayName           = "$($row.LastName), $($row.FirstName)"
            SamAccountName        = $sam
            UserPrincipalName     = "$sam@$upnSuffix"
            EmailAddress          = "$sam@$upnSuffix"
            Title                 = $row.Title
            Department            = $row.Department
            Company               = 'Northwind Handel GmbH'
            Description           = "Start $($row.StartDate) - $TicketNumber"
            Path                  = $ouPath
            AccountPassword       = (ConvertTo-NLSecureString $password)
            ChangePasswordAtLogon = $true
            Enabled               = $true
        }
        if ($manager) { $params.Manager = $manager.DistinguishedName }

        if ($PSCmdlet.ShouldProcess("$sam ($($row.Department))", 'Create AD user')) {
            New-ADUser @params
            Add-ADGroupMember -Identity "GG_$($row.Department)" -Members $sam
            Write-NLLog "Created $sam in $ouPath, added to GG_$($row.Department)" -Level OK

            $handover.Add([pscustomobject]@{
                Name            = $params.Name
                Username        = $sam
                Email           = $params.EmailAddress
                InitialPassword = $password
                StartDate       = $row.StartDate
                Manager         = $row.Manager
            })
        }
    } catch {
        Write-NLLog "FAILED for $($row.FirstName) $($row.LastName): $($_.Exception.Message)" -Level ERROR
    }
}

if ($handover.Count -gt 0) {
    if (-not (Test-Path $OutputDirectory)) { New-Item $OutputDirectory -ItemType Directory | Out-Null }
    $file = Join-Path $OutputDirectory ('handover-{0:yyyyMMdd-HHmm}.csv' -f (Get-Date))
    $handover | Export-Csv -Path $file -NoTypeInformation -Encoding UTF8 -Delimiter ';'
    Write-NLLog "Hand-over list written to $file. Contains initial passwords: share securely, then delete." -Level WARN
}

Write-NLLog "Onboarding finished: $($handover.Count) of $($rows.Count) user(s) created"
