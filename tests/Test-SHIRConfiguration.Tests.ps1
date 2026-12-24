Describe 'Test-SHIRConfiguration' {
    It 'ignores disabled rules and flags version drift' {
        Mock Get-SHIRNode -ModuleName SHIRDoctor { [pscustomobject]@{Status='Online';Version='4'} }
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -eq 'Get-AzDiagnosticSetting') { @{Log=@([pscustomobject]@{Enabled=$true})} }
            else {
                foreach ($name in 'QueueLength','CpuPercentage') {
                    @{Enabled=($name -eq 'QueueLength');Scopes=@('/subscriptions/sub/resourceGroups/rg/providers/Microsoft.DataFactory/factories/adf');Criteria=@(@{MetricName="IntegrationRuntime$name"})}
                }
            }
        }
        $audit = Test-SHIRConfiguration rg adf ir -ExpectedVersion 5 -Context @{Subscription=@{Id='sub'}}
        $audit.VersionState | Should -Be Drift
        $audit.Redundancy | Should -Be BelowTarget
        $audit.AlertRules.QueueLength | Should -Be Candidate
        $audit.AlertRules.CpuPercentage | Should -Be NoDirectMatch
        $audit.DiagnosticLogs | Should -Be Enabled
    }
    It 'preserves denied reads' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { throw 'denied' }
        $audit = Test-SHIRConfiguration rg adf ir -Context @{}
        $audit.AlertRules.Status | Should -Be Unknown
        $audit.DiagnosticLogs | Should -Be Unknown
        $audit.Redundancy | Should -Be Unknown
    }
}
