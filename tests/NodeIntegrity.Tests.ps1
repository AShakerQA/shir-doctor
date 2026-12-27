Describe 'Worker identity and evidence boundaries' {
    InModuleScope SHIRDoctor {
        BeforeAll {
            $options = @{
                Context = @{Subscription=@{Id='s'}}
                EndUtc = ([datetimeoffset]'2026-07-01T01:00:00Z').UtcDateTime
                LookbackHours = 1
            }
            $policy = @{thresholds=@{minimumOnlineNodes=2}}
            Mock Invoke-SHIRRead {
                if ($Command -eq 'Get-AzMetric') {
                    return @{Data=@(foreach ($i in 0..59) {
                        @{TimeStamp=$Arguments.StartTime.AddMinutes($i); Average=1+$i%2}
                    })}
                }
                if ($Command -like 'Get-AzDataFactoryV2IntegrationRuntime*') {
                    return @{Nodes=@(foreach ($name in 'worker','other') {
                        [pscustomobject]@{NodeName=$name; Status='Online'; ConcurrentJobsRunning=0; ConcurrentJobsLimit=3}
                    })}
                }
                throw 'Unexpected read'
            }
            $baseline = Invoke-SHIRDailyReport rg f ir @options -IncludeNodeWorkload -Policy $policy
            $json = $baseline | ConvertTo-Json -Depth 16
        }

        It 'accepts two genuine identities in either order and round trips their workloads' {
            Test-SHIRGate $baseline -StrictTelemetry | Should -BeTrue
            $baseline.PolicyResults.Observed | Should -Be 2
            $copy = $json | ConvertFrom-Json
            [array]::Reverse($copy.NodeWorkload)
            Test-SHIRGate $copy -StrictTelemetry | Should -BeTrue
        }

        It 'never grants redundancy for repeated, conflicting or missing identities' {
            foreach ($name in 'worker', 'WORKER', ' ', $null) {
                $copy = $json | ConvertFrom-Json -AsHashtable
                $copy.Nodes[1].Name = $name
                (Test-SHIRPolicy $copy $policy).State | Should -Be Unknown
                Test-SHIRGate $copy -AllowPartial | Should -BeFalse
            }
            Mock Invoke-SHIRRead {
                @{Nodes=@(@{NodeName='worker';Status='Online'},@{NodeName='WORKER';Status='Online'})}
            } -ParameterFilter { $Command -eq 'Get-AzDataFactoryV2IntegrationRuntime' }
            $r = Invoke-SHIRDailyReport rg f ir @options -Policy $policy -IncludeCapacityAnalysis
            $r.Gaps | Should -Contain Nodes
            $r.PolicyResults.State | Should -Be Unknown
            $r.Capacity.AvailableSlots | Should -BeNullOrEmpty
            Test-SHIRGate $r -StrictTelemetry | Should -BeFalse
            Mock Invoke-SHIRRead {
                @{Nodes=@(@{NodeName='worker';Status='Online'},@{NodeName='worker';Status='Offline'})}
            } -ParameterFilter { $Command -eq 'Get-AzDataFactoryV2IntegrationRuntime' }
            # Queue warning and -AllowPartial would ordinarily allow a missing inventory.
            $r = Invoke-SHIRDailyReport rg f ir @options -Policy $policy -QueueWarning 1
            $r.Gaps | Should -Contain Nodes
            $r.CollectionErrors.Code | Should -Contain InvalidNodeIdentity
            Test-SHIRGate $r -AllowPartial | Should -BeFalse
            Test-SHIRGate ($r | ConvertTo-Json -Depth 16 | ConvertFrom-Json) -AllowPartial | Should -BeFalse
            $health = Invoke-SHIRHealthReport rg f ir @options -QueueWarning 1
            Test-SHIRGate $health -AllowPartial | Should -BeFalse
        }

        It 'preserves inventory and withholds ambiguous job evidence' {
            Mock Invoke-SHIRRead {
                @{Nodes=@(foreach ($name in 'worker','WORKER','other') {
                    @{NodeName=$name;ConcurrentJobsLimit=3;ConcurrentJobsRunning=0}
                })}
            } -ParameterFilter { $Command -eq 'Get-AzDataFactoryV2IntegrationRuntimeMetric' }
            $r = Invoke-SHIRDailyReport rg f ir @options
            $r.Nodes.Count | Should -Be 2
            $r.Gaps | Should -Contain 'Job snapshot'
            Test-SHIRGate $r -StrictTelemetry | Should -BeFalse
        }

        It 'keeps independent observations when inventory fails with a configured map' {
            Mock Invoke-SHIRRead { throw 'inventory unavailable' } -ParameterFilter {
                $Command -eq 'Get-AzDataFactoryV2IntegrationRuntime'
            }
            $r = Invoke-SHIRDailyReport rg f ir @options -NodeVMMap @{worker='vm'} -IncludeCapacityAnalysis
            $r.Gaps | Should -Contain Nodes
            $r.Gaps | Should -Contain 'Node workload'
            $r.Requested.NodeWorkload | Should -BeTrue
            $r.NodeWorkload.Count | Should -Be 0
            $r.Assessment.Summary[0].Samples | Should -Be 60
            $r.Plan.Resilience | Should -Be Unknown
            $r.Capacity.OnlineNodes | Should -BeNullOrEmpty
            Test-SHIRGate $r | Should -BeFalse
            Should -Invoke Invoke-SHIRRead -Times 0 -Exactly -ParameterFilter { $Command -eq 'Get-AzVM' }
        }

        It 'distinguishes a missing response from a successful inventory without the mapped worker' {
            Mock Invoke-SHIRRead { @{} } -ParameterFilter { $Command -eq 'Get-AzDataFactoryV2IntegrationRuntime' }
            $r = Invoke-SHIRDailyReport rg f ir @options -NodeVMMap @{worker='vm'}
            $r.Gaps | Should -Contain 'Node workload'
            $r.CollectionErrors.Metric | Should -Contain Nodes
            Mock Invoke-SHIRRead { @{Nodes=@()} } -ParameterFilter { $Command -eq 'Get-AzDataFactoryV2IntegrationRuntime' }
            { Invoke-SHIRDailyReport rg f ir @options -NodeVMMap @{worker='vm'} } | Should -Throw '*Invalid node*'
        }

        It 'retains the distinction between zero online and an unknown inventory' {
            $r = $json | ConvertFrom-Json
            $r.Nodes | ForEach-Object { $_.Status='Offline' }
            (Get-SHIRPlan $r).Resilience | Should -Be NoOnlineNodes
            (Get-SHIRCapacity $r).OnlineNodes | Should -Be 0
        }

        It 'requires workloads to match workers and verified metric evidence one to one' {
            foreach ($change in @(
                { $row.Node='wrong' }
                { $row.VMName='vm'; $row.VM=$null }
                { $row.Node='OTHER' }
                { $row.Status='Offline' }
                { $row.Metrics=@() }
                { $row.Metrics[0].Name='AvailableMemory' }
                { $row.Metrics[0].Verified=$false }
                { $row.Metrics[0].Samples=56 }
                { $row.Metrics[0].Max=101 }
                { $row.Metrics[1].Min=0 }
            )) {
                $r = $json | ConvertFrom-Json -AsHashtable
                $row = $r.NodeWorkload[0]
                & $change
                Test-SHIRGate $r -StrictTelemetry | Should -BeFalse -Because "$change"
            }
        }

        It 'prevents a gap in an unrelated source from excusing missing core or optional evidence' {
            foreach ($change in @(
                { $r.Nodes=@(); $r.NodeWorkload=@(); $r.PolicyResults=@() }
                { $r.Assessment.Summary[0].Samples=56; $r.Assessment.Summary[0].Verified=$false }
                { $r.Assessment.Summary[0].Invalid=1; $r.Assessment.Summary[0].Verified=$false }
                { $r.Assessment.Summary[0].Verified=$false }
                { $r.Requested.Pipeline=$true }
                { $r.PolicyResults=@(@{Rule='minimumMemoryMB';Limit=100;Observed=$null;State='Unknown'}) }
                { $r.Requested.VM=$true }
                { $r.NodeWorkload[0].Verified=$false; $r.NodeWorkload[0].Metrics[0].Verified=$false }
                { $r.Nodes[0].Limit=$null }
            )) {
                $r = $json | ConvertFrom-Json -AsHashtable
                $r.Complete=$false
                $r.Gaps=@('Activity log')
                Test-SHIRGate $r -AllowPartial -StrictTelemetry | Should -BeTrue
                & $change
                Test-SHIRGate $r -AllowPartial | Should -BeFalse -Because "$change"
                Test-SHIRGate $r -AllowPartial -StrictTelemetry | Should -BeFalse -Because "$change"
            }
        }

        It 'permits declared partial evidence in warning mode while protecting strict telemetry' {
            Mock Invoke-SHIRRead { throw 'no memory' } -ParameterFilter {
                $Arguments.MetricName -eq 'IntegrationRuntimeAvailableMemory'
            }
            $r = Invoke-SHIRDailyReport rg f ir @options -QueueWarning 1
            $r.Assessment.Health | Should -Be Warning
            $r.Gaps | Should -Contain AvailableMemory
            Test-SHIRGate $r -AllowPartial | Should -BeTrue
            Test-SHIRGate $r -AllowPartial -StrictTelemetry | Should -BeFalse
            $r.Assessment.Missing=@()
            Test-SHIRGate $r -AllowPartial -StrictTelemetry | Should -BeFalse
        }

        It 'keeps a conservative gate and distinguishes a mixed minute from zero observed nodes' {
            Mock Invoke-SHIRRead {
                @{Data=@(foreach ($i in 0..59) {
                    @{TimeStamp=$Arguments.StartTime.AddMinutes($i); Average=$(if ($i -eq 15) {0.5} else {1})}
                })}
            } -ParameterFilter { $Arguments.MetricName -eq 'IntegrationRuntimeAvailableNodeNumber' }
            $r = Invoke-SHIRDailyReport rg f ir @options
            $r.Assessment.Health | Should -Be Critical
            $r.Assessment.Critical | Should -Not -Contain 'No available nodes observed'
            $r.Assessment.Critical[0] | Should -Match 'Mixed'
            $r.Availability.MixedMinutes | Should -Be 1
            $r.Availability.ZeroMinutes | Should -Be 0
            Test-SHIRGate $r | Should -BeFalse
        }
    }
}
