Describe 'Daily report views' {
    BeforeEach {
        $report = @{
            Runtime = 'demo'
            Hours = 24
            EndUtc = [datetimeoffset]'2026-05-01T01:30:00+02:00'
            Complete = $true
            Assessment = @{Health = 'Healthy'}
        }
    }

    It 'omits empty sections, unused links and empty diagnostic controls' {
        $report.Dependencies = @{Edges = @(); Errors = @()}
        $report.Recovery = @{Groups = @(); RetryObservations = @()}
        $report.Contention = @{Peak = 0}
        Export-SHIRReport $report "$TestDrive/min.html" Html
        $html = Get-Content "$TestDrive/min.html" -Raw
        $html | Should -Match 'Compact view'
        $html | Should -Match '30 Apr 2026, 23:30 UTC'
        $html | Should -Not -Match '<section|<nav|<details|<table|<article|Peak VM CPU|Guest counters'
    }

    It 'routes only to sections present and keeps untrusted names inert in both views' {
        $report.Runtime = "</title><img src='bad' onerror='unexpected'>"
        $report.Nodes = @(@{Name = '</summary><script>bad</script>'; Status = 'Online'})
        $report.Requested = @{Pipeline = $true}
        $report.Complete = $false
        foreach ($view in 'Compact', 'Detailed') {
            $path = "$TestDrive/$view.html"
            Export-SHIRReport $report $path Html -View $view
            $html = Get-Content $path -Raw
            $html | Should -Match "default-src 'none'"
            $html | Should -Match '&lt;/title&gt;'
            $html | Should -Match '&lt;script&gt;'
            $html | Should -Not -Match '<script|<img|<iframe|<link|<form|https?://'
            $html | Should -Match 'Incomplete evidence'
            ([regex]::Matches($html, 'Pipeline data unavailable')).Count | Should -Be 1
            $links = [regex]::Matches($html, "<a href='#([^']+)'")
            $links.Count | Should -Be 3
            foreach ($link in $links) {
                ([regex]::Matches($html, "<section id='$($link.Groups[1].Value)'")).Count | Should -Be 1
            }
        }
    }

    It 'shows a zero-activity inspection and accounts for all elapsed time' {
        $run = @{PipelineName='demo';RunId='ref';RunStart=$report.EndUtc.AddSeconds(-12);RunEnd=$report.EndUtc}
        $breakdown = Get-SHIRPipelineBreakdown $run @()
        $report.Pipeline = @{RunBreakdowns=@($breakdown)}
        Export-SHIRReport $report "$TestDrive/timing.html" Html
        $html = Get-Content "$TestDrive/timing.html" -Raw
        $html | Should -Match 'Activities 0.*0 s covered.*12 s unobserved'
        $html | Should -Match 'P95 is the maximum for fewer than 20 samples'
    }

    It 'preserves sub-percent differences when showing policy and reliability decisions' {
        $report.Reliability = @(@{Signal='NodeAvailability'; Percent=100.0*1439/1440; Target=99.931; State='Missed'})
        $report.PolicyResults = @(@{Rule='cpuWarningPercent'; Limit=80; Observed=80.0001; State='Breach'})
        Export-SHIRReport $report "$TestDrive/targets.html" Html
        $html = Get-Content "$TestDrive/targets.html" -Raw
        $html | Should -Match '99\.93055'
        $html | Should -Match '<td>99\.931</td>'
        $html | Should -Match '<td>80\.0001</td>'
        $html | Should -Match 'Reliability target missed'
        $html | Should -Match 'Monitoring policy breached'
    }

    It 'labels untrustworthy and optional signals beside their numbers before any drilldown' {
        $report.VM = @{Power='PowerState/running';PeakCPU=0;CPUSamples=1;AvailableMemory=@{MinBytes=8GB;Samples=1}}
        $report.Coverage = @(
            @{Signal='VMCPU';State='Unreliable'}
            @{Signal='VMMemory';State='Partial'}
            @{Signal='QueueLength';State='Partial'}
            @{Signal='AvailableMemory';State='Unreliable'}
        )
        $report.Hourly = @(
            @{Name='QueueLength';Mean=0.0000234;Samples=1;StartUtc=$report.EndUtc.AddHours(-1)}
            @{Name='AvailableMemory';Mean=$null;Samples=0;StartUtc=$report.EndUtc.AddHours(-1)}
        )
        Export-SHIRReport $report "$TestDrive/partial.html" Html
        $visible = (Get-Content "$TestDrive/partial.html" -Raw -Encoding utf8) -split '<details>' | Select-Object -First 1
        $visible | Should -Match 'Runtime and VM'
        $visible | Should -Match 'VM now</dt><dd>running</dd>'
        $visible | Should -Match 'Required data: Complete'
        $visible | Should -Match '0%.*1 min sampled.*Unreliable'
        $visible | Should -Match '(?s)8.00 GiB.*1 min sampled.*Partial'
        $visible | Should -Match '(?s)Queue \(tasks\).*Partial.*Peak hourly mean 2.34E-05'
        $visible | Should -Match '(?s)Runtime memory.*Unreliable.*No valid observations'
    }

    It 'keeps rendering preferences out of JSON, Markdown and aggregate-only exports' {
        $report.Runtime = 'forbidden-demo'
        foreach ($format in 'Json', 'Markdown', 'Html') {
            $safe = $format -eq 'Html'
            foreach ($view in 'Compact','Detailed') {
                Export-SHIRReport $report "$TestDrive/$view.$format" $format -View $view -RedactIdentifiers:$safe
            }
            $body = Get-Content "$TestDrive/Compact.$format" -Raw
            $body | Should -BeExactly (Get-Content "$TestDrive/Detailed.$format" -Raw)
            if ($format -eq 'Markdown') { $body | Should -Match '2026-04-30T23:30:00.0000000Z' }
            if ($safe) { $body | Should -Not -Match 'forbidden-demo|<details' }
        }
        { Export-SHIRReport $report "$TestDrive/invalid" Html -View 'Other' } | Should -Throw
        "$TestDrive/invalid" | Should -Not -Exist
    }

    It 'keeps a quiet window distinct from failed collection and unmapped transfers' {
        $report.Pipeline = @{FactoryRuns=0;FactorySucceeded=0;FactoryFailures=0}
        $report.Components = @{VM='Unknown'}
        $report.Availability = @{ObservedPercent=100;OnlineMinutes=1440}
        $report.Hourly = @(@{Name='QueueLength';Mean=0;Samples=60;StartUtc=$report.EndUtc.AddHours(-1)})
        Export-SHIRReport $report "$TestDrive/quiet.html" Html
        $html = Get-Content "$TestDrive/quiet.html" -Raw
        $html | Should -Match 'No updates'
        $html | Should -Match '1440 min online'
        $html | Should -Match 'VM now</dt><dd>Unknown'
        $html | Should -Match 'Peak hourly mean 0'
        $html | Should -Not -Match 'Pipeline data unavailable|Delivery writes|Observed writes|Inspected runs'
    }

    It 'retains fleet scope, escapes diagnostic errors and preserves gaps in a quiet heatmap' {
        $report.Fleet = @(@{Target='rg/factory/<secondary>';Bytes=2000;Failed=1})
        $report.Timeline = @{Errors=@('failed <log>')}
        $report.Dependencies = @{Errors=@('missing <dependencies>')}
        $report.Dashboard = @{Rows=@(@{StartUtc=$report.EndUtc.AddDays(-1);Queue=@(0,0.5,1)})}
        $report.TransferAnomalies = @(@{Pipeline='<export>';Activity='send';Metric='KBps';Direction='Lower'})
        Export-SHIRReport $report "$TestDrive/optional.html" Html -View Detailed
        $html = Get-Content "$TestDrive/optional.html" -Raw
        $html | Should -Match 'rg/factory/&lt;secondary&gt;'
        $html | Should -Match '2\.00 KB'
        $html | Should -Match 'Factory totals repeat'
        $html | Should -Match 'failed &lt;log&gt;'
        $html | Should -Match 'missing &lt;dependencies&gt;'
        $html | Should -Match '&lt;export&gt;'
        $html | Should -Match '(?s)Mean queue by hour.*>0</td>.*>0\.5</td>.*>1</td>.*>&mdash;</td>'
        $html | Should -Not -Match '<details>|<log>|<dependencies>|<secondary>|<export>'
    }

    InModuleScope SHIRDoctor {
        It 'keeps both stage totals and measured delivery separate even with missing bytes' {
            $p = @{SuccessfulCopies=2;CopiesWithBytes=2;SuccessfulCopyBytes=2000000}
            Format-SHIRWriteCard $p | Should -Match 'Observed writes.*2.00 MB.*All successful stages'
            $p.RoleTotals = @([pscustomobject]@{Role='Delivery';Bytes=1000000;Copies=2;WithBytes=1})
            Format-SHIRWriteCard $p | Should -Match 'Delivery writes.*1.00 MB.*Partial.*Mapped stages only'
            $p.RoleTotals[0].Bytes = $null
            Format-SHIRWriteCard $p | Should -Match 'Delivery writes.*&mdash;.*Partial'
        }

        It 'never counts a successful archive as a delivery after a delivery failure' {
            $pipeline = @{
                FactoryRuns=1; FactoryFailures=1; FactorySucceeded=0
                SuccessfulCopies=1; CopiesWithBytes=1; SuccessfulCopyBytes=8000000; FailedCopies=1
                RoleTotals=@([pscustomobject]@{Role='Archive';Copies=1;WithBytes=1;Bytes=8000000})
                Copies=@(@{Role='Delivery';Status='Failed'},@{Role='Archive';Status='Succeeded';Bytes=8000000})
            }
            $html = Format-SHIRWriteCard $pipeline
            $html | Should -Match 'Observed writes.*8.00 MB.*All successful stages'
            $html | Should -Not -Match 'Delivery writes'
        }

        It 'preserves distinct byte counts, real zeros and unavailable values across cultures' {
            $saved = [cultureinfo]::CurrentCulture
            try {
                [cultureinfo]::CurrentCulture = [cultureinfo]'de-DE'
                foreach ($n in 1000001,1000002) {
                    $html = (Format-SHIRCopyDetail @{Bytes=$n}) -join ''
                    $html | Should -Match '1\.00 MB'
                    $html | Should -Match ($n.ToString('N0', [cultureinfo]::InvariantCulture) + ' bytes')
                }
                Format-SHIRCell 0.00034 | Should -Be '0.00034'
                Format-SHIRCell ([double]::NaN) | Should -Be '&mdash;'
                Format-SHIRSize 0 | Should -Be '0 B'
                Format-SHIRSize -1 | Should -Be '&mdash;'
                Format-SHIRSize 2500000000 | Should -Be '2.50 GB'
                Format-SHIRMemory 1 | Should -Not -Be '0.00 GiB'
            }
            finally { [cultureinfo]::CurrentCulture = $saved }
        }
    }
}
