Describe 'Next UTC window' {
    InModuleScope SHIRDoctor {
        It 'uses contiguous daily windows and bounds the CPU estimate' {
            $days=foreach ($age in 0..7) {
                @{EndUtc=[datetime]::UtcNow.Date.AddDays(-$age)
                    VM=@{PeakCPU=100-$age;CPUSamples=1440}
                    Assessment=@{Summary=@([pscustomobject]@{Name='QueueLength';Verified=$true;Samples=1400;Max=8-$age})}
                    Pipeline=@{CopiesWithBytes=1;SuccessfulCopies=1;SuccessfulCopyBytes=2GB;Incomplete=$false}}
            }
            $r=Get-SHIROutlook $days[0] $days[1..7] 85 10
            $r[0].Next | Should -Be 100
            $r[0].State | Should -Be Review
            $r[1].Next | Should -Be 9
            $r[2].Next | Should -Be 2
            $days[3].VM.PeakCPU=20
            $days[1].Pipeline.Incomplete=$true
            $r=Get-SHIROutlook $days[0] $days[1..7] 85 10
            $r[0].Low | Should -BeLessThan $r[0].High
            $r[2].State | Should -Be InsufficientEvidence
            (Get-SHIROutlook $days[0] @() 85 10)[0].Next | Should -BeNullOrEmpty
        }
    }
}
