Describe 'Daily report' {
    BeforeEach {
        $params=@{ResourceGroupName='rg';DataFactoryName='adf';IntegrationRuntimeName='ir';Context=@{Subscription=@{Id=[guid]::NewGuid()}}}
        Mock Invoke-SHIRHealthReport -ModuleName SHIRDoctor {
            [pscustomobject]@{EndUtc=$EndUtc;Hours=$LookbackHours;Assessment=@{Health='Healthy';Missing=@();Warnings=@();Critical=@();Cautions=@()}}
        }
    }
    It 'matches end times and preserves module metadata' {
        Mock Get-SHIRPipelinePerformance -ModuleName SHIRDoctor { @{WindowEnd=$End;Incomplete=$false} }
        Mock Get-SHIRGuestHealth -ModuleName SHIRDoctor { @{EndUtc=$End;Counters=@([pscustomobject]@{Signal='Memory';Sufficient=$true},[pscustomobject]@{Signal='Disk';Sufficient=$true})} }
        $r=Invoke-SHIRDailyReport @params -VMName vm -IncludeGuestMetrics -WorkspaceId ([guid]::NewGuid()) -IncludePipeline
        $r.Guest.EndUtc | Should -Be $r.Pipeline.WindowEnd
        $r.EndUtc.Second | Should -Be 0
        $r.ModuleVersion | Should -Be (Get-Module SHIRDoctor).Version.ToString()
        $r.Complete | Should -BeTrue
    }
    It 'keeps health when unrelated sources fail' {
        Mock Get-SHIRPipelinePerformance -ModuleName SHIRDoctor { throw 'secret' }
        Mock Get-SHIRGuestHealth -ModuleName SHIRDoctor { throw 'private' }
        $r=Invoke-SHIRDailyReport @params -VMName vm -IncludeGuestMetrics -WorkspaceId ([guid]::NewGuid()) -IncludePipeline
        $r.Gaps.Count | Should -Be 2
        $r.Assessment.Health | Should -Be Healthy
        Test-SHIRGate $r | Should -BeFalse
        Test-SHIRGate $r -AllowPartial | Should -BeTrue
    }
    It 'flags sparse evidence without failing unrequested signals' {
        Mock Get-SHIRPipelinePerformance -ModuleName SHIRDoctor { @{Incomplete=$true} }
        Mock Get-SHIRGuestHealth -ModuleName SHIRDoctor { @{Counters=@()} }
        (Invoke-SHIRDailyReport @params).Complete | Should -BeTrue
        (Invoke-SHIRDailyReport @params -IncludePipeline -IncludeGuestMetrics -VMName vm -WorkspaceId ([guid]::NewGuid())).Gaps.Count | Should -Be 3
        {Invoke-SHIRDailyReport @params -IncludeVM} | Should -Throw
        {Invoke-SHIRDailyReport @params -VMName vm -IncludeGuestMetrics} | Should -Throw
    }
}
