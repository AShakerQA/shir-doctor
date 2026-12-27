Describe 'Integrity of pipeline observations' {
    BeforeEach {
        $start = [datetime]::new(2026, 1, 15, 0, 0, 0, [DateTimeKind]::Utc)
        $one = [pscustomobject]@{
            PipelineName='send'; RunId='a'; Status='Succeeded'; LastUpdated=$start.AddMinutes(31)
            RunStart=$start; RunEnd=$start.AddMinutes(30)
        }
        $second = $one.PSObject.Copy()
        $copy = [pscustomobject]@{
            ActivityType='Copy'; ActivityName='write'; Status='Succeeded'
            ActivityRunStart=$start; ActivityRunEnd=$start.AddMinutes(30)
            Output=@{effectiveIntegrationRuntime='ir';dataWritten=100}
        }
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            switch ($Command) {
                Get-AzDataFactoryV2PipelineRun { $one; $second }
                Get-AzDataFactoryV2ActivityRun { $copy }
                default { throw 'offline' }
            }
        }
        $argsForRun = @{
            ResourceGroupName='rg'; DataFactoryName='f'; IntegrationRuntimeName='ir'
            Context=@{Subscription=@{Id='s'}}; ActivityRoles=@{write='Delivery'}
        }
        $max = @{thresholds=@{maximumFailurePercent=0}}
    }

    It 'counts the same run once before selecting, inspecting or calculating service levels' {
        $p = Get-SHIRPipelinePerformance @argsForRun -End $start.AddDays(1) -MaxRuns 1
        $p.FactoryRuns | Should -Be 1
        $p.Incomplete | Should -BeFalse
        $p.SuccessfulCopyBytes | Should -Be 100
        (Get-SHIRServiceLevel $p @{name='send';expectedRuns=2}).State | Should -Be Missing
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -ParameterFilter { $Command -like '*ActivityRun' } -Times 1 -Exactly
        $p.ObservedRuns += $p.ObservedRuns[0]
        (Get-SHIRServiceLevel $p @{name='send';expectedRuns=2}).State | Should -Be Unknown
    }

    It 'rejects conflicts regardless of selection and keeps genuinely distinct retries' {
        $second.Status = 'Failed'
        { Get-SHIRPipelinePerformance @argsForRun -End $start.AddDays(1) -MaxRuns 1 } | Should -Throw '*Pipeline aggregation failed*'
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -ParameterFilter { $Command -like '*ActivityRun' } -Times 0 -Exactly
        $second.RunId = 'b'
        $p = Get-SHIRPipelinePerformance @argsForRun -End $start.AddDays(1) -MaxRuns 1
        $p.FactoryRuns | Should -Be 2
        $p.Incomplete | Should -BeTrue
        $p.SuccessPercent | Should -Be 50
        (Test-SHIRPolicy @{Pipeline=$p} $max).State | Should -Be Breach
    }

    It 'blocks conflicting identities even when the gate allows partial collection' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            @{Nodes=@(@{NodeName='node';Status='Online';ConcurrentJobsRunning=0;ConcurrentJobsLimit=2})}
        } -ParameterFilter { $Command -like '*IntegrationRuntime*' }
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            @{Data=@(foreach ($i in 1..60) {
                [pscustomobject]@{TimeStamp=$Arguments.EndTime.AddMinutes(-$i);Average=1}
            })}
        } -ParameterFilter { $Command -eq 'Get-AzMetric' }
        $r=Invoke-SHIRDailyReport @argsForRun -EndUtc $start.AddHours(1) -IncludePipeline -LookbackHours 1
        Test-SHIRGate $r -AllowPartial | Should -BeTrue
        $second.Status='Failed'
        $r=Invoke-SHIRDailyReport @argsForRun -EndUtc $start.AddHours(1) -IncludePipeline -LookbackHours 1
        $r.Gaps | Should -Be @('Pipeline query failed (ConflictingRun)')
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
    }

    It 'selects the latest UTC instant across explicit offsets and unspecified UTC values' {
        $second.RunId='b'
        $one.LastUpdated='2026-01-15T07:30:00+02:00'
        $second.LastUpdated=[datetime]::SpecifyKind($start.AddHours(6),'Unspecified')
        $p=Get-SHIRPipelinePerformance @argsForRun -End $start.AddDays(1) -MaxRuns 1
        $p.Copies[0].RunId | Should -Be b
    }

    It 'withholds objectives and factory policy on a missing or malformed status after JSON roundtrip' {
        $second.RunId = 'b'
        foreach ($bad in $null, 'Unexpected', @('Succeeded')) {
            $second.Status = $bad
            $r = Invoke-SHIRDailyReport @argsForRun -EndUtc $start.AddDays(1) -IncludePipeline -Policy $max -Objectives @{FactorySuccess=100;DeliverySuccess=100}
            $r.Pipeline.Incomplete | Should -BeTrue
            $r.Pipeline.SuccessPercent | Should -BeNullOrEmpty
            $r.Components.Factory | Should -Be Unknown
            $r.PolicyResults.State | Should -Be Unknown
            ($r.Reliability | Where-Object Signal -In 'FactorySuccess','DeliverySuccess').State | Should -Be @('Unknown','Unknown')
            $restored = $r | ConvertTo-Json -Depth 20 | ConvertFrom-Json
            (Test-SHIRPolicy $restored $max).State | Should -Be Unknown
        }
    }

    It 'reconciles observed rows with totals, unique identities and copy outcomes after JSON import' {
        $second.RunId='b'
        $p=Get-SHIRPipelinePerformance @argsForRun -End $start.AddDays(1)
        $r=Get-Content "$PSScriptRoot/fixtures/daily-2.32.1.json" -Raw | ConvertFrom-Json -AsHashtable
        $r.Pipeline=$p | ConvertTo-Json -Depth 14 | ConvertFrom-Json -AsHashtable
        Test-SHIRGate $r | Should -BeTrue
        foreach ($field in 'RunStatus','Status','Pipeline') {
            $original = $r.Pipeline.Copies[0].$field
            $r.Pipeline.Copies[0].$field = 'Failed'
            Test-SHIRGate $r | Should -BeFalse -Because $field
            $r.Pipeline.Copies[0].$field = $original
        }
        $r.Pipeline.ObservedRuns[1].RunId='A'
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
        $r.Pipeline.ObservedRuns[1].RunId='b'
        $r.Pipeline.ObservedRuns[1].Status='Failed'
        Test-SHIRGate $r | Should -BeFalse
        $r.Pipeline.ObservedRuns[1].Status='Succeeded'
        $r.Pipeline.Copies[0].Status=$null
        Test-SHIRGate $r | Should -BeFalse
        $r.Pipeline.Copies[0].Status='Succeeded'
        $r.Pipeline.Copies[0].RunId='unobserved'
        Test-SHIRGate $r | Should -BeFalse
    }

    It 'checks copy evidence even when a historical report omitted the run list' {
        $r = Get-Content "$PSScriptRoot/fixtures/daily-2.32.1.json" -Raw | ConvertFrom-Json -AsHashtable
        Test-SHIRGate $r | Should -BeTrue
        $r.Pipeline.Copies[0].Status='UnknownStatus'
        Test-SHIRGate $r | Should -BeFalse
        $r.Pipeline.Copies[0].Status='Failed'
        Test-SHIRGate $r | Should -BeFalse
    }

    It 'keeps legitimate nonterminal and cancelled runs separate from failed and successful runs' {
        $second.RunId = 'b'
        foreach ($status in 'Queued','InProgress','Canceling','Cancelled') {
            $second.Status = $status
            $p = Get-SHIRPipelinePerformance @argsForRun -End $start.AddDays(1)
            $p.Incomplete | Should -BeFalse
            $p.SuccessPercent | Should -Be 100
            (Test-SHIRPolicy @{Pipeline=$p} $max).State | Should -Be Pass
        }
    }

    It 'marks an unknown delivery outcome partial without invalidating unrelated factory counts' {
        $copy.Status = $null
        $r = Invoke-SHIRDailyReport @argsForRun -EndUtc $start.AddDays(1) -IncludePipeline -Policy $max -Objectives @{FactorySuccess=100;DeliverySuccess=100}
        $r.Pipeline.Incomplete | Should -BeTrue
        $r.PolicyResults.State | Should -Be Pass
        ($r.Reliability | Where-Object Signal -EQ DeliverySuccess).State | Should -Be Unknown
    }

    It 'keeps a partial report and sanitises malformed times on failed copies or runs' {
        $copy.Status='Failed'
        $copy.ActivityRunEnd='private-time-marker'
        $r=Invoke-SHIRDailyReport @argsForRun -EndUtc $start.AddDays(1) -IncludePipeline
        $r.Pipeline.Incomplete | Should -BeTrue
        $r.Gaps | Should -Contain 'Pipeline detail incomplete'
        $r.Pipeline.FailedCopies | Should -Be 1
        $r | ConvertTo-Json -Depth 20 | Should -Not -Match 'private-time-marker'
        $one.Status=$second.Status='Failed'
        $one.RunEnd=$second.RunEnd='private-run-marker'
        $p=Get-SHIRPipelinePerformance @argsForRun -End $start.AddDays(1)
        $p.FactoryFailures | Should -Be 1
        $p | ConvertTo-Json -Depth 20 | Should -Not -Match 'private-run-marker'
    }

    It 'uses UTC for mixed representations in durations, last successful completion and event times' {
        $second.RunId='b'
        $second.Status='Failed'
        $one.RunEnd=[datetime]::SpecifyKind($start.AddMinutes(30), 'Unspecified')
        $second.RunStart='2026-01-15T19:30:00Z'
        $second.RunEnd=[datetime]::SpecifyKind($start.AddHours(20), 'Unspecified')
        $copy.Status='Failed'
        $r=Invoke-SHIRDailyReport @argsForRun -EndUtc $start.AddDays(1) -IncludePipeline
        $r.Pipeline.MeanRunSeconds | Should -Be 1800
        $r.Pipeline.FailureDiagnostics[0].LastPipelineSuccessUtc | Should -Be $start.AddMinutes(30)
        ($r.Timeline.Events | Where-Object Source -EQ Factory).Utc | Should -Be $start.AddHours(20)
    }
}

