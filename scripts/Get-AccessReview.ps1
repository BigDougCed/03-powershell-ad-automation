#Requires -Modules ActiveDirectory
<#
.SYNOPSIS
    Access review: who can open which file share, resolved down to the person (AGDLP).

.DESCRIPTION
    Managers must confirm regularly that only the right people have access (GDPR/DSGVO Art. 32,
    ISO 27001 A.5.18). With AGDLP, access is hidden behind nested groups:
        user -> GG_Sales -> DL_FS_Sales_M -> NTFS Modify
    This script resolves every DL_FS_* group recursively and produces one line per person and share,
    plus a summary per share, as HTML (to send to the managers) and CSV.

.EXAMPLE
    .\Get-AccessReview.ps1 -Open
#>
[CmdletBinding()]
param(
    [string]$GroupFilter = 'DL_FS_*',
    [string]$OutputDirectory = (Join-Path (Split-Path $PSScriptRoot -Parent) 'output'),
    [switch]$Open
)

$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\NordLichtTools.psm1') -Force

$dlGroups = Get-ADGroup -Filter "Name -like '$GroupFilter'" | Sort-Object Name
if (-not $dlGroups) { throw "No groups match '$GroupFilter'. Run project 02 first." }

$rows = foreach ($dl in $dlGroups) {
    # DL_FS_<Share>_<R|M>
    if ($dl.Name -notmatch '^DL_FS_(?<share>.+)_(?<right>[RMF])$') { continue }
    $share = $Matches.share
    $right = @{ R = 'Read'; M = 'Modify'; F = 'Full' }[$Matches.right]

    # Direct members show the path (which global group grants the access)
    foreach ($direct in Get-ADGroupMember -Identity $dl) {
        $via = if ($direct.objectClass -eq 'group') { $direct.Name } else { '(direct - not AGDLP!)' }
        $people = if ($direct.objectClass -eq 'group') {
            Get-ADGroupMember -Identity $direct -Recursive | Where-Object objectClass -eq 'user'
        } elseif ($direct.objectClass -eq 'user') { $direct }

        foreach ($p in $people) {
            $u = Get-ADUser $p -Properties Enabled, Department, Title
            [pscustomobject]@{
                Share      = $share
                Right      = $right
                Person     = $u.Name
                Username   = $u.SamAccountName
                Department = $u.Department
                Via        = $via
                Status     = if (-not $u.Enabled) { 'CRIT' } elseif ($via -like '(direct*') { 'WARN' } else { 'OK' }
            }
        }
    }
}

$rows = @($rows | Sort-Object Share, Right, Person -Unique)
$findings = @($rows | Where-Object Status -ne 'OK' | ForEach-Object {
    $_ | Add-Member -NotePropertyName Finding -NotePropertyValue $(if ($_.Status -eq 'CRIT') { 'Disabled account still in group' } else { 'User directly in DL group (bypasses AGDLP)' }) -PassThru
})
$perShare = $rows | Group-Object Share | ForEach-Object {
    [pscustomobject]@{
        Share  = $_.Name
        Modify = @($_.Group | Where-Object Right -eq 'Modify').Count
        Read   = @($_.Group | Where-Object Right -eq 'Read').Count
        Issues = @($_.Group | Where-Object Status -ne 'OK').Count
    }
}

if (-not (Test-Path $OutputDirectory)) { New-Item $OutputDirectory -ItemType Directory | Out-Null }
$stamp = '{0:yyyyMMdd}' -f (Get-Date)
$csv = Join-Path $OutputDirectory "access-review-$stamp.csv"
$html = Join-Path $OutputDirectory "access-review-$stamp.html"
$rows | Export-Csv $csv -NoTypeInformation -Encoding UTF8 -Delimiter ';'
ConvertTo-NLHtmlReport -Title 'File share access review' `
    -Subtitle ('NordLicht Handel GmbH - generated {0:yyyy-MM-dd} - please confirm or request changes within 14 days' -f (Get-Date)) `
    -Sections ([ordered]@{ 'Per share' = $perShare; 'Findings' = $findings; 'All access' = $rows }) |
    Set-Content $html -Encoding UTF8

$perShare | Format-Table -AutoSize
if ($findings) { Write-Warning "$($findings.Count) finding(s): see the report." }
Write-Host "CSV: $csv`nHTML: $html" -ForegroundColor Green
if ($Open) { Invoke-Item $html }
