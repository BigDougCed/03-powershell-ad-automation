BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..' 'src' 'NordLichtTools.psm1') -Force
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
