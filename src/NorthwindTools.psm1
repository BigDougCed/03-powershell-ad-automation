<#
    NorthwindTools - helper functions shared by the onboarding / offboarding / help desk scripts.
    Pure functions only (no AD calls), so they can be unit-tested with Pester on any OS.
#>

function ConvertTo-NLUsername {
    <#
    .SYNOPSIS
        Builds a "firstname.lastname" logon name that is safe for AD (sAMAccountName max 20 chars).
    .DESCRIPTION
        German umlauts are transliterated (ae, oe, ue, ss), other accents are removed
        (e-acute -> e, c-cedilla -> c), spaces are dropped, and only a-z 0-9 . - remain.
    .EXAMPLE
        ConvertTo-NLUsername -FirstName 'Anna' -LastName 'Schmidt-Berg'   # anna.schmidt-berg
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$FirstName,
        [Parameter(Mandatory)][string]$LastName,
        [ValidateRange(5, 20)][int]$MaxLength = 20
    )

    # German transliteration. Char codes keep the file ASCII-only (safe in Windows PowerShell 5.1)
    $map = [ordered]@{
        ([string][char]0x00E4) = 'ae'   # a-umlaut
        ([string][char]0x00F6) = 'oe'   # o-umlaut
        ([string][char]0x00FC) = 'ue'   # u-umlaut
        ([string][char]0x00DF) = 'ss'   # sharp s
        ([string][char]0x0131) = 'i'    # Turkish dotless i (Yilmaz)
    }

    $clean = foreach ($part in @($FirstName, $LastName)) {
        $text = $part.Trim().ToLowerInvariant()
        foreach ($k in $map.Keys) { $text = $text.Replace($k, $map[$k]) }

        # Remove remaining accents: decompose (accented letter -> letter + mark) and drop the combining marks
        $decomposed = $text.Normalize([Text.NormalizationForm]::FormD)
        $sb = [Text.StringBuilder]::new()
        foreach ($ch in $decomposed.ToCharArray()) {
            if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch) -ne [Globalization.UnicodeCategory]::NonSpacingMark) {
                [void]$sb.Append($ch)
            }
        }
        ($sb.ToString().ToLowerInvariant() -replace '[^a-z0-9-]', '')
    }

    if (-not $clean[0] -or -not $clean[1]) { throw "Cannot build a username from '$FirstName' '$LastName'." }

    $name = "$($clean[0]).$($clean[1])"
    if ($name.Length -gt $MaxLength) { $name = $name.Substring(0, $MaxLength).TrimEnd('.', '-') }
    return $name
}

function New-NLRandomPassword {
    <#
    .SYNOPSIS
        Generates a cryptographically random password with upper, lower, digit and symbol.
        Ambiguous characters (0/O, 1/l/I) are left out so it can be read out on the phone.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([ValidateRange(12, 64)][int]$Length = 16)

    $sets = @('ABCDEFGHJKLMNPQRSTUVWXYZ', 'abcdefghijkmnopqrstuvwxyz', '23456789', '!$%&*+-=?@#')
    $all  = -join $sets
    $rng  = [System.Security.Cryptography.RandomNumberGenerator]::Create()

    # Unbiased random index in [0, max) using rejection sampling on single bytes
    $getIndex = {
        param([int]$max)
        $limit = 256 - (256 % $max)
        $buffer = [byte[]]::new(1)
        do { $rng.GetBytes($buffer) } while ($buffer[0] -ge $limit)
        return [int]($buffer[0] % $max)
    }

    try {
        $chars = [System.Collections.Generic.List[char]]::new()
        foreach ($set in $sets) { $chars.Add($set[(& $getIndex $set.Length)]) }      # one of each class
        while ($chars.Count -lt $Length) { $chars.Add($all[(& $getIndex $all.Length)]) }

        # Fisher-Yates shuffle so the guaranteed characters aren't always at the start
        for ($i = $chars.Count - 1; $i -gt 0; $i--) {
            $j = & $getIndex ($i + 1)
            $tmp = $chars[$i]; $chars[$i] = $chars[$j]; $chars[$j] = $tmp
        }
        return -join $chars
    } finally {
        $rng.Dispose()
    }
}

