Describe 'Historical scope' {
    BeforeEach {
        $days = 0..30 | ForEach-Object {
            [pscustomobject]@{Target='s/g/f';Runtime='ir';EndUtc=[datetime]::UtcNow.Date.AddDays(-$_);Hours=24
                VMName='vm';VMResourceGroup='group';VM=@{CPUSamples=1400;AverageCPU=10}
                Pipeline=@{WindowBasis='LastUpdated';Incomplete=$false;WeightedBytesPerSecond=100;FactoryFailures=0;P95CopySeconds=2}
                Assessment=@{Summary=@();Missing=@()}}
        }
    }
    It 'treats lower throughput and increased CPU as regressions' {
        $days[0].Pipeline.WeightedBytesPerSecond=75
        $days[0].VM.AverageCPU=12
        $r=Get-SHIRTrend $days[0] $days -Days 30
        $r.State -join ',' | Should -Be 'Regression,Stable,ZeroBaseline,Regression'
        $r[0].Days | Should -Be 30
    }
    It 'keeps unmatched and partial windows out' {
        $days[2].VMName='different'
        $days[3].Pipeline.Incomplete=$true
        $days[5].EndUtc=$days[5].EndUtc.AddMinutes(2)
        (Get-SHIRTrend $days[0] $days)[0].Days | Should -Be 5
        (Get-SHIRTrend $days[0] $days)[3].Days | Should -Be 5
    }
    It 'never mutates history or merges across factories' {
        $days[1].Target='other'
        (Get-SHIRTrend $days[0] $days)[0].State | Should -Be Unknown
        $days[0].Assessment.Summary.Count | Should -Be 0
    }
}
