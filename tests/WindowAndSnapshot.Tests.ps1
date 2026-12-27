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

    It 'requires the same primary snapshot only where the collector reused it' {
        $r = $json | ConvertFrom-Json
        $r.NodeWorkload[0].VMName = 'HOST1'
        $r.NodeWorkload[1].VM.PeakCPU = 95
        Test-SHIRGate $r -StrictTelemetry | Should -BeTrue
        $r.NodeWorkload[0].VM.PeakCPU = 95
        Test-SHIRGate $r -AllowPartial -StrictTelemetry | Should -BeFalse
        # Prior to 2.35 the two reads of the same VM were independent.
        $r.ModuleVersion = '2.34.0'
        Test-SHIRGate $r -StrictTelemetry | Should -BeTrue
    }

    It 'keeps primary VM and group identities bound to the recorded profile' {
        $r = $json | ConvertFrom-Json -AsHashtable
        $r.VMName = 'HOST1'
        $r.VMResourceGroup = 'RG'
        Test-SHIRGate $r -StrictTelemetry | Should -BeTrue
        $r.VMResourceGroup = 'another-group'
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
        $r.VMResourceGroup = 'rg'
        $r.VMName = 'host3'
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
        $r.VMName = 'host1'
        $r.Remove('ComparisonProfile')
        Test-SHIRGate $r -StrictTelemetry | Should -BeTrue
    }

    It 'rejects CPU statistics above the peak even for an independently mapped VM' {
        $r = $json | ConvertFrom-Json
        $r.NodeWorkload[1].VM.AverageCPU = 2.000000000000001
        Test-SHIRGate $r -StrictTelemetry | Should -BeTrue
        $r.NodeWorkload[1].VM.AverageCPU = 95
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
        $r = $json | ConvertFrom-Json
        $r.VM.P95CPU = 95
        Test-SHIRGate $r -AllowPartial | Should -BeFalse
    }

    It 'uses ordinal VM power labels for health and gate decisions' {
        $r = $json | ConvertFrom-Json
        $r.VM.Power = 'PowerState/Running'
        Test-SHIRGate $r -StrictTelemetry | Should -BeTrue
        (Test-SHIRHealth -VM $r.VM).Critical | Should -BeNullOrEmpty
        foreach ($bad in "PowerState/run$([char]0x200b)ning", "PowerState/running$([char]0)") {
            $r.VM.Power = $bad
            $r.NodeWorkload[0].VM.Power = $bad
            (Test-SHIRHealth -VM $r.VM).Health | Should -Be Critical
            Test-SHIRGate $r -AllowPartial | Should -BeFalse
        }
    }

    It 'rejects impossible mapped VM readings and contradictory availability' {
        foreach ($change in @(
            { $r.NodeWorkload[0].VM.CPUSamples = 61 }
            { $r.NodeWorkload[0].VM.CPUSamples = 57 }
            { $r.NodeWorkload[0].VM.IO.'Disk Read Bytes'.Bytes = 12 }
            { $r.NodeWorkload[0].VM.IO.'Disk Read Bytes'.Samples = 59 }
            { $r.NodeWorkload[0].VM.AverageCPU = 1 }
            { $r.NodeWorkload[0].VM.P95CPU = 1 }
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