Describe 'Schedules and recovery require comparable intervals' {
    It 'uses an explicit UTC day and withholds rolling, short, future or invalid windows' {
        $start = [datetime]::new(2026,1,15,0,0,0,[DateTimeKind]::Utc)
        $run = @{Pipeline='p';RunId='abc';Status='Succeeded';Start=$start.AddHours(12);End=$start.AddHours(13)}
        $rule = @{name='p';expectedRuns=1;deadlineUtc='07:00'}
        $p = @{WindowStart=$start;WindowEnd=$start.AddDays(1);ObservedRuns=@($run)}
        (Get-SHIRServiceLevel $p $rule).State | Should -Be Late
        $run.Start=[datetime]::SpecifyKind($start.AddHours(6), 'Unspecified')
        $run.End=[datetime]::SpecifyKind($start.AddMinutes(390), 'Unspecified')
        (Get-SHIRServiceLevel $p $rule).State | Should -Be Met
        $run.Status='Succeeded'+[char]0x200b
        (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
        $run.Status='Succeeded'
        $run.RunId=@('abc')
        (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
        $run.RunId='abc'
        $run.End='invalid'
        (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
        $run.End=$start.AddMinutes(390)
        $p.WindowEnd=$start.AddHours(1)
        (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
        foreach ($window in $start.AddHours(12), [datetime]::UtcNow.Date.AddDays(2)) {
            $p.WindowStart=$window
            $p.WindowEnd=$window.AddDays(1)
            (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
        }
    }
    InModuleScope SHIRDoctor {
        It 'drops an invalid log event with a sanitised gap and preserves later observations' {
            $start = [datetime]::new(2026,1,15,0,0,0,[DateTimeKind]::Utc)
            $report = @{Target='s/rg/f';StartUtc=$start;EndUtc=$start.AddDays(1)}
            Mock Invoke-SHIRRead {
                @{EventTimestamp='invalid-private-marker';OperationName='action'}
                @{EventTimestamp='2026-01-15T22:00:00';OperationName='action'}
            }
            $timeline=Get-SHIRTimeline $report @{} 85 @{} $true
            $timeline.Errors | Should -Contain 'ActivityLog/InvalidTime'
            $timeline.Events.Utc | Should -Be $start.AddHours(22)
            $timeline | ConvertTo-Json -Depth 8 | Should -Not -Match 'invalid-private-marker'
        }
        It 'requires consistent latest markers, valid times and a coherent rerun sequence' {
            $a = @{Pipeline='p';RunId='a';GroupId='g';Status='Failed';Start='2026-01-15T07:00:00';End='2026-01-15T07:05:00Z';IsLatest=$false}
            $b = @{Pipeline='p';RunId='b';GroupId='g';Status='Succeeded';Start='2026-01-15T07:06:00Z';End='2026-01-15T07:10:00Z';IsLatest=$true}
            $p = @{ObservedRuns=@($b,$a);FactoryRuns=2}
            (Get-SHIRRecovery $p).Groups[0].SpanSeconds | Should -Be 600
            $a.IsLatest=$true
            (Get-SHIRRecovery $p).Groups[0].State | Should -Be Unknown
            $a.IsLatest=$false
            foreach ($time in '2026-01-15T07:05:00Z','bad-time') {
                $b.End=$time
                (Get-SHIRRecovery $p).Groups[0].State | Should -Be Unknown
            }
        }
    }
}
