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
