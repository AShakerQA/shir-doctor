Describe 'Factory evidence after a JSON round trip' {
    BeforeEach {
        $report = Get-Content "$PSScriptRoot/fixtures/daily-2.32.1.json" -Raw | ConvertFrom-Json -AsHashtable
        $day = [datetime]::new(2026,1,15,0,0,0,[DateTimeKind]::Utc)
        $policy = @{thresholds=@{maximumFailurePercent=0}}
        $schedule = @{name='send'; expectedRuns=1}
        $label = 'IR (UK South)'
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -like '*PipelineRun') {
                [pscustomobject]@{RunId='a'; PipelineName='send'; Status='Succeeded'; RunStart=$day; RunEnd=$day.AddHours(1)}
            }
            elseif ($Command -like '*ActivityRun') {
                [pscustomobject]@{
                    ActivityType='Copy'; ActivityName='write'; Status='Succeeded'
                    ActivityRunStart=$day; ActivityRunEnd=$day.AddHours(1)
                    Output=@{effectiveIntegrationRuntime=$label; dataWritten=100; filesWritten=1}
                }
            }
        }
        $target = @{ResourceGroupName='rg'; DataFactoryName='f'; IntegrationRuntimeName='ir'
            End=$day.AddDays(1); Context=@{}; ActivityRoles=@{write='Delivery'}}
        $p = Get-SHIRPipelinePerformance @target | ConvertTo-Json -Depth 10 | ConvertFrom-Json -AsHashtable
        $report.Pipeline = $p
    }

    It 'uses the enclosing cutoff when the legacy pipeline has no window bounds' {
        $p.Remove('WindowStart')
        $p.Remove('WindowEnd')
        $p.ObservedRuns[0].End = $day.AddDays(1).AddTicks(-1)
        Test-SHIRGate $report | Should -BeFalse
        $p.RunBreakdowns[0].UnobservedSeconds = ($p.ObservedRuns[0].End - $day).TotalSeconds - 3600
        Test-SHIRGate $report | Should -BeTrue
        (Test-SHIRPolicy $report $policy).State | Should -Be Pass
        $p.ObservedRuns[0].End = '2026-01-15T16:00:00-08:00'
        Test-SHIRGate $report -AllowPartial | Should -BeFalse
        (Test-SHIRPolicy $report $policy).State | Should -Be Unknown
    }

    It 'rejects reversed runs but accepts the same instant at a different offset' {
        # A zero-length parent needs its child at the same instant.
        $p.Copies[0].StartUtc = $p.Copies[0].EndUtc
        $p.RunBreakdowns[0].Intervals[0].StartUtc = $p.Copies[0].StartUtc
        $p.RunBreakdowns[0].Intervals[0].Seconds = 0
        $p.ObservedRuns[0].Start = '2026-01-15T02:00:00+01:00'
        Test-SHIRGate $report | Should -BeFalse
        $p.RunBreakdowns[0].CoveredSeconds = 0
        Test-SHIRGate $report | Should -BeTrue
        $p.ObservedRuns[0].Start = '2026-01-15T02:00:00.0000001+01:00'
        Test-SHIRGate $report -AllowPartial | Should -BeFalse
        (Test-SHIRPolicy $report $policy).State | Should -Be Unknown
    }

    It 'rejects reversed copies for delivery requirements while preserving the factory outcome' {
        $schedule.minimumFilesWritten = 1
        (Get-SHIRServiceLevel $p $schedule).State | Should -Be Met
        $p.Copies[0].EndUtc = $day.AddTicks(-1)
        Test-SHIRGate $report -AllowPartial | Should -BeFalse
        (Get-SHIRServiceLevel $p $schedule).State | Should -Be Unknown
        (Test-SHIRPolicy $report $policy).State | Should -Be Pass
    }

    It 'withholds schedule success for inconsistent saved factory counts' {
        (Get-SHIRServiceLevel $p $schedule).State | Should -Be Met
        foreach ($key in 'FactoryRuns','FactorySucceeded','FactoryFailures','FactoryInProgress','FactoryCancelled') {
            $p[$key]++
            (Get-SHIRServiceLevel $p $schedule).State | Should -Be Unknown -Because $key
            $p[$key]--
        }
        $p.ObservedRuns = $p.ObservedRuns[0]
        (Get-SHIRServiceLevel $p $schedule).State | Should -Be Met
        $p.ObservedRuns.Pipeline = @('send')
        (Get-SHIRServiceLevel $p $schedule).State | Should -Be Unknown
    }

    It 'distinguishes ambiguous labels from another runtime and a valid regional label' {
        $label = 'IR ((Europe) UK South)'
        (Get-SHIRPipelinePerformance @target).SuccessfulCopyBytes | Should -Be 100
        $label = 'other (UK South)'
        $other = Get-SHIRPipelinePerformance @target
        $other.Incomplete | Should -BeFalse
        $other.Copies | Should -BeNullOrEmpty
        foreach ($label in 'ir (','ir ()','ir (UK) unrelated',' (UK South)','ir ',"ir (U$([char]0x200b)K)") {
            $result = Get-SHIRPipelinePerformance @target
            $result.Incomplete | Should -BeTrue -Because $label
            $result.Copies | Should -BeNullOrEmpty
            (Get-SHIRServiceLevel $result $schedule).State | Should -Be Unknown
        }
    }
}