function ConvertTo-NLSecureString {
    <# Converts a generated password to a SecureString for the AD cmdlets. #>
    [CmdletBinding()]
    [OutputType([securestring])]
    param([Parameter(Mandatory)][string]$Text)
    $secure = [securestring]::new()
    foreach ($c in $Text.ToCharArray()) { $secure.AppendChar($c) }
    $secure.MakeReadOnly()
    return $secure
}

function Write-NLLog {
    <#
    .SYNOPSIS
        Writes a timestamped line to the console and to a daily log file (audit trail).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR', 'OK')][string]$Level = 'INFO',
        [string]$LogDirectory = (Join-Path (Split-Path $PSScriptRoot -Parent) 'logs')
    )
    # -WhatIf:$false: the audit log is written even during a -WhatIf preview
    if (-not (Test-Path $LogDirectory)) { New-Item -Path $LogDirectory -ItemType Directory -Force -WhatIf:$false | Out-Null }
    $line = '{0:yyyy-MM-dd HH:mm:ss} [{1}] [{2}] {3}' -f (Get-Date), $Level, [Environment]::UserName, $Message
    Add-Content -Path (Join-Path $LogDirectory ('{0:yyyy-MM-dd}.log' -f (Get-Date))) -Value $line -Encoding UTF8 -WhatIf:$false

    $color = @{ INFO = 'Gray'; WARN = 'Yellow'; ERROR = 'Red'; OK = 'Green' }[$Level]
    Write-Host $line -ForegroundColor $color
}

function Get-NLHealthStatus {
    <#
    .SYNOPSIS
        Classifies a measured value as OK / WARN / CRIT against two thresholds.
    .DESCRIPTION
        By default a LOWER value is worse (e.g. free disk %). Use -HigherIsWorse for values
        where more is bad (e.g. time skew in seconds, days since last reboot).
    .EXAMPLE
        Get-NLHealthStatus -Value 8 -Warning 15 -Critical 5                     # WARN (8 % free)
        Get-NLHealthStatus -Value 420 -Warning 60 -Critical 300 -HigherIsWorse  # CRIT (7 min skew)
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][double]$Value,
        [Parameter(Mandatory)][double]$Warning,
        [Parameter(Mandatory)][double]$Critical,
        [switch]$HigherIsWorse
    )
    if ($HigherIsWorse) {
        if ($Critical -lt $Warning) { throw 'With -HigherIsWorse, Critical must be >= Warning.' }
        if ($Value -ge $Critical) { return 'CRIT' }
        if ($Value -ge $Warning)  { return 'WARN' }
        return 'OK'
    }
    if ($Critical -gt $Warning) { throw 'Critical must be <= Warning (lower value is worse).' }
    if ($Value -le $Critical) { return 'CRIT' }
    if ($Value -le $Warning)  { return 'WARN' }
    return 'OK'
}

function Test-NLNewHireRow {
    <#
    .SYNOPSIS
        Validates one HR new-hire row BEFORE anything is created. Returns a list of problems (empty = valid).
    .DESCRIPTION
        Lesson from ticket INC-1005: a typo in the department ("Vertrieb" instead of "Sales")
        silently skipped the group membership. All rows are now checked first.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][psobject]$Row,
        [Parameter(Mandatory)][string[]]$AllowedDepartments
    )
    $problems = [System.Collections.Generic.List[string]]::new()
    foreach ($field in 'FirstName', 'LastName', 'Department', 'StartDate') {
        if (-not ($Row.PSObject.Properties.Name -contains $field) -or [string]::IsNullOrWhiteSpace($Row.$field)) {
            $problems.Add("$field is empty")
        }
    }
    if ($Row.Department -and $AllowedDepartments -notcontains $Row.Department) {
        $problems.Add("Unknown department '$($Row.Department)' (allowed: $($AllowedDepartments -join ', '))")
    }
    if ($Row.StartDate) {
        $date = [datetime]::MinValue
        if (-not [datetime]::TryParseExact($Row.StartDate, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::None, [ref]$date)) {
            $problems.Add("StartDate '$($Row.StartDate)' is not in format yyyy-MM-dd")
        }
    }
    # Emits one string per problem (nothing when valid). Callers: $p = @(Test-NLNewHireRow ...)
    return $problems.ToArray()
}

