Describe 'Caller-supplied health windows' {
    It 'preserves an early UTC outage and accepts the same day without it' {
        $start = [datetime]::new(2026,7,1,0,0,0,[DateTimeKind]::Utc)
        $metrics = @(foreach ($name in 'CpuPercentage','AvailableMemory','AvailableNodeNumber','QueueLength','AverageTaskPickupDelay') {
            @{Name=$name; Points=@(foreach ($i in 0..1439) {
                @{TimeStamp=$start.AddMinutes($i); Average=1+$i%2}
            })}
        })
        $options = @{
            Nodes=@(@{Name='worker';Status='Online';Jobs=0;Limit=2})
            Metrics=$metrics; ExpectedSamples=1368
            WindowStart='2026-07-01T00:00:00Z'; WindowEnd='2026-07-02T05:45:00+05:45'
        }
        $metrics[2].Points[15].Average = 0
        $assessment = Test-SHIRHealth @options
        $assessment.Summary[2].Samples | Should -Be 1440
        $assessment.Health | Should -Be Critical
        Test-SHIRGate @{Assessment=$assessment} -StrictTelemetry | Should -BeFalse

        $metrics[2].Points[15].Average = 1
        $options.WindowStart = $start.ToLocalTime()
        $options.WindowEnd = [datetimeoffset]$start.AddDays(1)
        $assessment = Test-SHIRHealth @options
        $assessment.Summary[2].Samples | Should -Be 1440
        Test-SHIRGate @{Assessment=$assessment} -StrictTelemetry | Should -BeTrue
    }
}

Describe 'Daily evidence after JSON import' {
    BeforeAll {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            switch ($Command) {
                Get-AzVM { @{Statuses=@(@{Code='PowerState/running'})} }
                Get-AzMetric {
                    foreach ($name in $Arguments.MetricName) {
                        [pscustomobject]@{Name=$name; Data=@(foreach ($i in 0..59) {
                            @{TimeStamp=$Arguments.StartTime.AddMinutes($i); Average=1+$i%2; Total=0}
                        })}
                    }
                }
                default { @{Nodes=@(foreach ($node in 'first','second') {
                    @{NodeName=$node;Status='Online';ConcurrentJobsRunning=1;ConcurrentJobsLimit=2}
                })} }
            }
        }
        $r = Invoke-SHIRDailyReport rg f ir -LookbackHours 1 -Context @{Subscription=@{Id='s'}} -VMName host1 -NodeVMMap @{first='host1';second='host2'}
        Export-SHIRReport $r "$TestDrive/report.json" Json
        $json = Get-Content "$TestDrive/report.json" -Raw
    }

    It 'accepts zero bytes with observations and allows declared sparse evidence only' {
        $r = $json | ConvertFrom-Json
        Test-SHIRGate $r -StrictTelemetry | Should -BeTrue
        $r.NodeWorkload[1].VM.CPUSamples = 56
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
        $r.Complete = $false
        $r.Gaps = @('Mapped node VM')
        Test-SHIRGate $r -AllowPartial | Should -BeTrue
        $r.NodeWorkload[1].VM.CPUSamples = 61
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
    }

    It 'rejects impossible mapped VM readings and contradictory availability' {
        foreach ($change in @(
            { $r.NodeWorkload[0].VM.CPUSamples = 61 }
            { $r.NodeWorkload[0].VM.Power = 'PowerState/deallocated' }
            { $r.NodeWorkload[1].VM.PeakCPU = $null }
            { $r.NodeWorkload[1].VM.PeakCPU = 101 }
            { $r.NodeWorkload[1].VM.IO.'Disk Read Bytes'.Samples = 61 }
            { $r.NodeWorkload[1].VM.IO.'Network In Total'.Bytes = $null }
            { $r.Availability.ZeroMinutes = 1 }
            { $r.Availability.MixedMinutes = 1 }
            { $r.Availability.OnlineMinutes = 59; $r.Availability.UnobservedMinutes = 1 }
            { $r.Availability.ObservedPercent = 97 }
            { $r.Availability.Periods = @(@{Minutes=1}) }
        )) {
            $r = $json | ConvertFrom-Json -AsHashtable
            Test-SHIRGate $r -StrictTelemetry | Should -BeTrue
            & $change
            Test-SHIRGate $r -StrictTelemetry -AllowPartial | Should -BeFalse -Because "$change"
        }
    }
}
