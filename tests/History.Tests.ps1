Describe 'Private daily snapshots' {
    It 'round trips by cutoff without clobbering reports' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {throw 'offline'}
        $end=[datetime]::UtcNow.Date
        $r=Invoke-SHIRDailyReport rg factory ir -EndUtc $end -Context @{Subscription=@{Id='s'}}
        $path=Save-SHIRHistory $r $TestDrive
        (Save-SHIRHistory $r $TestDrive -KeepExisting) | Should -Be $path
        $r.Runtime='another'
        {Save-SHIRHistory $r $TestDrive -KeepExisting} | Should -Throw '*another target*'
        $r.Runtime='ir'
        {Save-SHIRHistory $r $TestDrive -ErrorAction Stop} | Should -Throw
        (Import-SHIRHistory $TestDrive $end.AddDays(1)).Target | Should -Be $r.Target
        @(Import-SHIRHistory $TestDrive $end).Count | Should -Be 0
        $r.EndUtc=$end.AddMinutes(1)
        Export-SHIRReport $r $path
        {Import-SHIRHistory $TestDrive $end.AddDays(1)} | Should -Throw '*window*'
    }
    It 'flags deviation with a zero MAD and withholds insufficient history' {
        $days=0..7 | ForEach-Object {
            @{Runtime='ir';Target='f';Hours=24;EndUtc=[datetime]::UtcNow.Date.AddDays(-$_);Assessment=@{Summary=@([pscustomobject]@{Name='QueueLength';Mean=2;Samples=1440;Verified=$true;Definition='minute-v1'})}}
        }
        $days[0].Assessment.Summary[0].Mean=5
        (Get-SHIRTrend $days[0] $days)[0].Outlier | Should -BeTrue
        (Get-SHIRTrend $days[0] @())[0].Outlier | Should -BeNullOrEmpty
    }
}
