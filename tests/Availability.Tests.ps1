Describe 'Availability evidence' {
    It 'splits zero-node intervals at missing or conflicting minutes and handles averages' {
        $end=[datetime]::UtcNow.Date
        $points=foreach ($i in 60,4,5,7,8,9,10,11,12,13) {
            @{TimeStamp=$end.AddHours(-1).AddMinutes($i);Average=$(if ($i -eq 10) {0.5} elseif ($i -eq 11) {1} else {0})}
        }
        $points+=@{TimeStamp=$end.AddHours(-1).AddMinutes(8);Average=1}
        $r=Get-SHIRAvailability @([pscustomobject]@{Name='AvailableNodeNumber';Points=$points}) $end 1
        $r.ZeroMinutes | Should -Be 6
        $r.MixedMinutes | Should -Be 1
        $r.ObservedPercent | Should -Be 14.2857
        $r.UnobservedMinutes | Should -Be 52
        $r.Periods.Minutes | Should -Be @(2,1,1,2)
        $r.LongestZeroMinutes | Should -Be 2
        (Get-SHIRAvailability @() $end).ObservedPercent | Should -BeNullOrEmpty
        Export-SHIRReport @{Runtime='a';Availability=$r;EndUtc=$end;Assessment=@{}} "$TestDrive/view.html" Html
        Get-Content "$TestDrive/view.html" -Raw | Should -Match 'Zero-node periods'
    }
}
