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

Describe 'Metric alert enablement and routing' {
    InModuleScope SHIRDoctor {
        BeforeEach {
            $ctx = @{Subscription=@{Id='s'}}
            $report = @{Target='s/rg/f'}
            $alert = @{
                Enabled=$true
                Scopes=@('unrelated','/subscriptions/s/resourceGroups/RG/providers/Microsoft.DataFactory/factories/f')
                Criteria=@{MetricName='IntegrationRuntimeQueueLength'}
                Actions=@(@{ActionGroupId='private-group'})
            }
            Mock Invoke-SHIRRead {
                if ($Command -eq 'Get-AzMetricAlertRuleV2') { $alert }
            }
        }

        It 'requires a boolean true for both discovery and audit' {
            (Test-SHIRConfiguration rg f ir -Context $ctx).AlertRules.QueueLength | Should -Be Candidate
            foreach ($disabled in $false, 'false', 'true', 1, @($true), $null) {
                $alert.Enabled = $disabled
                (Test-SHIRConfiguration rg f ir -Context $ctx).AlertRules.QueueLength | Should -Be NoDirectMatch
                $row = Get-SHIRAudit $report $ctx | Where-Object Check -EQ 'Alert/QueueLength'
                $row.State | Should -Be Review
                $row.Detail | Should -Be '0 with action group / 0 candidates'
            }
        }

        It 'matches scalar metric names ordinally and counts each rule once across criteria' {
            foreach ($invalid in "IntegrationRuntimeQ$([char]0x200b)ueueLength", @('IntegrationRuntimeQueueLength')) {
                $alert.Criteria = @(@{MetricName='unrelated'}, @{MetricName=$invalid})
                (Test-SHIRConfiguration rg f ir -Context $ctx).AlertRules.QueueLength | Should -Be NoDirectMatch
                $row = Get-SHIRAudit $report $ctx | Where-Object Check -EQ 'Alert/QueueLength'
                $row.State | Should -Be Review
                $row.Detail | Should -Be '0 with action group / 0 candidates'
            }
            $alert.Criteria = @(@{MetricName='unrelated'}, @{MetricName='integrationruntimequeuelength'})
            (Test-SHIRConfiguration rg f ir -Context $ctx).AlertRules.QueueLength | Should -Be Candidate
            $alert.Criteria += @{MetricName='IntegrationRuntimeQueueLength'}
            $row = Get-SHIRAudit $report $ctx | Where-Object Check -EQ 'Alert/QueueLength'
            $row.Detail | Should -Be '1 with action group / 1 candidates'
        }

        It 'keeps valid group references across action shapes and counts each rule once' {
            $alert.Actions = @(@{ActionGroupId=' '},@{ActionGroupId='private-group'},@{ActionGroupId='second'})
            foreach ($form in 'Actions','Action','ActionGroupId') {
                $row = Get-SHIRAudit $report $ctx | Where-Object Check -EQ 'Alert/QueueLength'
                $row.State | Should -Be Observed
                $row.Detail | Should -Be '1 with action group / 1 candidates'
                $alert.Remove($form)
                if ($form -eq 'Actions') { $alert.Action = @{ActionGroupId='private-group'} }
                if ($form -eq 'Action') { $alert.ActionGroupId = 'private-group' }
            }
        }

        It 'does not report a candidate as routed when all its references are unusable' {
            foreach ($invalid in $null, '', '  ', "$([char]0x200b)", [char]::ConvertFromUtf32(0xe0001), $true, @('private-group'), @{}) {
                $alert.Actions = @(@{ActionGroupId=$invalid},@{ActionGroupId=' '})
                $row = Get-SHIRAudit $report $ctx | Where-Object Check -EQ 'Alert/QueueLength'
                $row.State | Should -Be Review
                $row.Detail | Should -Be '0 with action group / 1 candidates'
            }
        }
    }
}
