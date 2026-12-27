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
