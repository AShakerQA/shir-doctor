Describe 'Run timestamps and the exclusive factory cutoff' {
    BeforeEach {
        $day = [datetime]::new(2026,1,15,0,0,0,[DateTimeKind]::Utc)
        $cutoff = $day.AddDays(1)
        $run = [pscustomobject]@{
            RunId='a'; PipelineName='send'; Status='Succeeded'
            RunStart=$day.AddHours(-1); RunEnd=$day; LastUpdated=$day.AddMinutes(1)
        }
        $rule = @{name='send';expectedRuns=1}
        $target = @{ResourceGroupName='rg';DataFactoryName='f';IntegrationRuntimeName='ir';Context=@{Subscription=@{Id='s'}}}
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -like '*PipelineRun') { $run }
            elseif ($Command -notlike '*ActivityRun') { throw 'offline' }
        }
    }

    It 'keeps overnight runs and prior-day completions updated inside the window' {
        foreach ($finish in $day.AddMinutes(-1), $day, $cutoff.AddTicks(-1)) {
            $run.RunEnd=$finish
            $run.LastUpdated=$cutoff.AddTicks(-1)
            $p=Get-SHIRPipelinePerformance @target -End $cutoff
            $p.FactorySucceeded | Should -Be 1
            (Get-SHIRServiceLevel $p $rule).State | Should -Be Met
        }
    }

    It 'rejects an out-of-window completion or start before querying activities' {
        foreach ($finish in '2026-01-16T02:00:00+02:00', $cutoff.AddTicks(1)) {
            $run.RunEnd=$finish
            { Get-SHIRPipelinePerformance @target -End $cutoff } | Should -Throw '*Pipeline aggregation failed*'
        }
        $run.Status='InProgress'
        $run.RunStart=$cutoff
        $run.RunEnd=$null
        { Get-SHIRPipelinePerformance @target -End $cutoff } | Should -Throw '*Pipeline aggregation failed*'
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -ParameterFilter { $Command -like '*ActivityRun' } -Exactly -Times 0
        $report=Invoke-SHIRDailyReport @target -IncludePipeline -EndUtc $cutoff -PipelineSchedule @($rule)
        $report.Gaps | Should -Contain 'Pipeline query failed (ConflictingRun)'
        $report.ServiceLevels[0].State | Should -Be Unknown
    }

    It 'withholds a standalone success outside a completed day even with a legacy start alone' {
        $p=@{WindowStart=$day;ObservedRuns=@(@{RunId='a';Pipeline='send';Status='Succeeded';Start=$day;End=$cutoff})}
        (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
        $p.WindowEnd=$cutoff
        (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
        $p.ObservedRuns[0].End=$cutoff.AddTicks(-1)
        (Get-SHIRServiceLevel $p $rule).State | Should -Be Met
    }

    It 'checks imported runs before accepting cached factory counts or approval' {
        $report=Get-Content "$PSScriptRoot/fixtures/daily-2.32.1.json" -Raw | ConvertFrom-Json -AsHashtable
        $report.Pipeline=Get-SHIRPipelinePerformance @target -End $cutoff | ConvertTo-Json -Depth 10 | ConvertFrom-Json -AsHashtable
        $policy=@{thresholds=@{maximumFailurePercent=0}}
        Test-SHIRGate $report | Should -BeTrue
        (Test-SHIRPolicy $report $policy).State | Should -Be Pass
        $report.Pipeline.ObservedRuns[0].End='2026-01-15T16:00:00-08:00'
        Test-SHIRGate $report -AllowPartial | Should -BeFalse
        (Test-SHIRPolicy $report $policy).State | Should -Be Unknown
    }
}
