Describe 'UTC history dashboard' {
    InModuleScope SHIRDoctor {
        It 'keeps missing days, excludes other targets and de-duplicates daily findings' {
            $end=[datetime]::UtcNow.Date
            $days=foreach ($age in 0,1,7) {
                [pscustomobject]@{Hours=24;EndUtc=$end.AddDays(-$age);Runtime='ir';Target='f'
                    Findings=@([pscustomobject]@{RuleId='A'},[pscustomobject]@{RuleId='A'})
                    VM=@{CPUSamples=1440;AverageCPU=10-$age}
                    Pipeline=@{SuccessfulCopies=1;CopiesWithBytes=1;SuccessfulCopyBytes=1GB;WeightedBytesPerSecond=2MB}
                    Hourly=@(foreach ($i in 0..23) { [pscustomobject]@{Name='QueueLength';Samples=$(if ($i) {60} else {20});Mean=$i/2} })}
            }
            $board=Get-SHIRDashboard $days[0] $days[1,2] 7
            $board.Rows.Count | Should -Be 8
            $board.Rows[1].Available | Should -BeFalse
            $board.Rows[0].Queue[0] | Should -BeNullOrEmpty
            $board.Rows[0].Queue[1] | Should -Be 0.5
            $board.Changes[0].Week | Should -Be 7
            $board.Changes[0].Day | Should -Be 1
            $board.Recurring[0].Count | Should -Be 3
            $html=ConvertTo-SHIRHtml @{Dashboard=$board;Hours=24;EndUtc=$end;Assessment=@{}}
            $html | Should -Match 'Recurring findings'
            $html | Should -Match 'Mean queue by hour'
        }
    }
}
