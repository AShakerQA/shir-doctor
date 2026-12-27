Describe 'Compare-SHIRBaseline' {
    InModuleScope SHIRDoctor {
        It 'agrees with Get-SHIRTrend on case-only changes, changed slot limits and missing profiles' {
            $end = [datetime]::new(2026,7,10,0,0,0,[DateTimeKind]::Utc)
            $ctx = @{Subscription=@{Id='s'}}
            $worker = @{Name='worker'; Status='Online'; Jobs=0; Limit=4}
            $depth = 1
            Mock Invoke-SHIRHealthReport {
                $rows = foreach ($name in 'CpuPercentage','AvailableMemory','AvailableNodeNumber','QueueLength','AverageTaskPickupDelay') {
                    @{Name=$name; Min=1; Max=3; Mean=2; Samples=1440; Invalid=0; Verified=$true; Definition='minute-v1'}
                }
                $rows[3].Min = $rows[3].Mean = $rows[3].Max = $depth
                [pscustomobject]@{
                    Schema=1; Runtime='ir'; Target='s/rg/f'; EndUtc=$EndUtc; Hours=24; Nodes=@($worker.Clone()); VM=$null
                    Assessment=@{Health='Healthy'; Summary=$rows; Critical=@(); Warnings=@(); Missing=@(); Cautions=@()}
                }
            }
            $days = foreach ($i in 1..7) {
                $day = Invoke-SHIRDailyReport rg f ir -EndUtc $end.AddDays(-$i) -Context $ctx
                Test-SHIRGate $day -StrictTelemetry | Should -BeTrue
                $day | ConvertTo-Json -Depth 16 | ConvertFrom-Json -AsHashtable:($i % 2 -eq 0)
            }
            $depth = 2
            $worker.Name = 'WORKER'
            $same = Invoke-SHIRDailyReport rg f ir -EndUtc $end -Context $ctx
            $worker.Limit = 8
            $changed = Invoke-SHIRDailyReport rg f ir -EndUtc $end -Context $ctx
            Test-SHIRGate $same -StrictTelemetry | Should -BeTrue
            Test-SHIRGate $changed -StrictTelemetry | Should -BeTrue
            foreach ($command in 'Compare-SHIRBaseline', 'Get-SHIRTrend') {
                $q = & $command $same $days | Where-Object Name -EQ QueueLength
                $q.ChangePercent | Should -Be 100
                $q.State | Should -Be Regression
                $q = & $command $changed $days | Where-Object Name -EQ QueueLength
                $q.Days | Should -Be 0
                $q.State | Should -Be Unknown
            }
            $days[0].ComparisonProfile = $null
            foreach ($command in 'Compare-SHIRBaseline', 'Get-SHIRTrend') {
                (& $command $same $days | Where-Object Name -EQ QueueLength).Days | Should -Be 6
            }
        }
    }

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
