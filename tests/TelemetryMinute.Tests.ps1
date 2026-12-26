Describe 'Minute bucketing in the telemetry loop' {
    InModuleScope SHIRDoctor {
        It 'matches Get-SHIRMinute across UTC boundaries, offsets and local clock representations' {
            $utc = [datetime]::new(2026, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
            foreach ($stamp in @(
                $utc
                $utc.AddTicks(-1)
                $utc.AddMinutes(1).AddTicks(-1)
                $utc.ToLocalTime()
                [datetime]::SpecifyKind($utc, [DateTimeKind]::Unspecified)
                [datetimeoffset]::MinValue
                [datetimeoffset]::MaxValue
                ([datetimeoffset]$utc).ToOffset([timespan]::FromMinutes(-210))
                '2026-01-01T05:45:50.9999999+05:45'
                '2025-12-31T19:00:02-05:00'
            )) {
                $expected = Get-SHIRMinute $stamp
                $series = Get-SHIRValidatedSeries QueueLength @(@{TimeStamp=$stamp; Average=0})
                $series.Invalid | Should -Be 0
                $series.Minutes.Count | Should -Be 1
                $series.Minutes.ContainsKey($expected) | Should -BeTrue
                @($series.Minutes.Keys)[0].Kind | Should -Be Utc
            }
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
