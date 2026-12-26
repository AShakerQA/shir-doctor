Describe 'Concurrent copy evidence' {
    InModuleScope SHIRDoctor {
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
