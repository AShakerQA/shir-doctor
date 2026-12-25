Describe 'Capacity diagnosis' {
    BeforeEach {
        $end=[datetime]::UtcNow.Date
        $report=@{Hours=1;EndUtc=$end;Nodes=@([pscustomobject]@{Status='Online';Jobs=2;Limit=2})}
        $metrics=foreach ($name in 'CpuPercentage','QueueLength','AvailableMemory') {
            $points=foreach ($i in 1..60) {
                $v = if ($name -eq 'CpuPercentage') {if ($i -le 5) {90} else {20}} elseif ($name -eq 'QueueLength') {1} else {2GB}
                @{TimeStamp=$end.AddMinutes(-$i);Average=$v}
            }
            @{Name=$name;Points=$points}
        }
    }
    It 'requires consecutive matched minutes, even with adequate coverage' {
        $r=Get-SHIRCapacity $report $metrics
        $r.State | Should -Be SustainedPressure
        $r.AvailableSlots | Should -Be 0
        $r.Recommendations.Count | Should -Be 3
        $metrics[0].Points[2].Average=$null
        $r=Get-SHIRCapacity $report $metrics
        $r.Pressure[0].LongestQueuedPressureMinutes | Should -Be 2
        $r.State | Should -Be NoSustainedPressure
    }
    It 'withholds sizing when signals are suspect or unavailable' {
        $metrics[0].Points | ForEach-Object { $_.Average=50 }
        $report.Nodes[0].Jobs=$null
        $r=Get-SHIRCapacity $report $metrics
        $r.State | Should -Be Unknown
        $r.AvailableSlots | Should -BeNullOrEmpty
        (Get-SHIRCapacity $report @()).State | Should -Be Unknown
    }
    It 'distinguishes queued memory pressure from low memory alone' {
        $metrics[2].Points | ForEach-Object { $_.Average=512MB }
        $metrics[1].Points | ForEach-Object { $_.Average=0 }
        (Get-SHIRCapacity $report $metrics).State | Should -Be NoSustainedPressure
        $metrics[1].Points | ForEach-Object { $_.Average=1 }
        (Get-SHIRCapacity $report $metrics).Pressure[1].LongestQueuedPressureMinutes | Should -Be 60
    }
}
Describe 'Daily capacity and history integration' {
    It 'exports the measured window, pressure and trend sections together' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -eq 'Get-AzMetric') { return @{Data=@(@{Average=1;TimeStamp=$Arguments.StartTime})} }
            @{Nodes=@()}
        }
        $r=Invoke-SHIRDailyReport rg factory runtime -IncludeCapacityAnalysis -History @() -Context @{Subscription=@{Id='sub'}}
        $r.Capacity.State | Should -Be Unknown
        $r.Trends.Count | Should -Be 9
        Export-SHIRReport $r "$TestDrive/combined.html" Html
        $html=Get-Content "$TestDrive/combined.html" -Raw
        $html | Should -Match 'Daily comparisons'
        $html | Should -Match 'Queued pressure'
        $html | Should -Match 'before sizing'
    }
}
