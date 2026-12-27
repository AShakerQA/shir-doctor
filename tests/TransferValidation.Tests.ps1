Describe 'Shared transfer decisions from collection through export' {
    BeforeEach {
        $day = [datetime]::new(2026,1,15,0,0,0,[DateTimeKind]::Utc)
        $options = @{
            ResourceGroupName='rg'; DataFactoryName='f'; IntegrationRuntimeName='ir'
            End=$day.AddDays(1); Context=@{Subscription=@{Id='s'}}
        }
        $run = [pscustomobject]@{
            PipelineName='send'; RunId='a'; Status='Succeeded'; RunStart=$day
            RunEnd=$day.AddMinutes(30); LastUpdated=$day.AddMinutes(31)
        }
        $copy = [pscustomobject]@{
            ActivityName='write'; ActivityType='Copy'; Status='Succeeded'
            ActivityRunStart=$day; ActivityRunEnd=$day.AddMinutes(30)
            Output=@{effectiveIntegrationRuntime='ir'; dataWritten=10; filesWritten=1; durationInQueue=@{integrationRuntimeQueue=30}}
        }
        $runs = @($run)
        $activities = @{a=@($copy)}
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            switch ($Command) {
                Get-AzDataFactoryV2PipelineRun { $runs }
                Get-AzDataFactoryV2ActivityRun { $activities[$Arguments.PipelineRunId] }
                default { throw 'Unexpected read' }
            }
        }
        $rule = @{name='send';expectedRuns=1;minimumFilesWritten=1}
        $roles = @{write='Delivery';save='Archive'}
        $report = Get-Content "$PSScriptRoot/fixtures/daily-2.32.1.json" -Raw | ConvertFrom-Json -AsHashtable
        $factory = @{thresholds=@{maximumFailurePercent=0}}
        $queue = @{thresholds=@{maximumQueueSeconds=30}}
    }

    It 'resolves both levels of the map by exact ordinal name in plain and JSON dictionaries' {
        foreach ($case in @(
            @{Map=@{WRITE='Delivery'};Role='Unclassified';State='Unknown'}
            @{Map=@{write='Delivery';'SEND/write'='Archive'};Role='Delivery';State='Met'}
            @{Map=@{write='Delivery';'send/write'='Archive'};Role='Archive';State='Unknown'}
        )) {
            foreach ($map in $case.Map,($case.Map | ConvertTo-Json | ConvertFrom-Json -AsHashtable)) {
                $p = Get-SHIRPipelinePerformance @options -ActivityRoles $map
                $p.Copies[0].Role | Should -BeExactly $case.Role
                (Get-SHIRServiceLevel $p $rule).State | Should -Be $case.State
            }
        }
    }

    It 'rejects invisible option names, invalid roles, and colliding keys before collection' {
        foreach ($field in 'deadlineUtc','maximumDurationMinutes','minimumFilesWritten') {
            $entry = @{name='send';expectedRuns=1}
            $entry[$field.Insert(3,[char]0x200b)] = if ($field -eq 'deadlineUtc') { '00:05' } else { 2 }
            $item = $entry | ConvertTo-Json | ConvertFrom-Json -AsHashtable
            { Get-SHIRServiceLevel $null $item } | Should -Throw '*schedule option*'
            { Invoke-SHIRDailyReport rg f ir -EndUtc $options.End -Context $options.Context -IncludePipeline -PipelineSchedule $entry } | Should -Throw '*schedule option*'
        }
        $collision = '{"write":"Delivery","WRITE":"Archive"}' | ConvertFrom-Json -AsHashtable
        foreach ($map in $collision, @{"wr$([char]0x200b)ite"='Delivery'}, @{write="Del$([char]0x200b)ivery"}) {
            { Get-SHIRPipelinePerformance @options -ActivityRoles $map } | Should -Throw '*activity role*'
        }
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -Times 0 -Exactly
    }

    It 'applies scalar Unicode checks to regions, and exact comparisons to saved journey labels' {
        $copy.Output.effectiveIntegrationRuntime = "ir (UK$([char]::ConvertFromUtf32(0xe0001)) South)"
        $p = Get-SHIRPipelinePerformance @options -ActivityRoles $roles
        $p.Incomplete | Should -BeTrue
        $p.Copies | Should -BeNullOrEmpty
        (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
        $copy.Output.effectiveIntegrationRuntime = 'ir (UK South)'
        $p = Get-SHIRPipelinePerformance @options -ActivityRoles $roles
        (Get-SHIRServiceLevel $p $rule).State | Should -Be Met
        $p.Copies[0].Role = "Del$([char]0x200b)ivery"
        Get-SHIRJourney $p | Should -BeNullOrEmpty
        (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
    }

    It 'requires compatible Copy slots and conserves their multiplicity when runs include other activities' {
        $second = $run.PSObject.Copy()
        $second.RunId = 'b'
        $runs = @($run,$second)
        $lookup = $copy.PSObject.Copy()
        $lookup.ActivityType = 'Lookup'
        $activities.a = @($copy,$copy)
        $activities.b = @($lookup)
        $rule.expectedRuns = 2
        $p = Get-SHIRPipelinePerformance @options -ActivityRoles $roles
        (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
        foreach ($asTable in $false,$true) {
            $report.Pipeline = $p | ConvertTo-Json -Depth 14 | ConvertFrom-Json -AsHashtable:$asTable
            $saved = $report.Pipeline
            Test-SHIRGate $report -StrictTelemetry | Should -BeTrue
            $saved.Copies[1].RunId = 'b'
            $detail = $saved.RunBreakdowns | Where-Object RunId -EQ b
            foreach ($type in 'Lookup','Copy') {
                $detail.Intervals[0].Type = $type
                $detail.Intervals[0].Name = if ($type -eq 'Lookup') { 'write' } else { 'other' }
                (Get-SHIRServiceLevel $saved $rule).State | Should -Be Unknown
                Test-SHIRGate $report -AllowPartial | Should -BeFalse
                (Test-SHIRPolicy $report $factory).State | Should -Be Pass
            }
            $detail.Intervals[0].Name = 'write'
            $detail.Intervals[0].Status = 'Failed'
            (Get-SHIRServiceLevel $saved $rule).State | Should -Be Unknown
            $detail.Intervals[0].Status = 'Succeeded'
            (Get-SHIRServiceLevel $saved $rule).State | Should -Be Met
            $detail.Untimed = 1
            (Get-SHIRServiceLevel $saved $rule).State | Should -Be Unknown
        }
    }

    It 'matches repeated names by UTC interval without crediting a different time or reusing a slot' {
        $other = $copy.PSObject.Copy()
        $other.ActivityRunStart = $day.AddMinutes(1)
        $activities.a = @($copy,$other)
        $json = Get-SHIRPipelinePerformance @options -ActivityRoles $roles | ConvertTo-Json -Depth 14
        foreach ($asTable in $false,$true) {
            $report.Pipeline = $json | ConvertFrom-Json -AsHashtable:$asTable
            $p = $report.Pipeline
            $p.Copies[0].StartUtc = '2026-01-15T01:00:00+01:00'
            $p.RunBreakdowns[0].Intervals[1].EndUtc = '2026-01-14T19:30:00-05:00'
            (Get-SHIRServiceLevel $p $rule).State | Should -Be Met
            Test-SHIRGate $report -StrictTelemetry | Should -BeTrue
            foreach ($start in $day.AddTicks(1), $day.AddMinutes(1)) {
                $p.Copies[0].StartUtc = $start
                (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
                Test-SHIRGate $report -AllowPartial | Should -BeFalse
                (Test-SHIRPolicy $report $factory).State | Should -Be Pass
            }
        }
    }

    It 'rejects a lone endpoint contradicting a detailed breakdown while preserving count-only evidence' {
        $json = Get-SHIRPipelinePerformance @options -ActivityRoles $roles | ConvertTo-Json -Depth 14
        foreach ($asTable in $true,$false) {
            foreach ($missing in 'StartUtc','EndUtc') {
                $report.Pipeline = $json | ConvertFrom-Json -AsHashtable:$asTable
                $p = $report.Pipeline
                $p.Copies[0].StartUtc = $day.AddMinutes(1)
                $p.Copies[0].EndUtc = $day.AddMinutes(29)
                $p.Copies[0].$missing = $null
                (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
                Test-SHIRGate $report -AllowPartial | Should -BeFalse
                (Test-SHIRPolicy $report $factory).State | Should -Be Pass
                $p.RunBreakdowns = @(@{RunId='a';Activities=1})
                (Get-SHIRServiceLevel $p $rule).State | Should -Be Met
                Test-SHIRGate $report -StrictTelemetry | Should -BeTrue
            }
        }
    }

    It 'matches competing legacy endpoints without depending on the order of copies or interval times' {
        $short = $copy.PSObject.Copy()
        $short.ActivityRunEnd = $day.AddMinutes(10)
        $activities.a = @($short,$copy)
        $p = Get-SHIRPipelinePerformance @options -ActivityRoles $roles
        $report.Pipeline = $p
        ($p.Copies | Where-Object EndUtc -EQ $short.ActivityRunEnd).StartUtc = $null
        ($p.Copies | Where-Object EndUtc -EQ $run.RunEnd).EndUtc = $null
        foreach ($order in 1..2) {
            (Get-SHIRServiceLevel $p $rule).State | Should -Be Met
            Test-SHIRGate $report -StrictTelemetry | Should -BeTrue
            [array]::Reverse($p.Copies)
            [array]::Reverse($p.RunBreakdowns[0].Intervals)
        }
        # A second claim on the single short interval cannot be satisfied.
        ($p.Copies | Where-Object StartUtc -EQ $day).EndUtc = $short.ActivityRunEnd
        (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
        Test-SHIRGate $report -AllowPartial | Should -BeFalse
    }

    It 'fits both supplied durations inside a compatible interval when timestamps are missing' {
        $copy.Output.copyDuration = 30
        foreach ($field in 'Seconds','QueueSeconds') {
            $p = Get-SHIRPipelinePerformance @options -ActivityRoles $roles
            $report.Pipeline = $p
            $p.Copies[0].EndUtc = $null
            $span = $p.RunBreakdowns[0].Intervals[0]
            $span.EndUtc = $day.AddSeconds(29.5)
            $span.Seconds = 29.5
            (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
            $p.RunBreakdowns[0].CoveredSeconds = 29.5
            $p.RunBreakdowns[0].UnobservedSeconds = 1800 - 29.5
            (Get-SHIRServiceLevel $p $rule).State | Should -Be Met
            Test-SHIRGate $report -StrictTelemetry | Should -BeTrue
            $p.Copies[0].$field = 31
            if ($field -eq 'Seconds') {
                $p.P95CopySeconds = 31
                $p.WeightedBytesPerSecond = $p.Copies[0].Bytes / 31
            }
            else { $p.P95QueueSeconds = 31 }
            (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
            Test-SHIRGate $report -AllowPartial | Should -BeFalse
        }
    }

    It 'accepts untimed activity evidence in either order without reusing a timed slot' {
        $untimed = $copy.PSObject.Copy()
        $untimed.ActivityRunEnd = $null
        foreach ($pair in @(@($untimed,$copy),@($copy,$untimed))) {
            $activities.a = $pair
            $p = Get-SHIRPipelinePerformance @options -ActivityRoles $roles
            (Get-SHIRServiceLevel $p $rule).State | Should -Be Met
            ($p.Copies | Where-Object { !$_.EndUtc }).EndUtc = $run.RunEnd
            (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
        }
    }

    It 'reconciles supplied role counts and bytes before crediting an archive as a delivery' {
        $archive = $copy.PSObject.Copy()
        $archive.ActivityName = 'save'
        $archive.Output = @{effectiveIntegrationRuntime='ir';dataWritten=30;filesWritten=9}
        $activities.a = @($copy,$archive)
        $rule.minimumFilesWritten = 2
        $p = Get-SHIRPipelinePerformance @options -ActivityRoles $roles
        (Get-SHIRServiceLevel $p $rule).State | Should -Be TooFewFiles
        $json = $p | ConvertTo-Json -Depth 14
        foreach ($asTable in $true,$false) {
            foreach ($change in @(
                { $saved.Copies[1].Role = 'Delivery' }
                { $saved.RoleTotals[0].Copies = 2 }
                { $saved.RoleTotals[0].WithBytes = 0 }
                { $saved.RoleTotals[0].Bytes = 99 }
                { $saved.RoleTotals[1].Role = $saved.RoleTotals[0].Role }
                { $saved.RoleTotals = @() }
            )) {
                $report.Pipeline = $json | ConvertFrom-Json -AsHashtable:$asTable
                $saved = $report.Pipeline
                & $change
                (Get-SHIRServiceLevel $saved $rule).State | Should -Be Unknown -Because $change
                Test-SHIRGate $report -AllowPartial | Should -BeFalse -Because $change
                (Test-SHIRPolicy $report $factory).State | Should -Be Pass
            }
        }
    }

    It 'withholds inconsistent write sizes from HTML and email without losing the individual copy' {
        $json = Get-SHIRPipelinePerformance @options -ActivityRoles $roles | ConvertTo-Json -Depth 14
        foreach ($asTable in $true,$false) {
            $report.Pipeline = $json | ConvertFrom-Json -AsHashtable:$asTable
            Export-SHIRReport $report "$TestDrive/email.html" Email
            Get-Content "$TestDrive/email.html" -Raw | Should -Match '(?s)Delivery writes.*10 B'
            $report.Pipeline.RoleTotals[0].Bytes = 20000
            Export-SHIRReport $report "$TestDrive/writes.html" Html -View Detailed
            $html = Get-Content "$TestDrive/writes.html" -Raw
            $html | Should -Match '10 B'
            Export-SHIRReport $report "$TestDrive/email.html" Email
            foreach ($view in $html, (Get-Content "$TestDrive/email.html" -Raw)) {
                $view | Should -Match 'Inconsistent stage totals'
                $view | Should -Not -Match 'Delivery writes|20\.00 KB|Successful transfers on this runtime'
            }
        }
    }

    It 'withholds stale queue percentiles and policy passes but preserves an observed breach' {
        $p = Get-SHIRPipelinePerformance @options -ActivityRoles $roles
        foreach ($asTable in $false,$true) {
            $report.Pipeline = $p | ConvertTo-Json -Depth 14 | ConvertFrom-Json -AsHashtable:$asTable
            $saved = $report.Pipeline
            (Test-SHIRPolicy $report $queue).State | Should -Be Pass
            $saved.P95QueueSeconds = 31
            (Test-SHIRPolicy $report $queue).State | Should -Be Unknown
            Test-SHIRGate $report -AllowPartial | Should -BeFalse
            Export-SHIRReport $report "$TestDrive/queue.html" Html -View Detailed
            Get-Content "$TestDrive/queue.html" -Raw | Should -Not -Match 'P95 queue 31 s'
            (Get-SHIRServiceLevel $saved $rule).State | Should -Be Met
            $saved.Copies[0].QueueSeconds = 32
            (Test-SHIRPolicy $report $queue).State | Should -Be Breach
        }
    }

    It 'ignores only the preflight selection cap and preserves errors on the inspected run' {
        Mock Get-Module -ModuleName SHIRDoctor { @{Version='1.0'} } -ParameterFilter { $ListAvailable -and $Name -like 'Az.*' }
        Mock Invoke-SHIRDailyReport -ModuleName SHIRDoctor { @{Pipeline=$result} }
        $second = $run.PSObject.Copy()
        $second.RunId = 'b'
        foreach ($runs in @(@($run),@($run,$second))) {
            $copy.ActivityRunEnd = $run.RunEnd
            $result = Get-SHIRPipelinePerformance @options -MaxRuns 1
            (Test-SHIRPrerequisite rg f ir -Context $options.Context -IncludePipeline).Readiness | Should -Be Ready
            $copy.ActivityRunEnd = $run.RunEnd.AddMinutes(1)
            $result = Get-SHIRPipelinePerformance @options -MaxRuns 1
            $preflight = Test-SHIRPrerequisite rg f ir -Context $options.Context -IncludePipeline
            $preflight.ActivityErrors.InvalidCopyTime | Should -Be 1
            $preflight.Readiness | Should -Be Partial
        }
    }
}
