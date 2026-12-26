Describe 'Offline charts' {
    InModuleScope SHIRDoctor {
        It 'keeps measured zero distinct from gaps and scales by observed maximum' {
            $end=[datetime]::UtcNow.Date
            $m=@{Name='CpuPercentage';Points=@(@{TimeStamp=$end.AddMinutes(-180);Average=0},@{TimeStamp=$end.AddMinutes(-1);Average=80})}
            $rows=@(Get-SHIRHourlySeries @($m) $end 3)
            $rows.Count | Should -Be 9
            $rows[0].Mean | Should -Be 0
            $rows[1].Samples | Should -Be 0
            $rows[2].Mean | Should -Be 80
            $chart=(ConvertTo-SHIRChart $rows[0..2] 'CPU') -join ''
            $chart | Should -Match 'unavailable'
            $chart | Should -Match 'Peak hourly mean 80'
            $chart | Should -Match 'UTC 0 '
        }
        It 'escapes activity labels and handles missing data' {
            $r=@{Hours=1;EndUtc=[datetime]::UtcNow;Hourly=@{Name='QueueLength';Mean=$null};Pipeline=@{RunBreakdowns=@(@{Intervals=@(@{Name='<bad>';Seconds=3});Longest=@{Seconds=3}})}}
            $h=ConvertTo-SHIRHtml $r
            $h | Should -Match 'No valid observations'
            $h | Should -Match '&lt;bad&gt;'
            $h | Should -Not -Match '<bad>'
        }
    }
}
