Describe 'Monitoring evidence' {
    BeforeEach {
        $ctx=@{Subscription=@{Id='s'}}
        $r=@{Target='s/rg/f';VMName='vm';VMResourceGroup='other';Requested=@{Guest=$true};Components=@{Guest='Observed'}
            Nodes=@([pscustomobject]@{Status='Online';Version='1'})}
    }
    It 'counts direct alert candidates and ignores unrelated rules and endpoint-only links' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            switch ($Command) {
                Get-AzDiagnosticSetting { @{Log=@{Enabled=$true}} }
                Get-AzMetricAlertRuleV2 {
                    foreach ($scope in '/subscriptions/s/resourceGroups/rg/providers/Microsoft.DataFactory/factories/f','unrelated') {
                        @{Enabled=$true;Scopes=@($scope);Criteria=@{MetricName='IntegrationRuntimeQueueLength'};Actions=@{ActionGroupId='hidden'}}
                    }
                }
                Get-AzVM { @{HardwareProfile=@{VmSize='demo'}} }
                Get-AzVMExtension { @{ExtensionType='AzureMonitorWindowsAgent';ProvisioningState='Succeeded'} }
                Get-AzDataCollectionRuleAssociation { [pscustomobject]@{DataCollectionRuleId='hidden'};[pscustomobject]@{DataCollectionEndpointId='hidden'} }
            }
        }
        $rows=Get-SHIRAudit $r $ctx
        ($rows | Where-Object Check -EQ CollectionRules).Detail | Should -Be 1
        ($rows | Where-Object Check -EQ 'Alert/QueueLength').Detail | Should -Be '1 with action group / 1 candidates'
        ($rows | Where-Object Check -EQ Redundancy).State | Should -Be Review
        ($rows | Where-Object Check -EQ MonitorAgent).State | Should -Be Observed
        ($rows | ConvertTo-Json) | Should -Not -Match hidden
    }
    It 'isolates read failures without leaking exception text' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { throw 'private' }
        $rows=Get-SHIRAudit $r $ctx
        @($rows | Where-Object State -EQ Unknown).Count | Should -Be 5
        ($rows | ConvertTo-Json) | Should -Not -Match private
        { Get-SHIRAudit $r @{} } | Should -Throw '*subscription*'
        $daily=Invoke-SHIRDailyReport rg f ir -IncludeAudit -Context $ctx
        $daily.Audit.Check | Should -Contain Alerts
        Export-SHIRReport $daily "$TestDrive/a.html" Html
        Get-Content "$TestDrive/a.html" -Raw | Should -Match 'Monitoring audit'
    }
}
