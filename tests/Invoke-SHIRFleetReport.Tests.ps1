Describe 'Invoke-SHIRFleetReport' {
    It 'passes a target-specific VM CPU threshold to the health report' {
        $target = @{Environment='Test';Context=@{Subscription=@{Id='sub'}};SubscriptionId='sub';ResourceGroupName='rg';DataFactoryName='factory';IntegrationRuntimeName='ir';VMCPUWarning=92}
        Mock Invoke-SHIRHealthReport -ModuleName SHIRDoctor { @{Assessment=@{Health='Healthy'}} }
        (Invoke-SHIRFleetReport $target).Health | Should -Be Healthy
        Should -Invoke Invoke-SHIRHealthReport -ModuleName SHIRDoctor -ParameterFilter { $VMCPUWarning -eq 92 } -Times 1 -Exactly
    }
    It 'fails before collection for mismatched targets and isolates failed reads' {
        $t = @{Environment='Prod';Context=@{Subscription=@{Id='sub'}};SubscriptionId='sub';ResourceGroupName='rg';DataFactoryName='factory';IntegrationRuntimeName='ir'}
        Mock Invoke-SHIRHealthReport -ModuleName SHIRDoctor { throw 'private' }
        (Invoke-SHIRFleetReport $t).Health | Should -Be Unknown
        $t.SubscriptionId='wrong'
        { Invoke-SHIRFleetReport $t } | Should -Throw '*mismatch*'
        { Invoke-SHIRFleetReport @{} } | Should -Throw '*Missing*'
        Should -Invoke Invoke-SHIRHealthReport -ModuleName SHIRDoctor -Times 1 -Exactly
    }
}
