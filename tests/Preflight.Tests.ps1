Describe 'Monitoring preflight' {
    BeforeEach {
        $ctx=@{Subscription=@{Id=[guid]::NewGuid()}}
        Mock Get-Module -ModuleName SHIRDoctor { @{Version='1.0'} } -ParameterFilter { $ListAvailable -and $Name -like 'Az.*' }
    }
    It 'rejects subscription drift before reading resources' {
        { Test-SHIRPrerequisite rg adf ir -Context $ctx -SubscriptionId other } | Should -Throw '*subscription*'
    }
    It 'offers guidance only for missing modules used by selected checks' {
        Mock Get-Module -ModuleName SHIRDoctor {} -ParameterFilter {
            $ListAvailable -and $Name[0] -in 'Az.Monitor', 'Az.Compute', 'Az.OperationalInsights'
        }
        Mock Invoke-SHIRDailyReport -ModuleName SHIRDoctor { @{Nodes=@()} }
        $basic = Test-SHIRPrerequisite rg adf ir -Context $ctx
        $basic.Readiness | Should -Be Partial
        $basic.Dependencies.Name | Should -Be @('Az.Accounts','Az.Monitor','Az.DataFactory')
        @($basic.Dependencies | Where-Object { $_.Available -and $_.Guidance }).Count | Should -Be 0
        ($basic.Dependencies | Where-Object { !$_.Available }).Guidance | Should -Match 'Install Az.Monitor'
        $guest = Test-SHIRPrerequisite rg adf ir -Context $ctx -VMName vm -WorkspaceId ([guid]::NewGuid())
        $missing = $guest.Dependencies | Where-Object { !$_.Available }
        $missing.Name | Should -Be @('Az.Monitor','Az.Compute','Az.OperationalInsights')
        foreach ($dependency in $missing) {
            $dependency.Guidance | Should -BeLike "Install $($dependency.Name) from your approved source*"
        }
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

Describe 'Azure command diagnostics' {
    InModuleScope SHIRDoctor {
        It 'distinguishes a missing context command from private authentication errors' {
            function Get-AzContext { throw [System.Management.Automation.CommandNotFoundException]::new('sensitive') }
            { Invoke-SHIRDailyReport rg adf ir } | Should -Throw '*Install Az.Accounts*'
            { Test-SHIRPrerequisite rg adf ir } | Should -Throw '*Install Az.Accounts*'
            function Get-AzContext { throw 'sensitive' }
            { Get-SHIRInventory rg } | Should -Throw 'Unable to read the Azure context. Check Az.Accounts and sign in.'
        }

        It 'returns the current Azure session' {
            function Get-AzContext { @{Subscription=@{Id='demo'}} }
            (Get-SHIRAzContext).Subscription.Id | Should -Be demo
        }
    }

    It 'checks mapped VM errors even without a primary VM and distinguishes denied reads' {
        $power = @{Metric='Power'; Code='MissingCommand'}
        $report = @{
            Requested = @{VM=$false; Guest=$false; NodeWorkload=$true}
            Gaps = @('Mapped node VM')
            NodeWorkload = @(
                @{Node='a'; VMName=$null; VM=$null}
                @{Node='b'; VMName='vm-b'; VM=@{CollectionErrors=@($power)}}
            )
        }
        $advice = (Get-SHIRFinding $report).Recommendation
        $advice | Should -Match 'Az\.Compute'
        $advice | Should -Not -Match 'Az\.OperationalInsights'
        $power.Code = 'AccessDenied'
        (Get-SHIRFinding $report).Recommendation | Should -Not -Match 'Install|Azure command unavailable'
    }

    It 'recommends monitoring modules for node metrics without requiring VM modules' {
        $report = @{
            Requested = @{VM=$false; Guest=$false; NodeWorkload=$true}
            Gaps = @('Node workload')
            NodeWorkload = @(
                @{Node='a'; VMName=$null; Metrics=@(@{Code='AccessDenied'})}
                @{Node='b'; VMName=$null; Metrics=@(@{Code='MissingCommand'})}
            )
        }
        $advice = (Get-SHIRFinding $report).Recommendation
        $advice | Should -Match 'Az\.Monitor'
        $advice | Should -Not -Match 'Az\.Compute'
    }

    It 'guides reporting users on missing commands without guessing at access failures' {
        $report = @{
            Requested = @{VM=$true; Guest=$false}
            Gaps = @('Power')
            CollectionErrors = @(@{Metric='Power'; Code='MissingCommand'})
        }
        $advice = (Get-SHIRFinding $report).Recommendation
        $advice | Should -Match 'Az.Compute'
        $advice | Should -Not -Match 'Az.OperationalInsights'
        $report.CollectionErrors[0].Code = 'AccessDenied'
        (Get-SHIRFinding $report).Recommendation | Should -Not -Match 'Install'
        $report.Requested.Guest = $true
        $report.Guest = @{QueryErrors=@{Perf='MissingCommand'}}
        $report.Findings = @(Get-SHIRFinding $report)
        $report.Findings.Recommendation | Should -Match 'Az.OperationalInsights'
        Export-SHIRReport $report "$TestDrive/hint.html" Email
        Get-Content "$TestDrive/hint.html" -Raw | Should -Match 'Az.OperationalInsights'
    }
}
