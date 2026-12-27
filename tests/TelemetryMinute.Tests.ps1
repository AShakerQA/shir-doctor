Describe 'Minute bucketing in the telemetry loop' {
    InModuleScope SHIRDoctor {
        It 'uses fixed UTC minute expectations for local, offset and unzoned observations' {
            $utc = [datetime]::new(2026, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
            $last = [datetime]::new(9999, 12, 31, 23, 59, 0, [DateTimeKind]::Utc)
            foreach ($case in @(
                @{Value=$utc; Expected=$utc}
                @{Value=$utc.AddTicks(-1); Expected=$utc.AddMinutes(-1)}
                @{Value=$utc.AddMinutes(1).AddTicks(-1); Expected=$utc}
                @{Value=$utc.ToLocalTime(); Expected=$utc}
                @{Value=[datetime]::SpecifyKind($utc, 'Unspecified'); Expected=$utc}
                @{Value=[datetimeoffset]::MinValue; Expected=[datetime]::MinValue}
                @{Value=[datetimeoffset]::MaxValue; Expected=$last}
                @{Value=([datetimeoffset]$utc).ToOffset([timespan]::FromMinutes(-210)); Expected=$utc}
                @{Value='2026-01-01T05:45:50.9999999+05:45'; Expected=$utc}
                @{Value='2025-12-31T19:00:02-05:00'; Expected=$utc}
                @{Value='2026-01-01T00:00:02'; Expected=$utc}
                @{Value=[datetime]::new(2026,7,1); Expected=$utc.AddDays(181)}
                @{Value='2026-03-29 01:30:59'; Expected=$utc.AddDays(87).AddMinutes(90)}
                @{Value='2026-10-25T01:30:59'; Expected=$utc.AddDays(297).AddMinutes(90)}
            )) {
                $minute = Get-SHIRMinute $case.Value
                $minute.Kind | Should -Be Utc
                $minute.Ticks | Should -Be $case.Expected.Ticks
                $series = Get-SHIRValidatedSeries QueueLength @(@{TimeStamp=$case.Value; Average=0})
                $series.Invalid | Should -Be 0
                $series.Minutes.Count | Should -Be 1
                $series.Minutes.ContainsKey($case.Expected) | Should -BeTrue
                @($series.Minutes.Keys)[0].Kind | Should -Be Utc
            }
        }

        It 'keeps a 00:15 UTC outage in the report, timeline and strict gate on a summer day' {
            function Invoke-SHIRRead($Command, $Arguments) {
                if ($Command -eq 'Get-AzMetric') {
                    return @{Data=@(foreach ($i in 0..1439) {
                        $v = switch ($Arguments.MetricName) {
                            'IntegrationRuntimeCpuPercentage' { 20 + $i % 2 }
                            'IntegrationRuntimeAvailableNodeNumber' { if ($i -eq 15) { 0 } else { 1 } }
                            default { 1 }
                        }
                        [pscustomobject]@{TimeStamp=[datetime]::new(2026,7,1).AddMinutes($i); Average=$v}
                    })}
                }
                @{Nodes=@([pscustomobject]@{NodeName='worker'; Status='Online'; ConcurrentJobsRunning=0; ConcurrentJobsLimit=3})}
            }
            $r = Invoke-SHIRDailyReport rg demo ir -Context @{Subscription=@{Id='s'}} -EndUtc ([datetime]::new(2026,7,2,0,0,0,[DateTimeKind]::Utc))
            $r.EndUtc.ToString('o') | Should -Be '2026-07-02T00:00:00.0000000Z'
            $r.Complete | Should -BeTrue
            ($r.Assessment.Summary | Where-Object Name -EQ AvailableNodeNumber).Samples | Should -Be 1440
            $r.Availability.ZeroMinutes | Should -Be 1
            ($r.Timeline.Events | Where-Object Event -EQ ZeroNodes).Utc.ToString('o') | Should -Be '2026-07-01T00:15:00.0000000Z'
            $r.Assessment.Health | Should -Be Critical
            Test-SHIRGate $r -StrictTelemetry -FailOn Warning | Should -BeFalse
            Test-SHIRGate ($r | ConvertTo-Json -Depth 16 | ConvertFrom-Json) | Should -BeFalse
        }

        It 'keeps conversion failures invalid and reserves the epoch fallback for a missing snapshot timestamp' {
            foreach ($stamp in 'invalid', '2026-02-29T00:00:00Z', '2026-01-01T00:00:00+19:00', @('a','b')) {
                { Get-SHIRMinute $stamp } | Should -Throw
                $series = Get-SHIRValidatedSeries QueueLength @(@{TimeStamp=$stamp; Average=1}) -Snapshot
                $series.Invalid | Should -Be 1
                $series.Minutes.Count | Should -Be 0
            }
            $noTime = @(@{Average=1})
            (Get-SHIRValidatedSeries QueueLength $noTime).Invalid | Should -Be 1
            (Get-SHIRValidatedSeries QueueLength $noTime -Snapshot).Minutes[[datetime]::UnixEpoch] | Should -Be 1
        }

        It 'deduplicates equivalent minutes and excludes the end of the UTC window' {
            $start = ([datetimeoffset]'2026-01-01T00:00:00Z').UtcDateTime
            $points = @(
                @{TimeStamp='2025-12-31T23:59:59.9999999Z'; Average=10}
                @{TimeStamp='2025-12-31T19:00:00-05:00'; Average=2}
                @{TimeStamp='2026-01-01T05:45:59+05:45'; Average=2}
                @{TimeStamp='2026-01-01T00:01:00Z'; Average=20}
            )
            $series = Get-SHIRValidatedSeries QueueLength $points $start $start.AddMinutes(1)
            $series.Minutes.Count | Should -Be 1
            $series.Minutes[$start] | Should -Be 2
            $series.Invalid | Should -Be 0
            $points[2].Average = 3
            $conflict = Get-SHIRValidatedSeries QueueLength $points $start $start.AddMinutes(1)
            $conflict.Minutes.Count | Should -Be 0
            $conflict.Invalid | Should -Be 1
        }
    }
}

Describe 'Signal identity survives combining provider blocks' {
    InModuleScope SHIRDoctor {
        It 'withholds the rejected signal in either order from every runtime series consumer' {
            $end = [datetime]::new(2026,1,1,0,0,0,[DateTimeKind]::Utc)
            $report = @{EndUtc=$end; Hours=1; Nodes=@(@{Name='n'; Jobs=1; Limit=8; Status='Online'})}
            $base = @(foreach ($name in 'CpuPercentage','AvailableMemory','QueueLength','AvailableNodeNumber','AverageTaskPickupDelay') {
                $points = @(foreach ($i in 1..60) {
                    $v = switch ($name) { CpuPercentage {90+$i%2} AvailableMemory {4GB} default {1} }
                    @{TimeStamp=$end.AddMinutes(-$i); Average=$v}
                })
                @{Name=$name; Points=$points}
            })
            (Get-SHIRCapacity $report $base).State | Should -Be SustainedPressure
            (Get-SHIRAvailability $base $end 1).ObservedPercent | Should -Be 100
            foreach ($name in 'CpuPercentage','AvailableMemory','QueueLength','AvailableNodeNumber') {
                $metrics = $base + @(@{Name=$name; Points=@(); ErrorCode='InvalidMetricIdentity'})
                foreach ($reverse in $false,$true) {
                    if ($reverse) { [array]::Reverse($metrics) }
                    $report.Assessment = Test-SHIRHealth $metrics $report.Nodes -WindowStart $end.AddHours(-1) -WindowEnd $end
                    Test-SHIRGate $report -AllowPartial | Should -BeFalse
                    ($report.Assessment.Summary | Where-Object Name -EQ $name).Samples | Should -Be 0
                    if ($name -eq 'AvailableNodeNumber') {
                        (Get-SHIRAvailability $metrics $end 1).ObservedPercent | Should -BeNullOrEmpty
                        (Get-SHIRCapacity $report $metrics).State | Should -Be SustainedPressure
                        continue
                    }
                    (Get-SHIRCapacity $report $metrics).State | Should -Be Unknown
                    (Get-SHIRHourlySeries $metrics $end 1 | Where-Object Name -EQ $name).Samples | Should -Be 0
                    $signal = if ($name -eq 'QueueLength') { 'CpuPercentage' } else { $name }
                    (Get-SHIRBottleneck $metrics $report.Nodes | Where-Object Signal -EQ $signal).State | Should -Be Unknown
                    if ($name -eq 'AvailableMemory') { continue }
                    Export-SHIREvidence $report $metrics "$TestDrive/id.json" -DeploymentUtc $end.AddMinutes(-30)
                    $row = (Get-Content "$TestDrive/id.json" -Raw | ConvertFrom-Json).Windows | Where-Object Metric -EQ $name
                    $row.BeforeCount + $row.AfterCount | Should -Be 0
                }
            }
        }
    }
}
