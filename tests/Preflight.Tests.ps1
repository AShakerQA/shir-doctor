Describe 'Monitoring preflight' {
    BeforeEach {
        $ctx=@{Subscription=@{Id=[guid]::NewGuid()}}
        Mock Get-Module -ModuleName SHIRDoctor { @{Version='1.0'} } -ParameterFilter { $ListAvailable -and $Name -like 'Az.*' }
    }
    It 'rejects subscription drift before reading resources' {
        { Test-SHIRPrerequisite rg adf ir -Context $ctx -SubscriptionId other } | Should -Throw '*subscription*'
    }
    It 'distinguishes an idle factory from denied workspace queries' {
        Mock Invoke-SHIRDailyReport -ModuleName SHIRDoctor {
            @{Pipeline=@{FactoryRuns=0};Guest=@{Sources=@{Perf='QueryFailed';InsightsMetrics='NoData'};QueryErrors=@{Perf='AccessDenied'}}}
        }
        $p=Test-SHIRPrerequisite rg adf ir -Context $ctx -VMName vm -IncludePipeline -WorkspaceId ([guid]::NewGuid())
        $p.Readiness | Should -Be Partial
        $p.Checks.Result | Should -Contain AccessDenied
        $p.Checks.Result | Should -Contain NoRecentRun
        $p.Checks.Result | Should -Contain NoData
    }
    It 'checks the latest activity independently of the sample cap' {
        Mock Invoke-SHIRDailyReport -ModuleName SHIRDoctor { @{Pipeline=@{FactoryRuns=3;Incomplete=$true;RunsNotSelected=2}} }
        (Test-SHIRPrerequisite rg adf ir -Context $ctx -IncludePipeline).Readiness | Should -Be Ready
    }
    It 'retains safe errors when authentication to a resource fails' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { throw 'private' }
        $p=Test-SHIRPrerequisite rg adf ir -Context $ctx -IncludePipeline
        $p.Checks.Result | Should -Contain CollectionFailed
        $p.Checks.Result | Should -Contain QueryFailed
        $p | ConvertTo-Json -Depth 8 | Should -Not -Match private
    }
}
