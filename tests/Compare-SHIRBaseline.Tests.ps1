Describe 'Compare-SHIRBaseline' {
    It 'rejects duplicates and incomplete windows and handles zero' {
        $end = [datetime]::UtcNow
        $days = 0..7 | ForEach-Object {
            [pscustomobject]@{Runtime='ir';EndUtc=$end.AddDays(-$_);Hours=24;Assessment=@{Summary=@([pscustomobject]@{Name='QueueLength';Definition="minute-v1";Verified=$true;Mean=5;Samples=1440})}}
        }
        $today = $days[0]
        $today.Assessment.Summary[0].Mean = 10
        (Compare-SHIRBaseline $today $days).State | Should -Be Regression
        (Compare-SHIRBaseline $today $days -Days 30).State | Should -Be Unknown
        { Compare-SHIRBaseline $today ($days + $days) } | Should -Throw
        foreach ($day in $days) { $day.Assessment.Summary[0].Mean=0 }
        (Compare-SHIRBaseline $today $days).State | Should -Be ZeroBaseline
    }
}