function ConvertTo-NLHtmlReport {
    <#
    .SYNOPSIS
        Builds a self-contained HTML report (company styling) from one or more tables.
    .DESCRIPTION
        -Sections is an ordered dictionary: section title -> objects. Cells containing exactly
        OK / WARN / CRIT are coloured, so every report in this repo looks the same.
    .EXAMPLE
        ConvertTo-NLHtmlReport -Title 'Inventory' -Sections ([ordered]@{ 'Devices' = $rows }) | Set-Content report.html
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Sections,
        [string]$Subtitle = ('Generated {0:yyyy-MM-dd HH:mm} on {1}' -f (Get-Date), [Environment]::MachineName)
    )
    $enc = { param($t) [System.Net.WebUtility]::HtmlEncode([string]$t) }
    $css = @'
<style>
 body { font-family: "Segoe UI", Arial, sans-serif; margin: 0; color: #1f2937; background: #f5f7fa; }
 header { background: linear-gradient(135deg, #0B1F3A, #123B6D); color: #fff; padding: 24px 32px; }
 header h1 { margin: 0 0 4px 0; font-size: 24px; } header p { margin: 0; color: #C9D7EA; font-size: 13px; }
 main { padding: 24px 32px; } h2 { color: #0B1F3A; font-size: 18px; border-left: 4px solid #5FB3FF; padding-left: 8px; }
 table { border-collapse: collapse; width: 100%; background: #fff; margin-bottom: 24px; box-shadow: 0 1px 3px rgba(0,0,0,.08); }
 th, td { padding: 7px 10px; text-align: left; font-size: 13px; border-bottom: 1px solid #e5e7eb; }
 th { background: #123B6D; color: #fff; font-weight: 600; } tr:nth-child(even) td { background: #f8fafc; }
 td.OK { color: #1b5e20; font-weight: 600; } td.WARN { color: #b45309; font-weight: 600; } td.CRIT { color: #b42318; font-weight: 700; }
 .empty { color: #6b7280; font-style: italic; }
</style>
'@
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append("<!DOCTYPE html><html><head><meta charset=`"utf-8`"><title>$(& $enc $Title)</title>$css</head><body>")
    [void]$sb.Append("<header><h1>$(& $enc $Title)</h1><p>$(& $enc $Subtitle)</p></header><main>")
    foreach ($key in $Sections.Keys) {
        $rows = @($Sections[$key])
        [void]$sb.Append("<h2>$(& $enc $key)</h2>")
        if ($rows.Count -eq 0 -or $null -eq $rows[0]) { [void]$sb.Append('<p class="empty">No entries.</p>'); continue }
        $columns = $rows[0].PSObject.Properties.Name
        [void]$sb.Append('<table><tr>')
        foreach ($c in $columns) { [void]$sb.Append("<th>$(& $enc $c)</th>") }
        [void]$sb.Append('</tr>')
        foreach ($r in $rows) {
            [void]$sb.Append('<tr>')
            foreach ($c in $columns) {
                $v = [string]$r.$c
                $cls = if ($v -in 'OK', 'WARN', 'CRIT') { " class=`"$v`"" } else { '' }
                [void]$sb.Append("<td$cls>$(& $enc $v)</td>")
            }
            [void]$sb.Append('</tr>')
        }
        [void]$sb.Append('</table>')
    }
    [void]$sb.Append('</main></body></html>')
    return $sb.ToString()
}

Export-ModuleMember -Function ConvertTo-NLUsername, New-NLRandomPassword, ConvertTo-NLSecureString, Write-NLLog,
                              Get-NLHealthStatus, Test-NLNewHireRow, ConvertTo-NLHtmlReport
