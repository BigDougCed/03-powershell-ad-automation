BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..' 'src' 'NorthwindTools.psm1') -Force
}

Describe 'ConvertTo-NLUsername' {
    It 'builds firstname.lastname in lower case' {
        ConvertTo-NLUsername -FirstName 'Anna' -LastName 'Schmidt' | Should -Be 'anna.schmidt'
    }
    It 'transliterates German umlauts and sharp s' {
        $first = 'J' + [char]0x00FC + 'rgen'                 # Juergen with u-umlaut
        $last  = 'Wei' + [char]0x00DF                         # Weiss with sharp s
        ConvertTo-NLUsername -FirstName $first -LastName $last | Should -Be 'juergen.weiss'
    }
    It 'transliterates upper-case umlauts' {
        $last = [char]0x00D6 + 'zt' + [char]0x00FC + 'rk'     # Oeztuerk
        ConvertTo-NLUsername -FirstName 'Can' -LastName $last | Should -Be 'can.oeztuerk'
    }
    It 'handles the Turkish dotless i' {
        $last = 'Y' + [char]0x0131 + 'lmaz'                   # Yilmaz with dotless i
        ConvertTo-NLUsername -FirstName 'Leyla' -LastName $last | Should -Be 'leyla.yilmaz'
    }
    It 'removes other accents' {
        $first = 'Ren' + [char]0x00E9                         # Rene with e-acute
        $last  = 'Lef' + [char]0x00E8 + 'vre'                 # Lefevre with e-grave
        ConvertTo-NLUsername -FirstName $first -LastName $last | Should -Be 'rene.lefevre'
    }
    It 'keeps hyphens and drops spaces' {
        ConvertTo-NLUsername -FirstName 'Mary Ann' -LastName 'Schmidt-Berg' | Should -Be 'maryann.schmidt-berg'
    }
    It 'never exceeds the maximum length and does not end with a dot or hyphen' {
        $name = ConvertTo-NLUsername -FirstName 'Maximilian' -LastName 'Langenscheidt-Obermeier' -MaxLength 20
        $name.Length | Should -BeLessOrEqual 20
        $name | Should -Not -Match '[.-]$'
    }
    It 'throws when a name part is empty after cleaning' {
        { ConvertTo-NLUsername -FirstName '???' -LastName 'Test' } | Should -Throw
    }
}

Describe 'New-NLRandomPassword' {
    It 'returns the requested length' {
        (New-NLRandomPassword -Length 20).Length | Should -Be 20
    }
    It 'contains upper, lower, digit and symbol every time' {
        1..50 | ForEach-Object {
            $p = New-NLRandomPassword -Length 12
            $p | Should -MatchExactly '[A-Z]'
            $p | Should -MatchExactly '[a-z]'
            $p | Should -Match '[0-9]'
            $p | Should -Match '[^A-Za-z0-9]'
        }
    }
    It 'does not use ambiguous characters' {
        1..50 | ForEach-Object { New-NLRandomPassword -Length 32 | Should -Not -MatchExactly '[0O1lI]' }
    }
    It 'produces different passwords' {
        $set = 1..20 | ForEach-Object { New-NLRandomPassword } | Sort-Object -Unique
        $set.Count | Should -Be 20
    }
    It 'rejects lengths below 12' {
        { New-NLRandomPassword -Length 8 } | Should -Throw
    }
}

Describe 'ConvertTo-NLSecureString' {
    It 'returns a read-only SecureString of the same length' {
        $s = ConvertTo-NLSecureString -Text 'Abc123!xyz'
        $s | Should -BeOfType [securestring]
        $s.Length | Should -Be 10
        $s.IsReadOnly() | Should -BeTrue
    }
}

Describe 'Write-NLLog' {
    It 'writes a timestamped line to a daily log file' {
        Write-NLLog -Message 'unit test entry' -Level OK -LogDirectory $TestDrive 6>$null
        $file = Get-ChildItem $TestDrive -Filter '*.log' | Select-Object -First 1
        $file | Should -Not -BeNullOrEmpty
        Get-Content $file.FullName | Should -Match '\[OK\].*unit test entry'
    }
}

