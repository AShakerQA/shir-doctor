Describe 'Evidence rules' {
    It 'distinguishes single-host observations from aggregate claims' {
        $r=@{Nodes=@([pscustomobject]@{Status='Online';Version='5'});VM=@{PeakCPU=19};Gaps=@('Memory')
            Assessment=@{Summary=@([pscustomobject]@{Name='CpuPercentage';Min=50;Max=50;Samples=1440},[pscustomobject]@{Name='AvailableMemory';Invalid=1440})}}
        $f=@(Get-SHIRFinding $r)
        $f.RuleId -join ',' | Should -Be 'SHIR001,SHIR003,SHIR002,SHIR004,DATA001'
        $f.RootCauseConfirmed | Should -Not -Contain $true
        $r.Nodes+=[pscustomobject]@{Status='Online';Version='6'}
        $ids=(Get-SHIRFinding $r).RuleId
        $ids | Should -Not -Contain SHIR003
        $ids | Should -Contain SHIR006
    }
    It 'preserves guest, availability, queue and factory evidence' {
        $r=@{Assessment=@{Critical=@('Offline');Warnings=@('Memory below 1 MB','Disk/C: below 2 MB')}
            GuestViolations=@(@{Signal='Memory'},@{Signal='Disk/C:'});Capacity=@{State='SustainedPressure'};Pipeline=@{FactoryFailures=2;SuccessPercent=90}
            Trends=@(@{Name='WeightedBytesPerSecond';State='Regression'})}
        (Get-SHIRFinding $r).RuleId -join ',' | Should -Be 'SHIR005,VM001,VM002,ADF001,ADF002,OPS001'
        (Get-SHIRFinding $r -FailurePercent 15).RuleId | Should -Not -Contain ADF001
    }
}
