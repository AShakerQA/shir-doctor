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
