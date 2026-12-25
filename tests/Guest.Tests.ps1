Describe 'Optional guest evidence' {
    BeforeEach { $ctx=@{Subscription=@{Id=[guid]::NewGuid()}} }
    It 'only probes the agent without a workspace' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { @{ExtensionType='AzureMonitorWindowsAgent';ProvisioningState='Succeeded'} }
        $g=Get-SHIRGuestHealth rg vm -Context $ctx
        $g.Agent | Should -Be Succeeded
        $g.Sources.Perf | Should -Be NotRequested
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -Times 1 -Exactly
    }
    It 'keeps sparse evidence and distinguishes missing tables' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -eq 'Get-AzVMExtension') {throw 'denied'}
            if ($Arguments.Query -like 'Perf*') {return @{Error='private'}}
            @{Results=@(@{Signal='Disk';Volume='C:';MinimumMB=0;Samples=50})}
        }
        $g=Get-SHIRGuestHealth rg vm -Context $ctx -WorkspaceId ([guid]::NewGuid())
        $g.Agent | Should -Be Unknown
        $g.Sources.Perf | Should -Be QueryFailed
        $g.Counters[0].MinimumMB | Should -Be 0
        $g.Counters[0].Sufficient | Should -BeFalse
        $g | ConvertTo-Json -Depth 6 | Should -Not -Match private
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -Times 2 -Exactly -ParameterFilter { $Arguments.Query -like '*_ResourceId*resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/vm*' }
    }
    It 'distinguishes no observations from query failures and rejects unsafe names' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { @{Results=@()} }
        (Get-SHIRGuestHealth rg vm -Context $ctx -WorkspaceId ([guid]::NewGuid())).Sources.Perf | Should -Be NoData
        {Get-SHIRGuestHealth rg "bad'vm" -Context $ctx} | Should -Throw
    }
}
