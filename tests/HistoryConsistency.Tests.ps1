Describe 'Cross-function history and pressure decisions' {
    InModuleScope SHIRDoctor {
        BeforeEach {
            $end = [datetime]::new(2026,7,2,1,30,0,[DateTimeKind]::Utc)
            $days = foreach ($age in 0..7) {
                $start = $end.AddDays(-1 - $age)
                $summary = foreach ($name in 'CpuPercentage','AvailableMemory','AvailableNodeNumber','QueueLength','AverageTaskPickupDelay') {
                    $value = if ($name -eq 'AvailableMemory') { 2GB } else { 2 }
                    @{Name=$name; Definition='minute-v1'; Verified=$true; Invalid=0; Samples=1440; Min=$value; Mean=$value; Max=$value}
                }
                $summary[0].Min = 1
                $summary[0].Max = 3
                [pscustomobject]@{
                    Schema=2; ModuleVersion='2.35.5'; StartUtc=$start; EndUtc=$start.AddDays(1); Hours=24
                    Target='s/rg/f'; Runtime='ir'; Complete=$true; Gaps=@()
                    Requested=@{Capacity=$true; Pipeline=$false; VM=$false; Guest=$false; History=$false}
                    Nodes=@(@{Name='a';Status='Online';Limit=8;Jobs=1},@{Name='b';Status='Online';Limit=8;Jobs=1})
                    ComparisonProfile='[85,85,10,0,0,"rg","","",["a:8","b:8"]]'
                    Assessment=@{Health='Healthy'; Missing=@(); Cautions=@(); Critical=@(); Warnings=@(); Summary=$summary}
                    Findings=@(); Pipeline=$null; Guest=$null; VM=$null
                    Capacity=@{State='NoSustainedPressure'; OnlineNodes=2; AvailableSlots=14; SustainedMinutes=5
                        Recommendations=@(); Pressure=@(
                            @{Metric='CpuPercentage'; MatchedMinutes=1440; LongestQueuedPressureMinutes=0}
                            @{Metric='AvailableMemory'; MatchedMinutes=1440; LongestQueuedPressureMinutes=0}
                        )}
                }
            }
            $today = $days[0]
            $prior = $days[1..7]
            $old = $prior[0]
            Test-SHIRGate $today -StrictTelemetry | Should -BeTrue
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
        }

        It 'withholds a day with <fault> in every comparison and still records a real topology change' -ForEach @(
            @{fault='a stale profile after save and import'}
            @{fault='a one-hour interval supplied directly'}
        ) {
            $old.Nodes[0].Name = 'A'
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
            (Get-SHIRPlan $today $prior).VerifiedWindows | Should -Be 8
            (Get-SHIRBrief $today $prior).Comparison | Should -Be Comparable
            if ($fault -like '*profile*') {
                $old.Nodes[0].Limit = 4
                $null = Save-SHIRHistory $old $TestDrive
                $prior[0] = Import-SHIRHistory $TestDrive $end
            }
            else { $old.StartUtc = $old.StartUtc.AddHours(23) }

            Test-SHIRGate $prior[0] -AllowPartial | Should -BeFalse
            (Get-SHIRBrief $today $prior).Comparison | Should -Be Unavailable
            foreach ($command in 'Get-SHIRTrend','Compare-SHIRBaseline') {
                $queue = & $command $today $prior | Where-Object Name -EQ QueueLength
                $queue.Days | Should -Be 6
                $queue.State | Should -Be Unknown
            }
            (Get-SHIRPlan $today $prior).VerifiedWindows | Should -Be 7
            (Get-SHIROutlook $today $prior 85 10)[1].Days | Should -Be 7
            (Get-SHIRDashboard $today $prior 7).Rows[-2].Available | Should -BeFalse
            @(Add-SHIRHistoryEvidence $today $prior 7 85 10).Count | Should -Be 6
            if ($fault -like '*profile*') { $today.Drift.Changes.Setting | Should -Contain 'Node/a/Slots' }
            else { $today.Drift.HasPrevious | Should -BeFalse }
        }

        It 'rejects a duplicate roster key and a stale current profile before selecting history' {
            $today.ComparisonProfile = '[85,85,10,0,0,"rg","","",["a:8","A:8"]]'
            Test-SHIRGate $today -StrictTelemetry | Should -BeFalse
            $today.ComparisonProfile = $old.ComparisonProfile
            $today.Nodes[1].Limit = 4
            (Get-SHIRPlan $today $prior).VerifiedWindows | Should -Be 0
            (Get-SHIRTrend $today $prior)[0].State | Should -Be Unknown
        }

        It 'does not compare days with a hidden VM mapping or a stale VM resource group' {
            $old | Add-Member -NotePropertyMembers @{VMName=''; VMResourceGroup='RG'}
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
            (Get-SHIRPlan $today $prior).VerifiedWindows | Should -Be 8
            $old.VMName = 'host'
            Test-SHIRGate $old -StrictTelemetry | Should -BeFalse
            (Get-SHIRPlan $today $prior).VerifiedWindows | Should -Be 7
            (Get-SHIRBrief $today $prior).Comparison | Should -Be Unavailable
            $old.VMName = ''
            $old.VMResourceGroup = 'elsewhere'
            Test-SHIRGate $old -StrictTelemetry | Should -BeFalse
            (Get-SHIRTrend $today $prior)[0].Days | Should -Be 6
            $old.VMResourceGroup = 'rg'
            foreach ($day in $days) { $day.ComparisonProfile = '[85,85,10,0,0,"rg","host","",["a:8","b:8"]]' }
            Test-SHIRGate $old -StrictTelemetry | Should -BeFalse
            (Compare-SHIRBaseline $today $prior)[0].Days | Should -Be 0
            (Get-SHIRPlan $today $prior).VerifiedWindows | Should -Be 0
        }

        It 'checks full-window pressure on <signal> without joining minutes across gaps' -ForEach @(
            @{signal='CPU'; index=0; low=85; high=95; average=90}
            @{signal='memory'; index=1; low=256MB; high=768MB; average=512MB}
        ) {
            $metric = $old.Assessment.Summary[$index]
            $metric.Min = $low
            $metric.Max = $high
            $metric.Mean = $average
            $old.Assessment.Health = 'Warning'
            $pressure = $old.Capacity.Pressure[$index]
            Test-SHIRGate $old -StrictTelemetry | Should -BeFalse
            (Get-SHIRPlan $today $prior).State | Should -Be InsufficientEvidence
            (Get-SHIRBrief $today $prior).Comparison | Should -Be Unavailable
            $old.Capacity.State = 'SustainedPressure'
            $pressure.LongestQueuedPressureMinutes = 1440
            $old.Findings = @(Get-SHIRFinding $old)
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
            (Get-SHIRPlan $today $prior).State | Should -Be IsolatedPressure
            (Get-SHIRBrief $today $prior).Comparison | Should -Be Comparable
            $metric.Samples = $pressure.MatchedMinutes = 1439
            $pressure.LongestQueuedPressureMinutes = 720
            (Get-SHIRPlan $today $prior).State | Should -Be IsolatedPressure
            $pressure.LongestQueuedPressureMinutes = 719
            (Get-SHIRPlan $today $prior).State | Should -Be InsufficientEvidence
        }

        It 'uses the observed <varying> endpoints only when the complete series is paired' -ForEach @(
            @{varying='CPU'}
            @{varying='queue'}
        ) {
            $cpu = $old.Assessment.Summary[0]
            $queue = $old.Assessment.Summary[3]
            $cpu.Max = 85
            if ($varying -eq 'queue') {
                $cpu.Min = 85
                $cpu.Max = 95
                $cpu.Mean = 90
                $queue.Min = 0
                $queue.Mean = 2.0 / 1440
            }
            $old.Assessment.Health = 'Warning'
            $pressure = $old.Capacity.Pressure[0]
            Test-SHIRGate $old -StrictTelemetry | Should -BeFalse
            (Get-SHIRPlan $today $prior).State | Should -Be InsufficientEvidence
            $pressure.LongestQueuedPressureMinutes = 1
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
            (Get-SHIRPlan $today $prior).State | Should -Be NoObservedPressure
            $pressure.LongestQueuedPressureMinutes = 1440
            $old.Capacity.State = 'SustainedPressure'
            Test-SHIRGate $old -StrictTelemetry | Should -BeFalse
            (Get-SHIRPlan $today $prior).State | Should -Be InsufficientEvidence
            # The unpaired minute could be the only pressured observation.
            $old.Capacity.State = 'NoSustainedPressure'
            $pressure.LongestQueuedPressureMinutes = 0
            $pressure.MatchedMinutes = 1439
            if ($varying -eq 'CPU') {
                $queue.Samples = 1439
                $old.Capacity.Pressure[1].MatchedMinutes = 1439
            }
            else { $cpu.Samples = 1439 }
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
            (Get-SHIRPlan $today $prior).State | Should -Be NoObservedPressure
        }

        It 'bounds <varying> pressure by the sum even if one minute can end a streak' -ForEach @(
            @{varying='CPU'; index=0; low=84; high=90; repeated=90}
            @{varying='memory'; index=1; low=512MB; high=1GB; repeated=512MB}
            @{varying='queue'; index=3; low=0; high=2; repeated=2}
        ) {
            $cpu = $old.Assessment.Summary[0]
            if ($varying -eq 'queue') {
                $cpu.Min = 85
                $cpu.Max = 95
                $cpu.Mean = 90
            }
            $signal = $old.Assessment.Summary[$index]
            $signal.Min = $low
            $signal.Max = $high
            $signal.Mean = (1438.0 * $repeated + $low + $high) / 1440
            $old.Assessment.Health = 'Warning'
            $pressure = $old.Capacity.Pressure[[int]($varying -eq 'memory')]
            $pressure.LongestQueuedPressureMinutes = 1
            $old.Findings = @(Get-SHIRFinding $old)
            Test-SHIRGate $old -StrictTelemetry | Should -BeFalse
            (Get-SHIRPlan $today $prior).State | Should -Be InsufficientEvidence
            (Get-SHIRBrief $today $prior).Comparison | Should -Be Unavailable
            $old.Capacity.State = 'SustainedPressure'
            $pressure.LongestQueuedPressureMinutes = 719
            Test-SHIRGate $old -StrictTelemetry | Should -BeFalse
            $pressure.LongestQueuedPressureMinutes = 720
            $old.Findings = @(Get-SHIRFinding $old)
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
            (Get-SHIRPlan $today $prior).State | Should -Be IsolatedPressure
            (Get-SHIRBrief $today $prior).Comparison | Should -Be Comparable
        }

        It 'keeps only one possible pressured CPU observation at the inclusive threshold' {
            $cpu = $old.Assessment.Summary[0]
            $cpu.Min = 84
            $cpu.Max = 85
            $cpu.Mean = (1439 * 84 + 85) / 1440
            $old.Assessment.Health = 'Warning'
            $old.Capacity.Pressure[0].LongestQueuedPressureMinutes = 1
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
            $old.Capacity.Pressure[0].LongestQueuedPressureMinutes = 2
            Test-SHIRGate $old -AllowPartial | Should -BeFalse
        }

        It 'reports a 100 percent regression only for seven matched windows with aligned hourly data' {
            foreach ($day in $days) {
                $q = $day.Assessment.Summary[3]
                if ($day.EndUtc -ne $end) { $q.Min = $q.Max = $q.Mean = 1 }
                $day | Add-Member -NotePropertyName Hourly -NotePropertyValue @(foreach ($i in 0..23) {
                    @{Name='QueueLength';StartUtc=$day.StartUtc.AddHours($i);Samples=60;Mean=$q.Mean}
                })
            }
            foreach ($command in 'Get-SHIRTrend','Compare-SHIRBaseline') {
                $queue = & $command $today $prior -ChangePercent 100 | Where-Object Name -EQ QueueLength
                $queue.Days | Should -Be 7
                $queue.ChangePercent | Should -Be 100
                $queue.State | Should -Be Regression
            }
            foreach ($hour in $today.Hourly) { $hour.Mean = 1 }
            foreach ($command in 'Get-SHIRTrend','Compare-SHIRBaseline') {
                $queue = & $command $today $prior | Where-Object Name -EQ QueueLength
                $queue.Days | Should -Be 7
                $queue.State | Should -Be Unknown
                $queue.ChangePercent | Should -BeNullOrEmpty
            }
            foreach ($hour in $today.Hourly) { $hour.Mean = 2 }
            foreach ($day in $prior) {
                foreach ($i in 0..23) { $day.Hourly[$i].StartUtc = $today.Hourly[$i].StartUtc }
            }
            $queue = Get-SHIRTrend $today $prior | Where-Object Name -EQ QueueLength
            $queue.Days | Should -Be 0
            $queue.State | Should -Be Unknown
        }

        It 'rejects invalid, unaligned, out-of-window and duplicate timestamps without erasing independent evidence' {
            $old | Add-Member -NotePropertyName Hourly -NotePropertyValue @(foreach ($i in 0..23) {
                @{Name='QueueLength';StartUtc=$old.StartUtc.AddHours($i);Samples=60;Mean=2}
            })
            foreach ($bad in 'invalid',$old.StartUtc.AddMinutes(1),$old.EndUtc,$old.StartUtc.AddHours(-1),$old.Hourly[1].StartUtc) {
                $old.Hourly[0].StartUtc = $bad
                Test-SHIRGate $old -AllowPartial | Should -BeFalse
                $queue = (Get-SHIRDashboard $today $prior 7).Rows[-2].Queue
                $queue[0] | Should -BeNullOrEmpty
                $queue[2] | Should -Be 2
                $trend = Get-SHIRTrend $today $prior
                ($trend | Where-Object Name -EQ QueueLength).Days | Should -Be 6
                ($trend | Where-Object Name -EQ CpuPercentage).Days | Should -Be 7
            }
        }

        It 'keeps valid adjacent hours and independent signals when a stored mean exceeds its peak' {
            $old | Add-Member -NotePropertyName Hourly -NotePropertyValue @(foreach ($i in 0..23) {
                @{Name='QueueLength';StartUtc=$old.StartUtc.AddHours($i);Samples=60;Mean=2}
            })
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
            $old.Hourly[1].Mean = 20
            foreach ($asTable in $true,$false) {
                $prior[0] = $old | ConvertTo-Json -Depth 16 | ConvertFrom-Json -AsHashtable:$asTable
                Test-SHIRGate $prior[0] -StrictTelemetry -FailOn Warning | Should -BeFalse
                $queue = (Get-SHIRDashboard $today $prior 7).Rows[-2].Queue
                $queue[0] | Should -Be 2
                $queue[1] | Should -BeNullOrEmpty
                $queue[2] | Should -Be 2
                $html = (Format-SHIRHostSection $prior[0] $true) -join ''
                $html | Should -Match 'Peak hourly mean 2<'
                $html | Should -Not -Match 'Peak hourly mean 20|<td>20</td>'
                (Get-SHIROutlook $today $prior 85 10)[1].Days | Should -Be 7
                $trend = Get-SHIRTrend $today $prior
                ($trend | Where-Object Name -EQ QueueLength).Days | Should -Be 6
                ($trend | Where-Object Name -EQ CpuPercentage).Days | Should -Be 7
                (Get-SHIRPlan $today $prior).VerifiedWindows | Should -Be 7
                $prior[0].Hourly[1].Mean | Should -Be 20
            }
        }

        It 'checks sample-weighted hourly means and counts for a partial day with a non-midnight cutoff' {
            $q = $old.Assessment.Summary[3]
            $q.Min = 1
            $q.Max = 3
            $q.Samples = 1410
            foreach ($row in $old.Capacity.Pressure) { $row.MatchedMinutes = 1410 }
            $q.Mean = (1380 * 2 + 30) / 1410
            $old | Add-Member -NotePropertyName Hourly -NotePropertyValue @(foreach ($i in 0..23) {
                @{Name='QueueLength';StartUtc=$old.StartUtc.AddHours($i);Samples=60;Mean=2}
            })
            $old.Hourly[0].Samples = 30
            $old.Hourly[0].Mean = 1
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
            $old.Hourly[1].Mean = 2.1
            Test-SHIRGate $old -StrictTelemetry | Should -BeFalse
            (Get-SHIRDashboard $today $prior 7).Rows[-2].Queue[1] | Should -BeNullOrEmpty
            $old.Hourly[1].Mean = 2
            $old.Hourly[0].Samples = 31
            Test-SHIRGate $old -AllowPartial | Should -BeFalse
        }

        It 'requires proven adjacent hours of pressure and permits a missing minute to interrupt the run' {
            $cpu = $old.Assessment.Summary[0]
            $cpu.Max = 90
            $cpu.Mean = (120 * 90 + 1320 * 2) / 1440
            $old.Assessment.Health = 'Warning'
            $old | Add-Member -NotePropertyName Hourly -NotePropertyValue @(foreach ($i in 0..23) {
                @{Name='CpuPercentage'; StartUtc=$old.StartUtc.AddHours($i); Samples=60; Mean=$(if ($i -lt 2) {90} else {2})}
            })
            $pressure = $old.Capacity.Pressure[0]
            $pressure.LongestQueuedPressureMinutes = 1
            $old.Findings = @(Get-SHIRFinding $old)
            Test-SHIRGate $old -StrictTelemetry | Should -BeFalse
            (Get-SHIRPlan $today $prior).VerifiedWindows | Should -Be 7
            (Get-SHIRBrief $today $prior).Comparison | Should -Be Unavailable
            $old.Capacity.State = 'SustainedPressure'
            $pressure.LongestQueuedPressureMinutes = 120
            $old.Findings = @(Get-SHIRFinding $old)
            $old.Findings.RuleId | Should -Contain SHIR005
            ((ConvertTo-SHIRMarkdown $old) -join '') | Should -Match 'SHIR005'
            $pressure.LongestQueuedPressureMinutes = 119
            Test-SHIRGate $old -AllowPartial | Should -BeFalse
            @(Get-SHIRFinding $old).RuleId | Should -Not -Contain SHIR005
            (Get-SHIRDashboard $today $prior 7).Rows[-2].Rules | Should -Not -Contain SHIR005
            ((Format-SHIRPlanningSection $old $true) -join '') | Should -Match 'Queued pressure</dt><dd>Unknown'
            ((Format-SHIRAttention $old $true) -join '') | Should -Not -Match 'SHIR005|119 consecutive'
            ((ConvertTo-SHIRMarkdown $old) -join '') | Should -Not -Match 'SHIR005'
            $pressure.LongestQueuedPressureMinutes = 120
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
            (Get-SHIRBrief $today $prior).Resolved | Should -Contain SHIR005
            (Get-SHIRPlan $today $prior).State | Should -Be IsolatedPressure
            $old.Hourly[0].Samples = 59
            $cpu.Samples = $pressure.MatchedMinutes = 1439
            $cpu.Mean = (119 * 90 + 1320 * 2) / 1439
            Test-SHIRGate $old -StrictTelemetry | Should -BeFalse
            $pressure.LongestQueuedPressureMinutes = 60
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
            (Get-SHIRPlan $today $prior).State | Should -Be IsolatedPressure
        }

        It 'counts every CPU minute at the warning maximum and no queue minutes at a zero mean' {
            $cpu = $old.Assessment.Summary[0]
            $cpu.Max = 85
            $cpu.Mean = (60 * 85 + 1380 * 2) / 1440
            $old.Assessment.Health = 'Warning'
            $old | Add-Member -NotePropertyName Hourly -NotePropertyValue @(foreach ($i in 0..23) {
                @{Name='CpuPercentage'; StartUtc=$old.StartUtc.AddHours($i); Samples=60; Mean=$(if (!$i) {85} else {2})}
            })
            $pressure = $old.Capacity.Pressure[0]
            $pressure.LongestQueuedPressureMinutes = 1
            Test-SHIRGate $old -StrictTelemetry | Should -BeFalse
            (Get-SHIRPlan $today $prior).VerifiedWindows | Should -Be 7
            (Get-SHIRBrief $today $prior).Comparison | Should -Be Unavailable

            $pressure.LongestQueuedPressureMinutes = 60
            $old.Capacity.State = 'SustainedPressure'
            $old.Capacity.Recommendations = @('Review overlapping workloads and capacity during sustained queued pressure.')
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
            ((ConvertTo-SHIRMarkdown $old) -join '') | Should -Match 'Capacity: SustainedPressure.*Review overlapping'
            $queue = $old.Assessment.Summary[3]
            $queue.Min = 0
            $queue.Mean = (1380 * 2) / 1440
            $old.Hourly += @(foreach ($i in 0..23) {
                @{Name='QueueLength'; StartUtc=$old.StartUtc.AddHours($i); Samples=60; Mean=$(if (!$i) {0} else {2})}
            })
            Test-SHIRGate $old -StrictTelemetry | Should -BeFalse
            (Get-SHIRPlan $today $prior).VerifiedWindows | Should -Be 7
            $markdown = (ConvertTo-SHIRMarkdown $old) -join ''
            $markdown | Should -Match 'Capacity: Unknown'
            $markdown | Should -Not -Match 'Review overlapping'
            ((Format-SHIRPlanningSection $old $true) -join '') | Should -Not -Match 'Review overlapping'
            $pressure.LongestQueuedPressureMinutes = 0
            $old.Capacity.State = 'NoSustainedPressure'
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
            ((ConvertTo-SHIRMarkdown $old) -join '') | Should -Not -Match 'Review overlapping'
        }

        It 'reconciles both extrema with hourly totals, including the residual for a missing hour' {
            $q = $old.Assessment.Summary[3]
            $q.Min = 1.98
            $q.Max = 20
            $old | Add-Member -NotePropertyName Hourly -NotePropertyValue @(foreach ($i in 0..23) {
                @{Name='QueueLength'; StartUtc=$old.StartUtc.AddHours($i); Samples=60; Mean=2}
            })
            foreach ($field in 'Max','Min') {
                if ($field -eq 'Min') { $q.Min = 0; $q.Max = 2.02 }
                Test-SHIRGate $old -StrictTelemetry | Should -BeFalse
                (Get-SHIROutlook $today $prior 85 10)[1].Days | Should -Be 7
                (Get-SHIRPlan $today $prior).VerifiedWindows | Should -Be 7
                (Get-SHIRTrend $today $prior | Where-Object Name -EQ QueueLength).State | Should -Be Unknown
            }
            $old.Hourly = $old.Hourly[0..22]
            Test-SHIRGate $old -StrictTelemetry | Should -BeFalse
            $q.Mean = (23 * 60 * 2 + 59 * 2.02) / 1440
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
            (Get-SHIROutlook $today $prior 85 10)[1].Days | Should -Be 8
        }

        It 'treats conflicts as stronger than a saved verified flag while retaining unrelated observations' {
            $old.Assessment.Summary[3].Conflicts = 1
            foreach ($table in $true, $false) {
                $prior[0] = $old | ConvertTo-Json -Depth 16 | ConvertFrom-Json -AsHashtable:$table
                Test-SHIRGate $prior[0] -AllowPartial | Should -BeFalse
                (Get-SHIRBrief $today $prior).Comparison | Should -Be Unavailable
                (Get-SHIRPlan $today $prior).VerifiedWindows | Should -Be 7
                (Get-SHIROutlook $today $prior 85 10)[1].Days | Should -Be 7
                foreach ($command in 'Compare-SHIRBaseline','Get-SHIRTrend') {
                    $result = & $command $today $prior
                    ($result | Where-Object Name -EQ QueueLength).Days | Should -Be 6
                    ($result | Where-Object Name -EQ CpuPercentage).Days | Should -Be 7
                }
            }
        }

        It 'never interprets an unsupported explicit schema as an older standalone shape' {
            $old.StartUtc = $null
            $old.Capacity.State = 'SustainedPressure'
            $old.Capacity.Pressure = @()
            foreach ($schema in 3, 1, '2', $null) {
                $old.Schema = $schema
                Test-SHIRGate $old | Should -BeFalse
                (Get-SHIRDashboard $today $prior 7).Rows[-2].Available | Should -BeFalse
                (Get-SHIRPlan $today $prior).VerifiedWindows | Should -Be 7
                (Get-SHIROutlook $today $prior 85 10)[1].Days | Should -Be 7
                (Get-SHIRTrend $today $prior | Where-Object Name -EQ QueueLength).Days | Should -Be 6
            }
        }

        It 'recomputes failover from workers and rejects stale slot claims without modifying the saved report' {
            foreach ($node in $old.Nodes) { $node.Jobs = 4 }
            $old.Capacity.AvailableSlots = 8
            $old | Add-Member -NotePropertyName Plan -NotePropertyValue (Get-SHIRPlan $old)
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
            foreach ($table in $true,$false) {
                $saved = $old | ConvertTo-Json -Depth 16 | ConvertFrom-Json -AsHashtable:$table
                $saved.Capacity.OnlineNodes = 9
                $saved.Capacity.AvailableSlots = 99
                Test-SHIRGate $saved -AllowPartial | Should -BeFalse
                $saved.Nodes[0].Jobs = 8
                (Get-SHIRCapacity $saved).AvailableSlots | Should -Be 4
                (Get-SHIRPlan $saved).SlotsAfterLargestLoss | Should -Be -4
                $html = (Format-SHIRPlanningSection $saved $true) -join ''
                $html | Should -Match 'Online nodes</dt><dd>2</dd>.*Free slots now</dt><dd>4</dd>'
                $html | Should -Match 'Slot Deficit.*Slots after largest loss</dt><dd>-4</dd>'
                $saved.Capacity.AvailableSlots | Should -Be 99
                $saved.Capacity.OnlineNodes = 2
                $saved.Capacity.AvailableSlots = 4
                Test-SHIRGate $saved -StrictTelemetry | Should -BeFalse
                $saved.Plan = Get-SHIRPlan $saved
                Test-SHIRGate $saved -StrictTelemetry | Should -BeTrue
            }
        }

        It 'withholds primary CPU when two copies of one VM read disagree' {
            foreach ($day in $days) {
                $day.Requested.VM = $day.Requested.NodeWorkload = $true
                $day.ComparisonProfile = '[85,85,10,0,0,"rg","host","",["a:8","b:8"]]'
                $day | Add-Member -NotePropertyMembers @{VMName='host'; VMResourceGroup='rg'}
                $day.VM = @{Power='PowerState/running'; CPUSamples=1440; PeakCPU=40; AverageCPU=40; CollectionErrors=@(); IO=@{}}
                foreach ($name in 'Disk Read Bytes','Disk Write Bytes','Network In Total','Network Out Total') {
                    $day.VM.IO[$name] = @{Samples=1440; Bytes=1}
                }
                $day | Add-Member -NotePropertyName NodeWorkload -NotePropertyValue @(foreach ($node in $day.Nodes) {
                    @{Node=$node.Name; Status='Online'; Limit=8; Jobs=1; Verified=$true; Metrics=$day.Assessment.Summary[0..1]}
                })
                $day.NodeWorkload[0].VMName = 'HOST'
                $day.NodeWorkload[0].VM = $day.VM.Clone()
            }
            $policy = @{thresholds=@{cpuWarningPercent=85}}
            Test-SHIRGate $old -StrictTelemetry | Should -BeTrue
            (Test-SHIRPolicy $old $policy).State | Should -Be Pass
            (Get-SHIROutlook $today $prior 85 10)[0].Days | Should -Be 8
            $old.NodeWorkload[0].VM.PeakCPU = 95
            $old.NodeWorkload[0].VM.AverageCPU = (1439 * 40 + 95) / 1440
            foreach ($table in $true, $false) {
                $prior[0] = $old | ConvertTo-Json -Depth 16 | ConvertFrom-Json -AsHashtable:$table
                Test-SHIRGate $prior[0] -AllowPartial | Should -BeFalse
                (Test-SHIRPolicy $prior[0] $policy).State | Should -Be Unknown
                (Get-SHIRDashboard $today $prior 7).Rows[-2].CPU | Should -BeNullOrEmpty
                (Get-SHIROutlook $today $prior 85 10)[0].Days | Should -Be 7
                (Get-SHIRTrend $today $prior | Where-Object Name -EQ VMMeanCPU).State | Should -Be Unknown
                (Get-SHIRBrief $today $prior).Comparison | Should -Be Unavailable
            }
        }
    }
}
