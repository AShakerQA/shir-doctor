Describe 'Private HTML email export' {
    BeforeEach {
        $path = "$TestDrive/$([guid]::NewGuid()).html"
        $report = @{
            Runtime = 'synthetic-worker'
            Target = 'private-scope'
            Hours = 1
            EndUtc = [datetimeoffset]'2026-05-01T01:30:00+02:00'
            Complete = $true
            Assessment = @{Health = 'Healthy'}
            Nodes = @(@{Name = 'private-node'; Status = 'Online'})
        }
    }

    It 'leaves online counts unknown on inventory gaps in aggregate exports' {
        $report.Nodes = @()
        $report.Assessment.Missing = @('Nodes')
        $report.Complete = $false
        Export-SHIRReport $report $path Json -RedactIdentifiers
        $summary = Get-Content $path -Raw | ConvertFrom-Json
        $summary.OnlineNodes | Should -BeNullOrEmpty
        $report.Nodes = @(@{Name='node'; Status='Offline'})
        $report.Assessment.Missing = @()
        Export-SHIRReport $report $path Json -RedactIdentifiers
        (Get-Content $path -Raw | ConvertFrom-Json).OnlineNodes | Should -Be 0
    }
    It 'renders a minimal legacy report without manufacturing evidence' {
        $report.Remove('Complete')
        Export-SHIRReport $report $path Email
        $html = Get-Content $path -Raw
        $html | Should -Match '1 hour ending 30 Apr 2026, 23:30 UTC'
        $html | Should -Match 'Required data: Not assessed'
        $html | Should -Match 'colspan="2" width="100%"'
        $html | Should -Not -Match 'Copy stages|Factory runs|Peak VM CPU|Node availability|Attention required|private-scope'
        if (!$IsWindows) { [int][IO.File]::GetUnixFileMode((Convert-Path $path)) | Should -Be 384 }
    }

    It 'distinguishes incomplete evidence, partial observations and zeroes' {
        $report.Complete = $false
        $report.Gaps = @('Pipeline')
        $report.Requested = @{Pipeline = $true}
        $report.Availability = @{ObservedPercent = 0; UnobservedMinutes = 1}
        $report.VM = @{PeakCPU = 0; CPUSamples = 58; AvailableMemory = @{Samples = 0}}
        $report.Coverage = @(@{Signal = 'VMCPU'; State = 'Partial'}, @{Signal = 'VMMemory'; State = 'Missing'})
        Export-SHIRReport $report $path Email
        $html = Get-Content $path -Raw
        $html | Should -Match 'Required data: Incomplete'
        $html | Should -Match 'Pipeline data unavailable'
        $html | Should -Match 'Partial coverage'
        ([regex]::Matches($html, '>0%</div>')).Count | Should -Be 2
        $html | Should -Match '58 min sampled &middot; Partial'
        $html | Should -Match '0 min sampled &middot; Missing'
        $html | Should -Not -Match '0 GiB|No updates'
    }

    It 'gives a quiet factory a full row and no fabricated writes' {
        $report.Pipeline = @{FactoryRuns = 0; FactorySucceeded = 0; FactoryFailures = 0; Copies = @()}
        Export-SHIRReport $report $path Email
        $html = Get-Content $path -Raw
        ([regex]::Matches($html, 'colspan="2"')).Count | Should -Be 2
        $html | Should -Match 'No updates'
        $html | Should -Match 'No copy stages observed'
        $html | Should -Not -Match 'Observed writes|Delivery writes|Pipeline data unavailable'
    }

    It 'uses escaped text only and omits unselected fields and active content' {
        $report.Runtime = 'west</h1><img src="bad">'
        $report.Assessment.Health = 'Critical'
        $report.Assessment.Critical = @('<script>critical</script>')
        $report.Findings = @(@{Severity = 'Advisory'; Title = '<b>title'; Recommendation = '<a href="bad">next'})
        $report.Pipeline = @{
            Copies = @(@{Activity = "test$([char]0x202e)</td>"; Role = '<svg>'; Status = '<form>'; RunId = 'private-run'})
        }
        Export-SHIRReport $report $path Email
        $html = Get-Content $path -Raw
        $html | Should -Match "default-src 'none'"
        $html | Should -Match 'background-color:#102c49;background-image:linear-gradient'
        $html | Should -Not -Match '<(script|style|link|a |img|svg|form|iframe|details)|url\(|@import|private-|\u202e'
        foreach ($name in 'img', 'script', 'b', 'a', 'svg', 'form', '/td') {
            $html | Should -Match "&lt;$name"
        }
    }

    It 'prioritises critical findings and failed stages while bounding output' {
        $report.Runtime = ('r' * 99) + '🚀tail'
        $report.Assessment.Warnings = @(1..5 | ForEach-Object { "warning-$_" })
        $report.Assessment.Critical = @('Offline node')
        $report.Pipeline = @{
            SuccessfulCopies = 19999
            FailedCopies = 1
            Incomplete = $true
            CopiesWithBytes = 19999
            SuccessfulCopyBytes = 19999
            Copies = @(@{Activity = '<' * 5000; Status = 'Succeeded'; Bytes = 1}) * 19999 + @(
                @{Activity = 'last'; Status = 'Failed'; StartUtc = [datetimeoffset]'2026-05-01T01:01:02+02:00'}
            )
        }
        Export-SHIRReport $report $path Email
        $html = Get-Content $path -Raw
        $html | Should -Match '…'
        $html | Should -Not -Match 'tail</h1>|\uFFFD|warning-3'
        $html | Should -Match '(?s)Offline node.*warning-1.*Showing 3 of 6'
        $html | Should -Match 'Partial activity coverage'
        $html | Should -Match 'Partial &middot; All successful stages'
        $html | Should -Match '19999 succeeded &middot; 1 failed'
        $html | Should -Match '(?s)Showing 5 of 20000.*last<br>.*30 Apr 23:01:02 UTC.*&lt;&lt;'
        ([regex]::Matches($html, '>Succeeded</td>')).Count | Should -Be 4
        (Get-Item $path).Length | Should -BeLessThan 32KB
    }

    It 'handles UTC, local and offset times without leaking or reusing malformed values' {
        $report.EndUtc = 'malformed-private'
        $report.Pipeline = @{Copies = @(
            @{StartUtc = [datetime]::new(2026, 1, 2, 12, 34, 59)}
            @{StartUtc = 'invalid-private'}
            @{StartUtc = '2026-01-02T11:00:00.000+01:00'}
            @{StartUtc = ([datetime]'2026-01-02T09:00:00Z').ToLocalTime()}
            @{StartUtc = '2026-01-02T08:00:00'}
        )}
        Export-SHIRReport $report $path Email
        $html = Get-Content $path -Raw
        $html | Should -Match 'Window end unavailable'
        $html | Should -Not -Match 'private'
        ([regex]::Matches($html, '02 Jan 12:34:59 UTC')).Count | Should -Be 1
        foreach ($hour in '10', '09', '08') {
            $html | Should -Match "02 Jan ${hour}:00:00 UTC"
        }
    }

    It 'limits aggregate exports to validated labels and counts, irrespective of view or style' {
        $report.Pipeline = @{FactoryRuns = 27; FactoryFailures = 2; SuccessfulCopies = 26; Copies = @(@{Activity = 'sensitive'; Status = 'Succeeded'}) * 26}
        $report.Assessment.Cautions = @('sensitive')
        Export-SHIRReport $report $path Email -RedactIdentifiers -View Detailed -PrintStyle Branded
        $html = Get-Content $path -Raw
        $html | Should -Match 'Aggregate summary'
        $html | Should -Match 'Online Nodes</th><td[^>]*>1</td>'
        $html | Should -Match 'Successful Copies</th><td[^>]*>26</td>'
        $html | Should -Not -Match 'synthetic-worker|sensitive|private-|2026|UTC|copy stages|Attention required'
        $report.Pipeline.FactoryRuns = '27'
        { Export-SHIRReport $report $path Email -RedactIdentifiers } | Should -Throw '*Invalid summary count*'
        Get-Content $path -Raw | Should -BeExactly $html
    }

    It 'rejects invisible extra characters in redacted health across all formats' {
        $report.Assessment.Health = "Healthy$([char]0x200b)"
        foreach ($format in 'Email', 'Html', 'Markdown', 'Json') {
            { Export-SHIRReport $report $path $format -RedactIdentifiers } | Should -Throw '*Invalid summary state*'
        }
        $path | Should -Not -Exist
    }
}
