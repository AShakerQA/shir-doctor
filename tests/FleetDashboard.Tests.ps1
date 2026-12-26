Describe 'Optional daily fleet' {
    InModuleScope SHIRDoctor {
        It 'validates the whole request and never accepts subscription or context overrides' {
            $target=@{group='rg';factory='f';runtime='ir'}
            { Assert-SHIRFleetTarget @($target) 'RG/f/IR' } | Should -Throw '*Duplicate*'
            { Assert-SHIRFleetTarget @($target) 'x' } | Should -Not -Throw
            { Assert-SHIRFleetTarget @(@{group='g';runtime='ir'}) 'x' } | Should -Throw '*names*'
            $target.subscription='hidden'
            { Assert-SHIRFleetTarget @($target) 'x' } | Should -Throw '*field*'
            { Assert-SHIRFleetTarget (1..10) 'x' } | Should -Throw '*nine*'
        }
        It 'isolates a failed runtime and passes the same cutoff without nested fanout' {
            $r=@{Target='s/g/f';Runtime='ir';Hours=24;EndUtc=[datetime]::UtcNow.Date;Requested=@{Pipeline=$true};Complete=$true}
            Mock Invoke-SHIRDailyReport {
                if ($IntegrationRuntimeName -eq 'bad') { throw 'private details' }
                @{Complete=$true;Pipeline=@{FactoryRuns=3}}
            }
            $rows=Get-SHIRFleetDashboard $r @(@{group='g';factory='f';runtime='bad'},@{group='g';factory='f';runtime='good'}) @{Subscription=@{Id='s'}} 50 85 85 10
            $rows.Status | Should -Be @('Collected','ReadFailed','Collected')
            $rows[2].Runs | Should -Be 3
            ($rows | ConvertTo-Json) | Should -Not -Match 'private details'
            Should -Invoke Invoke-SHIRDailyReport -Times 2 -Exactly -ParameterFilter { $EndUtc -eq [datetime]::UtcNow.Date -and $MaxRuns -eq 50 -and $IncludePipeline -and !$FleetTargets }
        }
    }
}
