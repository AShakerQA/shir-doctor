Describe 'Private report storage' {
    It 'replaces an existing file without modifying linked content' {
        $path = Join-Path $TestDrive 'report.json'
        Set-Content $path 'old report'
        $prior = if (!$IsWindows) { [IO.File]::OpenRead($path) }
        try {
            Export-SHIRReport @{Runtime = 'new'} $path
            if ($prior) {
                $reader = [IO.StreamReader]::new($prior)
                try { $reader.ReadToEnd().Trim() | Should -Be 'old report' }
                finally { $reader.Dispose() }
            }
        }
        finally { if ($prior) { $prior.Dispose() } }
        (Get-Content $path -Raw | ConvertFrom-Json).Runtime | Should -Be 'new'
        if (!$IsWindows) {
            [IO.File]::GetUnixFileMode($path) | Should -Be ([IO.UnixFileMode]'UserRead,UserWrite')
        }
    }

    InModuleScope SHIRDoctor {
        It 'enforces a cumulative budget on actual bytes and leaves no file on a rejected overwrite' {
            $folder = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'budget')
            $path = Join-Path $folder.FullName 'first'
            Write-SHIRPrivateFile $path 'sample'
            { Write-SHIRPrivateFile $path 'other' -NoClobber } | Should -Throw
            @(Get-ChildItem -LiteralPath $folder.FullName -Force).Count | Should -Be 1
            Push-Location $folder.FullName
            try { (Read-SHIRPrivateFile './first' 1KB).Trim() | Should -Be 'sample' }
            finally { Pop-Location }
            $remaining = (Get-Item $path).Length
            (Read-SHIRPrivateFile $path 1KB ([ref]$remaining)).Trim() | Should -Be 'sample'
            $remaining | Should -Be 0
            { Read-SHIRPrivateFile $path 1KB ([ref]$remaining) } | Should -Throw '*size limit*'
        }
    }

    It 'rejects malformed and oversized snapshots before returning any data' {
        $end = [datetime]::UtcNow.Date
        $stamp = $end.AddDays(-1).ToString('yyyyMMdd-HHmm')
        $path = Join-Path $TestDrive "shir-$stamp.json"
        Set-Content $path '{"secret-canary":bad}'
        { Import-SHIRHistory $TestDrive $end } | Should -Throw 'Unreadable, malformed or oversized history snapshot.'
        $stream = [IO.File]::OpenWrite($path)
        try { $stream.SetLength(16MB + 1) }
        finally { $stream.Dispose() }
        { Import-SHIRHistory $TestDrive $end } | Should -Throw '*oversized*'
    }

    It 'requires exactly one daily window on save and import' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { throw 'offline' }
        $end = [datetime]::UtcNow.Date
        $report = Invoke-SHIRDailyReport rg factory ir -Context @{Subscription = @{Id = 's'}} -EndUtc $end
        $report.StartUtc = $end.AddHours(-23)
        { Save-SHIRHistory $report $TestDrive } | Should -Throw '*window mismatch*'
        $stamp = $end.ToString('yyyyMMdd-HHmm')
        Export-SHIRReport $report "$TestDrive/shir-$stamp.json"
        { Import-SHIRHistory $TestDrive $end.AddDays(1) } | Should -Throw '*window mismatch*'
    }

    It 'keeps malformed and disallowed webhook values out of diagnostics' {
        Mock Invoke-RestMethod -ModuleName SHIRDoctor { throw 'Unexpected request' }
        foreach ($value in 'https://[secret-canary', 'https://example.invalid/path#secret-canary', 'relative') {
            $secret = ConvertTo-SecureString $value -AsPlainText -Force
            { Send-SHIRDigest @{} $secret 'example.invalid' "$TestDrive/state" } | Should -Throw 'Webhook origin rejected.'
        }
        Should -Invoke Invoke-RestMethod -ModuleName SHIRDoctor -Exactly -Times 0
        Test-Path "$TestDrive/state" | Should -BeFalse
    }
}
