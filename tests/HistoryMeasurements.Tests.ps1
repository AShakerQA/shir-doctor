Describe 'Daily history measurement integrity' {
    InModuleScope SHIRDoctor {
        BeforeEach {
            $end = [datetime]::new(2026,7,2,0,0,0,[DateTimeKind]::Utc)
            $days = foreach ($age in 0..7) {
                $rows = foreach ($name in 'CpuPercentage','AvailableMemory','AvailableNodeNumber','QueueLength','AverageTaskPickupDelay') {
                    $reading = if ($name -eq 'AvailableMemory') { 2GB } else { 2 }
                    [pscustomobject]@{Name=$name; Definition='minute-v1'; Verified=$true; Invalid=0
                        Samples=1440; Min=$reading; Mean=$reading; Max=$reading}
                }
                $rows[0].Min = 1
                $rows[0].Max = 3
                [pscustomobject]@{
                    Schema=2; ModuleVersion='2.35.2'; Hours=24; StartUtc=$end.AddDays(-$age-1); EndUtc=$end.AddDays(-$age)
                    Target='s/rg/f'; Runtime='ir'; Complete=$true; Gaps=@()
                    Requested=@{Capacity=$true; Pipeline=$false; VM=$false; Guest=$false; History=$false}
                    Nodes=@(@{Name='a'; Status='Online'; Limit=2; Jobs=0}); Pipeline=$null; Guest=$null; VM=$null
                    ComparisonProfile='[85,85,10,0,0,"rg","","",["a:2"]]'
                    Availability=@{ObservedPercent=100; OnlineMinutes=1440; MixedMinutes=0; ZeroMinutes=0; UnobservedMinutes=0; Periods=@()}
                    Assessment=@{Health='Healthy'; Missing=@(); Cautions=@(); Critical=@(); Warnings=@(); Summary=$rows}
                    Capacity=@{State='NoSustainedPressure'; OnlineNodes=1; AvailableSlots=2; SustainedMinutes=5
                        Recommendations=@(); Pressure=@(
                            @{Metric='CpuPercentage'; MatchedMinutes=1440; LongestQueuedPressureMinutes=0}
                            @{Metric='AvailableMemory'; MatchedMinutes=1440; LongestQueuedPressureMinutes=0}
                        )}
                }
            }
            $today = $days[0]
            $prior = $days[1..7]
        }

        It 'rejects ambiguous optional evidence in both JSON representations' {
            $today.Assessment.VMConflict=$true
            $today | Add-Member -NotePropertyName CollectionErrors -NotePropertyValue @(@{Code='InvalidMetricIdentity';Metric='QueueLength'})
            $today.Assessment.Summary[3] | Add-Member -NotePropertyName Conflicts -NotePropertyValue 1
            $today.Availability.ObservedPercent=0
            foreach ($field in 'VMConflict','CollectionErrors','Conflicts','ObservedPercent') {
                $copy=$today | ConvertTo-Json -Depth 16 | ConvertFrom-Json
                if ($field -ne 'VMConflict') { $copy.Assessment.VMConflict=$false }
                if ($field -ne 'CollectionErrors') { $copy.CollectionErrors=@() }
                if ($field -ne 'Conflicts') { $copy.Assessment.Summary[3].Conflicts=0 }
                if ($field -ne 'ObservedPercent') { $copy.Availability.ObservedPercent=100 }
                $text=($copy | ConvertTo-Json -Depth 16).Replace('"'+$field+'":','"'+$field.ToLowerInvariant()+'":')
                foreach ($table in $true,$false) {
                    $saved=$text | ConvertFrom-Json -AsHashtable:$table
                    Test-SHIRGate $saved -StrictTelemetry | Should -BeFalse -Because $field
                    Test-SHIRGate $saved -AllowPartial | Should -BeFalse -Because $field
                }
            }
        }

        It 'withholds contradictory availability in the gate, summary, fleet, dashboard and objective' {
            $today | Add-Member -NotePropertyName Reliability -NotePropertyValue @(Get-SHIRScorecard $today @{NodeAvailability=99})
            Test-SHIRGate $today -StrictTelemetry | Should -BeTrue
            $today.Reliability[0].Percent=1
            Test-SHIRGate $today -StrictTelemetry | Should -BeFalse
            $today.Reliability[0].Percent=100
            $today.Reliability[0].Total=1441
            Test-SHIRGate $today -StrictTelemetry | Should -BeFalse
            $today.Reliability[0].Total=1440
            $today.Reliability[0].Good=0
            Test-SHIRGate $today -StrictTelemetry | Should -BeFalse
            Get-SHIRDailyAvailability $today | Should -BeNullOrEmpty
            (Get-SHIRHeaderData $today).Percent | Should -Be '&mdash;'
            (Get-SHIRFleetRow $today 'primary').Availability | Should -BeNullOrEmpty
            (Get-SHIRScorecard $today @{NodeAvailability=99})[0].State | Should -Be Unknown
        }

        It 'applies uniqueness and collection errors to current and prior trends independently per signal' {
            $today | Add-Member -NotePropertyName CollectionErrors -NotePropertyValue @(@{Metric='QueueLength';Code='InvalidMetricIdentity'})
            $text=($today | ConvertTo-Json -Depth 16).Replace('"CollectionErrors":','"collectionerrors":')
            $ambiguous=$text | ConvertFrom-Json -AsHashtable
            (Get-SHIRTrend $ambiguous $prior | Where-Object Name -EQ QueueLength).State | Should -Be Unknown
            (Compare-SHIRBaseline $ambiguous $prior | Where-Object Name -EQ QueueLength).State | Should -Be Unknown
            $today.PSObject.Properties.Remove('CollectionErrors')
            foreach ($day in $today,$prior[0]) {
                $other=$day.Assessment.Summary[4].PSObject.Copy()
                $other.Min=$other.Max=$other.Mean=100
                $day.Assessment.Summary += @($other)
                foreach ($case in 'duplicate','identity') {
                    if ($case -eq 'identity') {
                        $day.Assessment.Summary=$day.Assessment.Summary[0..4]
                        $day | Add-Member -NotePropertyName CollectionErrors -NotePropertyValue @(@{Metric=$other.Name;Code='InvalidMetricIdentity'})
                    }
                    foreach ($command in 'Compare-SHIRBaseline','Get-SHIRTrend') {
                        $rows = & $command $today $prior
                        @($rows | Where-Object Name -EQ $other.Name).Count | Should -Be 1
                        ($rows | Where-Object Name -EQ $other.Name).State | Should -Be Unknown
                        ($rows | Where-Object Name -EQ QueueLength).State | Should -Be Stable
                    }
                }
                $day.CollectionErrors=@()
            }
        }

        It 'keeps the report and other signals when one saved queue peak is malformed' {
            $path = Save-SHIRHistory $prior[0] $TestDrive
            $day = Get-Content $path -Raw | ConvertFrom-Json
            $day.Assessment.Summary[3].Max = 'missing'
            Export-SHIRReport $day $path
            $prior[0] = Import-SHIRHistory $TestDrive $end
            $kept = @(Add-SHIRHistoryEvidence $today $prior 7 85 10)
            $kept.Count | Should -Be 7
            $today.Outlook[1].State | Should -Be InsufficientEvidence
            $today.Outlook[1].Days | Should -Be 7
            ($today.Trends | Where-Object Name -EQ QueueLength).State | Should -Be Unknown
            ($today.Trends | Where-Object Name -EQ CpuPercentage).State | Should -Be Stable
        }

        It 'excludes a contradictory <field> without coercing a cached verification flag' -ForEach @(
            @{field='Max'; value=-100}
            @{field='Mean'; value='2'}
            @{field='Samples'; value=1441}
            @{field='Samples'; value=1439.5}
            @{field='Invalid'; value=1}
            @{field='Verified'; value='true'}
        ) {
            $prior[0].Assessment.Summary[3].$field = $value
            $queue = (Get-SHIROutlook $today $prior 85 10)[1]
            $queue.State | Should -Be InsufficientEvidence
            $queue.Next | Should -BeNullOrEmpty
            (Get-SHIRTrend $today $prior | Where-Object Name -EQ QueueLength).Days | Should -Be 6
            (Get-SHIRPlan $today $prior).VerifiedWindows | Should -Be 7
        }

        It 'accepts measured outages in history but excludes a node mean outside its range' {
            $nodes = $prior[0].Assessment.Summary[2]
            $nodes.Mean = 100
            $trend = Get-SHIRTrend $today $prior | Where-Object Name -EQ AvailableNodeNumber
            $trend.Days | Should -Be 6
            $trend.State | Should -Be Unknown
            $nodes.Min = 0
            $nodes.Mean = 1
            $trend = Get-SHIRTrend $today $prior | Where-Object Name -EQ AvailableNodeNumber
            $trend.Days | Should -Be 7
            $trend.State | Should -Be Stable
        }

        It 'does not let two queue peaks in one day replace a missing day' {
            $prior[0].Assessment.Summary += $prior[0].Assessment.Summary[3]
            $prior[1].Assessment.Summary = @($prior[1].Assessment.Summary | Where-Object Name -NE QueueLength)
            $queue = (Get-SHIROutlook $today $prior 85 10)[1]
            $queue.State | Should -Be InsufficientEvidence
            $queue.Days | Should -Be 6
        }

        It 'requires the observed low and high to fit in the sample count' {
            $row = @{Name='QueueLength'; Samples=1; Min=1; Mean=1; Max=1}
            Test-SHIRMetricRange $row 60 | Should -BeTrue
            $row.Max = 2
            Test-SHIRMetricRange $row 60 | Should -BeFalse
            $row.Samples = 2
            $row.Mean = 1.5
            Test-SHIRMetricRange $row 60 | Should -BeTrue
            $row.Mean = 1.49
            Test-SHIRMetricRange $row 60 | Should -BeFalse
            $row.Samples = 1440
            $row.Min = $row.Max = 0.1
            $row.Mean = (1..1440 | ForEach-Object { 0.1 } | Measure-Object -Average).Average
            Test-SHIRMetricRange $row 1440 | Should -BeTrue
            $vm = @{PeakCPU=2; P95CPU=2; AverageCPU=2; CPUSamples=1}
            Test-SHIRVMCPUProfile $vm | Should -BeTrue
            $vm.AverageCPU = 1.99
            Test-SHIRVMCPUProfile $vm | Should -BeFalse
            $vm.AverageCPU = $null
            $vm.P95CPU = 1.99
            Test-SHIRVMCPUProfile $vm | Should -BeFalse
        }

        It 'omits impossible queue means from comparisons and forecasting without affecting CPU' {
            $q = $prior[0].Assessment.Summary[3]
            $q.Min = 1
            $q.Max = 100
            foreach ($mean in (1539/1440), (143901/1440)) {
                $q.Mean = $mean
                (Get-SHIROutlook $today $prior 85 10)[1].Days | Should -Be 8
            }
            foreach ($mean in 1, 100) {
                $q.Mean = $mean
                $forecast = (Get-SHIROutlook $today $prior 85 10)[1]
                $forecast.Days | Should -Be 7
                $forecast.Next | Should -BeNullOrEmpty
                $trend = Get-SHIRTrend $today $prior
                ($trend | Where-Object Name -EQ QueueLength).Days | Should -Be 6
                ($trend | Where-Object Name -EQ CpuPercentage).State | Should -Be Stable
                $prior[0].Schema = 1
                (Compare-SHIRBaseline $today $prior | Where-Object Name -EQ QueueLength).Days | Should -Be 6
                $prior[0].Schema = 2
            }
        }

        It 'reconciles observed availability with sparse, mixed and zero-node minutes' {
            $row = $prior[0].Assessment.Summary[2]
            $row.Min = 0
            $row.Max = 1
            $row.Mean = 1439/1440
            $board = Get-SHIRDashboard $today $prior 7
            $board.Rows[-2].Availability | Should -BeNullOrEmpty
            $board.Changes[1].Day | Should -BeNullOrEmpty
            $board.Changes[1].Week | Should -Be 0
            $a = $prior[0].Availability
            $a.ZeroMinutes = 1
            $a.Periods = @(@{Minutes=1})
            $a.OnlineMinutes = 1439
            $a.ObservedPercent = 99.9306
            (Get-SHIRDashboard $today $prior 7).Rows[-2].Availability | Should -Be 99.9306
            $row.Mean = 1438/1440
            Get-SHIRDailyAvailability $prior[0] | Should -BeNullOrEmpty
            $a.MixedMinutes = $a.UnobservedMinutes = 1
            $a.OnlineMinutes = 1437
            $a.ObservedPercent = [math]::Round(100.0*1437/1438, 4)
            Get-SHIRDailyAvailability $prior[0] | Should -BeNullOrEmpty
            $row.Samples = 1439
            $row.Mean = 1437.5/1439
            Get-SHIRDailyAvailability $prior[0] | Should -Be $a.ObservedPercent
        }

        It 'checks zero periods and scorecard counts when a mixed day could have the same rounded mean' {
            $day = $prior[0]
            $row = $day.Assessment.Summary[2]
            $row.Min = 0
            $row.Max = 1
            $row.Mean = 0.5
            $day.Availability = @{
                OnlineMinutes=720; ZeroMinutes=720; MixedMinutes=0; UnobservedMinutes=0; ObservedPercent=50
                LongestZeroMinutes=720; Interruptions=1; Periods=@(@{Minutes=720})
            }
            $day | Add-Member -NotePropertyName Reliability -NotePropertyValue @(Get-SHIRScorecard $day)
            foreach ($hash in $false, $true) {
                $saved = $day | ConvertTo-Json -Depth 12 | ConvertFrom-Json -AsHashtable:$hash
                Get-SHIRDailyAvailability $saved | Should -Be 50
                $a = $saved.Availability
                $a.ZeroMinutes = 1
                $a.MixedMinutes = 719
                $a.ObservedPercent = 99.8613
                Get-SHIRDailyAvailability $saved | Should -BeNullOrEmpty
                $a.LongestZeroMinutes = 1
                $a.Periods[0].Minutes = 1
                (Get-SHIRDashboard $today @($saved) 7).Changes[1].Day | Should -BeNullOrEmpty
                $saved.Reliability = @(Get-SHIRScorecard $saved)
                # Both ends can round to an integer sum even for nonzero, sub-one readings.
                foreach ($fraction in 1e-18, ([math]::BitDecrement(1.0))) {
                    $saved.Assessment.Summary[2].Mean = (720 + 719 * $fraction) / 1440
                    Get-SHIRDailyAvailability $saved | Should -Be 99.8613
                }
                $saved.Reliability = $null
                $a.Periods = $null
                Get-SHIRDailyAvailability $saved | Should -Be 99.8613
            }
        }

        It 'withholds inconsistent VM CPU readings independently of the runtime' {
            foreach ($day in $days) {
                $day.Requested.VM = $true
                $day.ComparisonProfile = '[85,85,10,0,0,"rg","host","",["a:2"]]'
                $day | Add-Member -NotePropertyMembers @{VMName='host'; VMResourceGroup='rg'}
                $day.VM = @{CPUSamples=1440; PeakCPU=20; AverageCPU=15; P95CPU=20}
            }
            (Get-SHIRDashboard $today $prior 7).Changes[0].Day | Should -Be 0
            (Get-SHIROutlook $today $prior 85 10)[0].Days | Should -Be 8
            $prior[0].VM.AverageCPU = 99
            $prior[1].VM.PeakCPU = 'invalid'
            $board = Get-SHIRDashboard $today $prior 7
            $board.Changes[0].Day | Should -BeNullOrEmpty
            $board.Changes[0].Week | Should -Be 0
            (Get-SHIRTrend $today $prior | Where-Object Name -EQ VMMeanCPU).Days | Should -Be 5
            (Get-SHIROutlook $today $prior 85 10).Days | Should -Be @(6,8,0)
        }

        It 'keeps independent dashboard and forecast values when one aggregate is malformed' {
            foreach ($day in $days) {
                $day.Requested.Pipeline = $true
                $day.Pipeline = @{
                    WindowBasis='LastUpdated'; Incomplete=$false; SuccessfulCopies=1; FailedCopies=0; CopiesWithBytes=1
                    Copies=@(@{Status='Succeeded'; Bytes=1GB; Seconds=1024}); SuccessPercent=100
                    SuccessfulCopyBytes=1GB; WeightedBytesPerSecond=1MB
                }
            }
            $prior[0].Availability.ObservedPercent = 'unknown'
            $prior[0].Pipeline.SuccessPercent = 'unknown'
            $prior[1].Pipeline.SuccessfulCopyBytes = 'unknown'
            $prior[2].Pipeline.WeightedBytesPerSecond = 'unknown'
            $board = Get-SHIRDashboard $today $prior 7
            $board.Changes[1].Day | Should -BeNullOrEmpty
            $board.Changes[2].Day | Should -BeNullOrEmpty
            $board.Rows[-2].GiB | Should -Be 1
            $board.Rows[-3].GiB | Should -BeNullOrEmpty
            $board.Rows[-3].Rate | Should -Be 1
            $board.Rows[-4].Rate | Should -BeNullOrEmpty
            (Get-SHIRTrend $today $prior | Where-Object Name -EQ WeightedBytesPerSecond).Days | Should -Be 6
            (Get-SHIROutlook $today $prior 85 10).Days | Should -Be @(0,8,7)
            $prior[1].Pipeline.SuccessfulCopyBytes = 1GB
            (Get-SHIROutlook $today $prior 85 10)[2].Next | Should -Be 1
        }

        It 'checks the stored pressure decision against durations and the configured threshold' {
            (Get-SHIRPlan $today $prior).State | Should -Be NoObservedPressure
            $queue = (Get-SHIROutlook $today $prior 85 10)[1]
            $queue.Days | Should -Be 8
            $queue.Next | Should -Be 2
            (Get-SHIRTrend $today $prior | Where-Object Name -EQ QueueLength).State | Should -Be Stable
            $yesterday = $prior[0]
            $yesterday.Capacity.State = 'SustainedPressure'
            (Get-SHIRPlan $today $prior).State | Should -Be InsufficientEvidence
            $yesterday.Assessment.Summary[1].Min = 512MB
            $yesterday.Assessment.Summary[1].Max = 3GB
            $yesterday.Capacity.Pressure[1].LongestQueuedPressureMinutes = 5
            (Get-SHIRPlan $today $prior).State | Should -Be IsolatedPressure
            $yesterday.Capacity.State = 'NoSustainedPressure'
            (Get-SHIRPlan $today $prior).State | Should -Be InsufficientEvidence
            $yesterday.Capacity.SustainedMinutes = 6
            (Get-SHIRPlan $today $prior).State | Should -Be InsufficientEvidence
        }
    }
}
