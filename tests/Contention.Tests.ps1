Describe 'Concurrent copy evidence' {
    InModuleScope SHIRDoctor {
        It 'uses the same UTC clock for unzoned Azure fields, explicit offsets and activity details' {
            $start = [datetime]::new(2026, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
            $plain = [datetime]::SpecifyKind($start, [DateTimeKind]::Unspecified)
            $a = @{Pipeline='A'; StartUtc=$plain.AddSeconds(-30); EndUtc=$plain.AddMinutes(1)}
            $b = @{Pipeline='B'; StartUtc='2026-01-01T01:00:30+01:00'; EndUtc='2026-01-01T00:01:30Z'}
            $report = @{StartUtc=$start; EndUtc=$start.AddDays(1); Pipeline=@{Copies=@($a, $b)}}
            $observed = Get-SHIRContention $report @{}
            $observed.Peak | Should -Be 2
            $observed.Pipelines | Should -Be 'A, B'
            $observed.OverlapSeconds | Should -Be 30
            $observed.Skipped | Should -Be 0
            $b.StartUtc = 'invalid'
            (Get-SHIRContention $report @{}).Skipped | Should -Be 1
            $run = @{RunStart=$start; RunEnd=$start.AddMinutes(1)}
            $activity = @{ActivityRunStart=$a.StartUtc; ActivityRunEnd=$a.EndUtc}
            (Get-SHIRPipelineBreakdown $run @($activity)).CoveredSeconds | Should -Be 60
        }

        It 'clips intervals, counts overlap once and excludes touching boundaries' {
            $t=[datetime]::UtcNow.Date
            $r=@{StartUtc=$t;EndUtc=$t.AddMinutes(1);Pipeline=@{Copies=@(
                [pscustomobject]@{Pipeline='A';StartUtc=$t.AddMinutes(-1);EndUtc=$t.AddSeconds(20)}
                [pscustomobject]@{Pipeline='B';StartUtc=$t.AddSeconds(20);EndUtc=$t.AddMinutes(2)}
                [pscustomobject]@{Pipeline='C';StartUtc=$t.AddSeconds(15);EndUtc=$t.AddSeconds(25)}
                [pscustomobject]@{Pipeline='D'})}}
            $v=Get-SHIRContention $r @{'Percentage CPU'=@{$t=20};QueueLength=@{$t=0}}
            $v.Peak | Should -Be 2
            $v.Pipelines | Should -Be 'A, C'
            $v.OverlapSeconds | Should -Be 10
            $v.QueueAtPeak | Should -Be 0
            $v.Skipped | Should -Be 1
            $r.Pipeline.Copies=@()
            (Get-SHIRContention $r @{}).Peak | Should -BeNullOrEmpty
        }
    }
}
