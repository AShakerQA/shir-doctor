Describe 'Per-node evidence' {
    BeforeEach {
        $nodes=@([pscustomobject]@{Name='a';Jobs=3},[pscustomobject]@{Name='b';Jobs=1})
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Arguments.MetricFilter -match "NodeName eq 'b'") { throw 'private' }
            @{Data=@(foreach ($i in 0..59) { @{TimeStamp=$Arguments.StartTime.AddMinutes($i);Average=1+$i} })}
        }
    }
    It 'isolates one failure from the other node' {
        $r=Get-SHIRNodeWorkload rg factory ir -Nodes $nodes -Context @{} -LookbackHours 1
        $r[0].JobSharePercent | Should -Be 75
        $r[0].Verified | Should -BeTrue
        $r[1].Verified | Should -BeFalse
        $r[1].Metrics[0].Code | Should -Be CollectionFailed
        {Get-SHIRNodeWorkload rg factory ir -Nodes $nodes -Context @{} -NodeVMMap @{unknown='vm'}} | Should -Throw
    }
    It 'reports missing mapped VM evidence without dropping the run' {
        Mock Get-SHIRNode -ModuleName SHIRDoctor { $nodes }
        Mock Get-SHIRVMHealth -ModuleName SHIRDoctor { @{Power=$null} }
        $r=Invoke-SHIRDailyReport rg adf ir -Context @{Subscription=@{Id='s'}} -NodeVMMap @{a='vm'}
        $r.NodeWorkload[0].VMName | Should -Be vm
        $r.Gaps | Should -Contain 'Mapped node VM'
        $r.Complete | Should -BeFalse
    }
}