Describe 'Get-NLHealthStatus' {
    Context 'lower value is worse (free disk %)' {
        It 'returns <Expected> for <Value> % free' -TestCases @(
            @{ Value = 40; Expected = 'OK' }
            @{ Value = 15; Expected = 'WARN' }
            @{ Value = 9;  Expected = 'WARN' }
            @{ Value = 5;  Expected = 'CRIT' }
            @{ Value = 0;  Expected = 'CRIT' }
        ) {
            param($Value, $Expected)
            Get-NLHealthStatus -Value $Value -Warning 15 -Critical 5 | Should -Be $Expected
        }
    }
    Context 'higher value is worse (time skew in seconds)' {
        It 'returns <Expected> for <Value> s' -TestCases @(
            @{ Value = 2;   Expected = 'OK' }
            @{ Value = 60;  Expected = 'WARN' }
            @{ Value = 299; Expected = 'WARN' }
            @{ Value = 432; Expected = 'CRIT' }
        ) {
            param($Value, $Expected)
            Get-NLHealthStatus -Value $Value -Warning 60 -Critical 300 -HigherIsWorse | Should -Be $Expected
        }
    }
    It 'rejects thresholds in the wrong order' {
        { Get-NLHealthStatus -Value 1 -Warning 5 -Critical 15 } | Should -Throw
        { Get-NLHealthStatus -Value 1 -Warning 300 -Critical 60 -HigherIsWorse } | Should -Throw
    }
}

Describe 'Test-NLNewHireRow' {
    BeforeAll { $departments = 'Management', 'Sales', 'Accounting', 'Warehouse', 'IT' }

    It 'accepts a valid row' {
        $row = [pscustomobject]@{ FirstName = 'Anna'; LastName = 'Schmidt'; Department = 'Sales'; StartDate = '2026-01-05' }
        Test-NLNewHireRow -Row $row -AllowedDepartments $departments | Should -BeNullOrEmpty
    }
    It 'flags an unknown department (INC-1005)' {
        $row = [pscustomobject]@{ FirstName = 'Leyla'; LastName = 'Yilmaz'; Department = 'Vertrieb'; StartDate = '2026-11-09' }
        $result = @(Test-NLNewHireRow -Row $row -AllowedDepartments $departments)
        $result | Should -HaveCount 1
        $result[0] | Should -Match 'Unknown department'
    }
    It 'flags empty fields and a wrong date format' {
        $row = [pscustomobject]@{ FirstName = ''; LastName = 'Test'; Department = 'IT'; StartDate = '09.11.2026' }
        $result = @(Test-NLNewHireRow -Row $row -AllowedDepartments $departments)
        $result -join ' | ' | Should -Match 'FirstName is empty'
        $result -join ' | ' | Should -Match 'yyyy-MM-dd'
    }
    It 'flags a missing column' {
        $row = [pscustomobject]@{ FirstName = 'Max'; LastName = 'Muster'; Department = 'IT' }
        @(Test-NLNewHireRow -Row $row -AllowedDepartments $departments) | Should -Contain 'StartDate is empty'
    }
}

Describe 'ConvertTo-NLHtmlReport' {
    BeforeAll {
        $rows = @(
            [pscustomobject]@{ Device = 'NW-WS-001'; DiskFree = 'OK' }
            [pscustomobject]@{ Device = '<script>'; DiskFree = 'CRIT' }
        )
        $html = ConvertTo-NLHtmlReport -Title 'Test & Report' -Sections ([ordered]@{ 'Devices' = $rows; 'Empty' = @() })
    }
    It 'produces a complete HTML document with the title encoded' {
        $html | Should -Match '^<!DOCTYPE html>'
        $html | Should -Match '<h1>Test &amp; Report</h1>'
        $html | Should -Match '</html>$'
    }
    It 'colours status cells' {
        $html | Should -Match '<td class="OK">OK</td>'
        $html | Should -Match '<td class="CRIT">CRIT</td>'
    }
    It 'HTML-encodes cell values' {
        $html | Should -Match '&lt;script&gt;'
        $html | Should -Not -Match '<td><script>'
    }
    It 'shows a placeholder for empty sections' {
        $html | Should -Match 'No entries'
    }
}
