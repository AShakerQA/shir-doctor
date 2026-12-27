Describe 'Send-SHIRDigest' {
    It 'encodes HTML and sends only the summary once' {
        $r = [pscustomobject]@{Runtime='<demo>';EndUtc=[datetime]::UtcNow;Assessment=(Test-SHIRHealth);Private='<secret>'}
        Export-SHIRReport $r "$TestDrive/r.html" Html
        $html = Get-Content "$TestDrive/r.html" -Raw
        $html | Should -Match '&lt;demo&gt;'
        $html | Should -Not -Match 'secret'
        Mock Invoke-RestMethod -ModuleName SHIRDoctor {}
        $url = ConvertTo-SecureString 'https://example.invalid/path' -AsPlainText -Force
        $path = "$TestDrive/state"
        { Send-SHIRDigest $r $url 'wrong.host' $path } | Should -Throw
        Send-SHIRDigest $r $url example.invalid $path | Should -Be Sent
        Send-SHIRDigest $r $url example.invalid $path | Should -Be Duplicate
        Should -Invoke Invoke-RestMethod -ModuleName SHIRDoctor -Times 1 -Exactly -ParameterFilter { $Body -match 'AdaptiveCard' -and $Body -notmatch 'secret' }
    }
}

Describe 'Digest receipts for a single target and channel' {
    BeforeEach {
        $url = ConvertTo-SecureString 'https://example.invalid/private' -AsPlainText -Force
        $path = Join-Path $TestDrive ([IO.Path]::GetRandomFileName())
        $r = @{Target='sub/rg/f';Runtime='ir';EndUtc=[datetime]::new(2026,7,1);Gaps=@();Assessment=@{Health='Healthy'}}
        Mock Invoke-RestMethod -ModuleName SHIRDoctor {}
    }
    It 'suppresses recurring states, allows new gaps and resets on a new UTC day' {
        Send-SHIRDigest $r $url example.invalid $path | Should -Be Sent
        $r.Assessment.Health = 'Warning'
        Send-SHIRDigest $r $url example.invalid $path | Should -Be Sent
        $r.Assessment.Health = 'Healthy'
        Send-SHIRDigest $r $url example.invalid $path | Should -Be Duplicate
        $r.Gaps = @('a','b')
        Send-SHIRDigest $r $url example.invalid $path | Should -Be Sent
        $r.Target = 'sub/RG/f'
        $r.Gaps = @('b','A','a')
        Send-SHIRDigest $r $url example.invalid $path | Should -Be Duplicate
        $r.EndUtc = [datetimeoffset]'2026-07-01T20:00:00-04:00'
        Send-SHIRDigest $r $url example.invalid $path | Should -Be Sent
        Get-Content $path -Raw | Should -Not -Match '2026-07-01|private|example.invalid'
        Should -Invoke Invoke-RestMethod -ModuleName SHIRDoctor -Times 4 -Exactly
    }
    It 'honours an older receipt even after a different state' {
        Set-Content $path '2026-07-01/sub/rg/f/ir/Healthy/'
        Send-SHIRDigest $r $url example.invalid $path | Should -Be Duplicate
        $r.Assessment.Health = 'Critical'
        Send-SHIRDigest $r $url example.invalid $path | Should -Be Sent
        $r.Assessment.Health = 'Healthy'
        Send-SHIRDigest $r $url example.invalid $path | Should -Be Duplicate
        Should -Invoke Invoke-RestMethod -ModuleName SHIRDoctor -Times 1 -Exactly
    }
    It 'does not consume a receipt on cancellation or request failure' {
        Mock Invoke-RestMethod -ModuleName SHIRDoctor { throw 'private' }
        Send-SHIRDigest $r $url example.invalid $path -WhatIf
        { Send-SHIRDigest $r $url example.invalid $path } | Should -Throw 'Webhook delivery failed.'
        $path | Should -Not -Exist
        Should -Invoke Invoke-RestMethod -ModuleName SHIRDoctor -Times 1 -Exactly
    }
}
