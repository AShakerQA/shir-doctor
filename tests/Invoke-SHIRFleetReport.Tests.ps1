Describe 'Invoke-SHIRFleetReport' {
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
