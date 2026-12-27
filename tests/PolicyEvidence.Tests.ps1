Describe 'Policy evidence at public boundaries' {
    It 'rejects coerced counts before computing a failure percentage' {
        $policy = @{thresholds=@{maximumFailurePercent=10}}
        $p = @{
            FactorySucceeded=1; FactoryFailures=1; FactoryCancelled=0; FactoryInProgress=0; FactoryRuns=2
            ObservedRuns=@(@{RunId='a';Status='Succeeded'}, @{RunId='b';Status='Failed'})
        }
        $report = @{Pipeline=$p;Assessment=@{Health='Healthy'}}
        (Test-SHIRPolicy $report $policy).Observed | Should -Be 50
        foreach ($invalid in '1', $true, $null, 0.5, -1, [double]::NaN, [double]::PositiveInfinity) {
            $p.FactorySucceeded = $invalid
            $report.PolicyResults = @(Test-SHIRPolicy $report $policy)
            $report.PolicyResults[0].State | Should -Be Unknown
            $report.PolicyResults[0].Observed | Should -BeNullOrEmpty
            Test-SHIRGate $report | Should -BeFalse
        }
        $report.Pipeline = @{FactorySucceeded=1}
        (Test-SHIRPolicy $report $policy).State | Should -Be Unknown
        $report.Pipeline.FactoryFailures = 0
        (Test-SHIRPolicy $report $policy).State | Should -Be Pass
        $report.Pipeline.FactoryRuns = 0
        (Test-SHIRPolicy $report $policy).State | Should -Be Unknown
    }

    It 'keeps an observed queue breach in either order without claiming a pass from missing samples' {
        $policy = @{thresholds=@{maximumQueueSeconds=30}}
        $known = @{QueueSeconds=31}
        $p = @{Copies=@($known, @{})}
        foreach ($missing in $null,'12',[double]::NaN,-1) {
            $p.Copies = @($known, @{QueueSeconds=$missing})
            (Test-SHIRPolicy @{Pipeline=$p} $policy).State | Should -Be Breach
            [array]::Reverse($p.Copies)
            (Test-SHIRPolicy @{Pipeline=$p} $policy).Observed | Should -Be 31
        }
        $known.QueueSeconds = 30
        (Test-SHIRPolicy @{Pipeline=$p} $policy).State | Should -Be Unknown
        $p.Copies = @($known, @{QueueSeconds=0})
        (Test-SHIRPolicy @{Pipeline=$p} $policy).State | Should -Be Pass
    }

    InModuleScope SHIRDoctor {
        BeforeEach {
            $options = @{
                Context=@{Subscription=@{Id='s'}};LookbackHours=1;IncludePipeline=$true
                EndUtc=[datetime]::new(2026,7,1,1,0,0,[DateTimeKind]::Utc)
                Policy=@{thresholds=@{maximumQueueSeconds=30;maximumFailurePercent=0;minimumOnlineNodes=2}}
            }
            $status = 'online'
            $delay = 31
            $otherDelay = 5
            Mock Invoke-SHIRRead {
                switch ($Command) {
                    Get-AzMetric {
                        @{Data=@(foreach ($i in 0..59) {
                            [pscustomobject]@{TimeStamp=$Arguments.StartTime.AddMinutes($i);Average=1+$i%2}
                        })}
                    }
                    Get-AzDataFactoryV2PipelineRun {
                        foreach ($i in 1,2) {
                            [pscustomobject]@{RunId="r$i";Status='Succeeded';PipelineName='p'
                                LastUpdated=$Arguments.LastUpdatedAfter.AddMinutes($i)}
                        }
                    }
                    Get-AzDataFactoryV2ActivityRun {
                        $seconds = if ($Arguments.PipelineRunId -eq 'r2') { $delay } else { $otherDelay }
                        @{ActivityType='Copy';ActivityName='copy';Status='Succeeded'
                            Output=@{effectiveIntegrationRuntime='ir';durationInQueue=@{integrationRuntimeQueue=$seconds}}}
                    }
                    default {
                        @{Nodes=@(foreach ($name in 'a','b') {
                            [pscustomobject]@{NodeName=$name;Status=$(if ($name -eq 'a') {'Online'} else {$status})
                                ConcurrentJobsRunning=0;ConcurrentJobsLimit=3}
                        })}
                    }
                }
            }
        }

        It 'does not allow partial mode to override a proved violation after export and import' {
            foreach ($limit in 1,2) {
                if ($limit -eq 2) { $otherDelay = $null }
                $r = Invoke-SHIRDailyReport rg f ir @options -MaxRuns $limit
                $r.Gaps | Should -Contain 'Policy evidence'
                ($r.PolicyResults | Where-Object Rule -EQ maximumQueueSeconds).State | Should -Be Breach
                Test-SHIRGate $r -AllowPartial -StrictTelemetry | Should -BeFalse
                $copy = $r | ConvertTo-Json -Depth 16 | ConvertFrom-Json
                Test-SHIRGate $copy -AllowPartial -StrictTelemetry | Should -BeFalse
            }
            $delay = 30
            $partial = Invoke-SHIRDailyReport rg f ir @options -MaxRuns 1
            ($partial.PolicyResults | Where-Object Rule -EQ maximumQueueSeconds).State | Should -Be Unknown
            Test-SHIRGate $partial | Should -BeFalse
            Test-SHIRGate $partial -AllowPartial -StrictTelemetry | Should -BeTrue
        }

        It 'rejects a missing breach row even if every remaining rule passes' {
            $r = Invoke-SHIRDailyReport rg f ir @options
            Export-SHIRReport $r "$TestDrive/policy.json" Json
            $copy = Get-Content "$TestDrive/policy.json" -Raw | ConvertFrom-Json
            Test-SHIRGate $copy -StrictTelemetry | Should -BeFalse
            $copy.PolicyResults = @($copy.PolicyResults | Where-Object State -EQ Pass)
            $copy.PolicyResults.Count | Should -Be 2
            Test-SHIRGate $copy -AllowPartial -StrictTelemetry | Should -BeFalse
            $copy.PolicyResults = @()
            Test-SHIRGate $copy -AllowPartial | Should -BeFalse
        }

        It 'keeps an independent policy snapshot and checks the exact rules and limits in either order' {
            $delay = 30
            $r = Invoke-SHIRDailyReport rg f ir @options
            $options.Policy.thresholds.minimumOnlineNodes = 3
            $r.Requested.Policy | Should -BeTrue
            $r.PolicyThresholds.minimumOnlineNodes | Should -Be 2
            [array]::Reverse($r.PolicyResults)
            Test-SHIRGate $r -StrictTelemetry | Should -BeTrue
            $json = $r | ConvertTo-Json -Depth 16
            Test-SHIRGate ($json | ConvertFrom-Json) -StrictTelemetry | Should -BeTrue
            foreach ($change in @(
                { $copy.Remove('PolicyResults') }
                { $copy.Remove('PolicyThresholds') }
                { $copy.Requested.Remove('Policy') }
                { $copy.Requested.Policy = $false }
                { $copy.PolicyThresholds.minimumOnlineNodes = 1 }
                { $copy.PolicyThresholds.minimumOnlineNodes = '2' }
                { $copy.PolicyThresholds.Remove('minimumOnlineNodes') }
                { $copy.PolicyThresholds.cpuWarningPercent = 80 }
                { $copy.PolicyThresholds.Remove('minimumOnlineNodes'); $copy.PolicyThresholds['MinimumOnlineNodes'] = 2 }
                { ($copy.PolicyResults | Where-Object Rule -EQ minimumOnlineNodes).Limit = 1 }
            )) {
                $copy = $json | ConvertFrom-Json -AsHashtable
                Test-SHIRGate $copy -StrictTelemetry | Should -BeTrue
                & $change
                Test-SHIRGate $copy -AllowPartial | Should -BeFalse -Because "$change"
            }
            $legacy = $json | ConvertFrom-Json -AsHashtable
            $legacy.ModuleVersion = '2.35.2'
            $legacy.Requested.Remove('Policy')
            $legacy.Remove('PolicyThresholds')
            Test-SHIRGate $legacy -StrictTelemetry | Should -BeTrue
            $options.Remove('Policy')
            $plain = Invoke-SHIRDailyReport rg f ir @options
            $plain.Requested.ContainsKey('Policy') | Should -BeFalse
            $plain.PSObject.Properties.Name | Should -Not -Contain PolicyThresholds
            Test-SHIRGate $plain -StrictTelemetry | Should -BeTrue
        }

        It 'binds nested UTC intervals to the original report even with a valid policy claim' {
            $delay = 30
            $r = Invoke-SHIRDailyReport rg f ir @options | ConvertTo-Json -Depth 16 | ConvertFrom-Json -AsHashtable
            Test-SHIRGate $r -StrictTelemetry | Should -BeTrue
            $r.Pipeline.WindowEnd = '2026-07-01T03:00:00+02:00'
            Test-SHIRGate $r -StrictTelemetry | Should -BeTrue
            foreach ($wrong in $null,'invalid',$r.StartUtc,'2026-07-01T03:00:00+01:00') {
                $r.Pipeline.WindowEnd = $wrong
                Test-SHIRGate $r -AllowPartial | Should -BeFalse
                (Test-SHIRPolicy $r $options.Policy | Where-Object Rule -EQ maximumFailurePercent).State | Should -Be Unknown
            }
            $r.Pipeline.WindowEnd = $r.EndUtc.AddDays(-1)
            $r.Pipeline.WindowStart = $r.StartUtc.AddDays(-1)
            Test-SHIRGate $r | Should -BeFalse
            $r.Pipeline.Remove('WindowEnd')
            Test-SHIRGate $r | Should -BeFalse
            $r.Pipeline.Remove('WindowStart')
            Test-SHIRGate $r | Should -BeTrue
        }

        It 'uses ordinal online labels for policy, health and aggregate presentation' {
            $delay = 30
            $r = Invoke-SHIRDailyReport rg f ir @options -IncludeCapacityAnalysis
            Test-SHIRGate $r -StrictTelemetry -FailOn Warning | Should -BeTrue
            $r.Capacity.OnlineNodes | Should -Be 2
            foreach ($status in "Onl$([char]0x200b)ine", "Online$([char]0)", 'Unknown') {
                $r = Invoke-SHIRDailyReport rg f ir @options -IncludeCapacityAnalysis
                $r.Assessment.Health | Should -Be Warning
                $r.Capacity.OnlineNodes | Should -Be 1
                $r.Components.Nodes | Should -Be Review
                ($r.PolicyResults | Where-Object Rule -EQ minimumOnlineNodes).State | Should -Be Breach
                (ConvertTo-SHIRRedactedSummary $r Json | ConvertFrom-Json).OnlineNodes | Should -Be 1
                Test-SHIRGate $r | Should -BeFalse
            }
        }
    }
}
