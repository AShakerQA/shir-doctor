Describe 'Online worker evidence across reports' {
    InModuleScope SHIRDoctor {
        BeforeEach {
            $ctx = @{Subscription=@{Id='s'}}
            $options = @{
                Context=$ctx; LookbackHours=1; IncludeCapacityAnalysis=$true; IncludeAudit=$true
                EndUtc=[datetime]::new(2026,1,15,1,0,0,[DateTimeKind]::Utc)
                Policy=@{thresholds=@{minimumOnlineNodes=2}}
            }
            $workers = @(foreach ($name in 'a','b') {
                @{NodeName=$name; Status='Online'; ConcurrentJobsRunning=4; ConcurrentJobsLimit=8}
            })
            Mock Invoke-SHIRRead {
                switch ($Command) {
                    Get-AzDataFactoryV2IntegrationRuntime { @{Nodes=$workers} }
                    Get-AzDataFactoryV2IntegrationRuntimeMetric { @{Nodes=$workers} }
                    Get-AzMetric {
                        @{Data=@(foreach ($i in 0..59) {
                            @{TimeStamp=$Arguments.StartTime.AddMinutes($i); Average=1+$i%2}
                        })}
                    }
                }
            }
        }

        It 'withholds an exact count and single-worker finding when one of two statuses is missing' {
            $workers[1].Status = $null
            $r = Invoke-SHIRDailyReport rg f ir @options -FleetTargets @(@{group='rg';factory='f';runtime='other'})
            $r.Gaps | Should -Contain 'Node status'
            $r.PolicyResults.State | Should -Be Unknown
            $r.Components.OnlineNodes | Should -BeNullOrEmpty
            $r.Capacity.OnlineNodes | Should -BeNullOrEmpty
            $r.Capacity.AvailableSlots | Should -BeNullOrEmpty
            $r.Plan.Resilience | Should -Be Unknown
            $r.Fleet.Count | Should -Be 2
            foreach ($row in $r.Fleet) { $row.Online | Should -BeNullOrEmpty }
            ($r.Audit | Where-Object Check -EQ Redundancy).State | Should -Be Unknown
            (Test-SHIRConfiguration rg f ir -Context $ctx).Redundancy | Should -Be Unknown
            (Test-SHIRConfiguration rg f ir -Context $ctx -MinimumOnline 3).Redundancy | Should -Be BelowTarget
            (Test-SHIRConfiguration rg f ir -Context $ctx -MinimumOnline 1).Redundancy | Should -Be MeetsTarget
            $r.Findings.RuleId | Should -Not -Contain SHIR004
            Test-SHIRGate $r -StrictTelemetry | Should -BeFalse
            $json = $r | ConvertTo-Json -Depth 16
            foreach ($asTable in $true,$false) {
                $copy = $json | ConvertFrom-Json -AsHashtable:$asTable
                [array]::Reverse($copy.Nodes)
                (Get-SHIRFinding $copy).RuleId | Should -Not -Contain SHIR004
                (Get-SHIRFleetRow $copy ir).Online | Should -BeNullOrEmpty
                (ConvertTo-SHIRRedactedSummary $copy Json | ConvertFrom-Json).OnlineNodes | Should -BeNullOrEmpty
                (ConvertTo-SHIRHtml $copy Detailed Plain) -join '' | Should -Not -Match 'One online node'
            }
        }

        It 'distinguishes an unknown singleton, an empty inventory and a failed read' {
            $workers = @($workers[0])
            $workers[0].Status = '  '
            (Test-SHIRConfiguration rg f ir -Context $ctx -MinimumOnline 1).Redundancy | Should -Be Unknown
            (Test-SHIRConfiguration rg f ir -Context $ctx).Redundancy | Should -Be BelowTarget
            $workers = @()
            (Test-SHIRConfiguration rg f ir -Context $ctx).Redundancy | Should -Be BelowTarget
            $r = Invoke-SHIRDailyReport rg f ir @options
            $r.Components.OnlineNodes | Should -Be 0
            (ConvertTo-SHIRRedactedSummary $r Json | ConvertFrom-Json).OnlineNodes | Should -Be 0
            $r.PolicyResults.State | Should -Be Breach
            $workers = $null
            (Test-SHIRConfiguration rg f ir -Context $ctx).Redundancy | Should -Be Unknown
            $r = Invoke-SHIRDailyReport rg f ir @options
            $r.Components.OnlineNodes | Should -BeNullOrEmpty
            (ConvertTo-SHIRRedactedSummary $r Json | ConvertFrom-Json).OnlineNodes | Should -BeNullOrEmpty
            $r.PolicyResults.State | Should -Be Unknown
        }

        It 'preserves a confirmed empty roster across configuration and audit when jobs contradict it' {
            Mock Invoke-SHIRRead { @{Nodes=@()} } -ParameterFilter {
                $Command -eq 'Get-AzDataFactoryV2IntegrationRuntime'
            }
            $r = Invoke-SHIRDailyReport rg f ir @options
            $r.CollectionErrors.Code | Should -Contain InvalidNodeIdentity
            $r.PolicyResults.State | Should -Be Breach
            $r.Components.OnlineNodes | Should -Be 0
            ($r.Audit | Where-Object Check -EQ Redundancy).State | Should -Be Review
            (Test-SHIRConfiguration rg f ir -Context $ctx).Redundancy | Should -Be BelowTarget
            Test-SHIRGate $r -AllowPartial | Should -BeFalse
        }

        It 'requires both reads to match all supplied target identities' {
            $status = @{Name='IR';ResourceGroupName='RG';DataFactoryName='F';Nodes=$workers}
            $jobs = $status.Clone()
            Mock Invoke-SHIRRead { $status } -ParameterFilter { $Command -eq 'Get-AzDataFactoryV2IntegrationRuntime' }
            Mock Invoke-SHIRRead { $jobs } -ParameterFilter { $Command -eq 'Get-AzDataFactoryV2IntegrationRuntimeMetric' }
            Test-SHIRGate (Invoke-SHIRDailyReport rg f ir @options) -StrictTelemetry | Should -BeTrue
            $jobs.ResourceGroupName = 'other'
            $r = Invoke-SHIRDailyReport rg f ir @options
            $r.CollectionErrors.Code | Should -Contain InvalidNodeIdentity
            $r.Components.OnlineNodes | Should -Be 2
            $r.Nodes[0].Jobs | Should -BeNullOrEmpty
            Test-SHIRGate $r -AllowPartial | Should -BeFalse
            $status.DataFactoryName = 'other'
            $r = Invoke-SHIRDailyReport rg f ir @options
            $r.Components.OnlineNodes | Should -BeNullOrEmpty
            (Test-SHIRConfiguration rg f ir -Context $ctx).Redundancy | Should -Be Unknown
            Test-SHIRGate $r -AllowPartial | Should -BeFalse
        }

        It 'derives both sides of a saved workload share from the same indexed roster' {
            $r = Invoke-SHIRDailyReport rg f ir @options -IncludeNodeWorkload
            Test-SHIRGate $r -StrictTelemetry | Should -BeTrue
            $json = $r | ConvertTo-Json -Depth 16
            foreach ($asTable in $true,$false) {
                $copy = $json | ConvertFrom-Json -AsHashtable:$asTable
                $copy.NodeWorkload[0].Jobs = 40
                [array]::Reverse($copy.Nodes)
                $html = (ConvertTo-SHIRHtml $copy Detailed Plain) -replace '>\s+<','><'
                $html | Should -Not -Match '<td>500</td>'
                $html | Should -Match '<td>a</td><td>&mdash;</td><td>50</td><td>2</td><td>[^<]*</td><td>False</td>'
                Test-SHIRGate $copy -AllowPartial | Should -BeFalse
            }
        }

        It 'recognises confirmed redundancy and an actual single online worker' {
            $r = Invoke-SHIRDailyReport rg f ir @options
            (Test-SHIRConfiguration rg f ir -Context $ctx).Redundancy | Should -Be MeetsTarget
            $r.Components.OnlineNodes | Should -Be 2
            $r.PolicyResults.State | Should -Be Pass
            Test-SHIRGate $r -StrictTelemetry | Should -BeTrue
            $workers[1].Status = 'Offline'
            $r = Invoke-SHIRDailyReport rg f ir @options
            (Test-SHIRConfiguration rg f ir -Context $ctx).Redundancy | Should -Be BelowTarget
            $r.Components.OnlineNodes | Should -Be 1
            $r.Findings.RuleId | Should -Contain SHIR004
            $r.PolicyResults.State | Should -Be Breach
            Test-SHIRGate $r -AllowPartial | Should -BeFalse
        }

        It 'keeps status but withholds headroom when a job belongs to a worker absent from the status read' {
            $jobRows = @($workers[1], @{NodeName='A';ConcurrentJobsRunning=4;ConcurrentJobsLimit=8})
            Mock Invoke-SHIRRead { @{Nodes=$jobRows} } -ParameterFilter {
                $Command -eq 'Get-AzDataFactoryV2IntegrationRuntimeMetric'
            }
            $r = Invoke-SHIRDailyReport rg f ir @options
            $r.Plan.SlotsAfterLargestLoss | Should -Be 0
            Test-SHIRGate $r -StrictTelemetry | Should -BeTrue

            $jobRows += @{NodeName='c';ConcurrentJobsRunning=1;ConcurrentJobsLimit=8}
            $r = Invoke-SHIRDailyReport rg f ir @options
            $r.Nodes.Count | Should -Be 2
            $r.Components.OnlineNodes | Should -Be 2
            $r.PolicyResults.State | Should -Be Pass
            $r.Complete | Should -BeFalse
            $r.Gaps | Should -Contain 'Job snapshot'
            $r.CollectionErrors.Code | Should -Contain InvalidNodeIdentity
            $r.Capacity.AvailableSlots | Should -BeNullOrEmpty
            $r.Plan.Resilience | Should -Be Unknown
            $r.Plan.SlotsAfterLargestLoss | Should -BeNullOrEmpty
            Test-SHIRGate $r -StrictTelemetry | Should -BeFalse
            Test-SHIRGate ($r | ConvertTo-Json -Depth 16 | ConvertFrom-Json) -AllowPartial | Should -BeFalse
        }

        It 'subtracts every current job after the largest online loss and keeps instant free slots separate' {
            $workers += @{NodeName='c';Status='Online';ConcurrentJobsRunning=1;ConcurrentJobsLimit=8}
            $r = Invoke-SHIRDailyReport rg f ir @options
            $r.Plan.SlotsAfterLargestLoss | Should -Be 7
            $r.Plan.Resilience | Should -Be SlotsCoverCurrentJobs
            foreach ($status in 'Limited','Offline') {
                $workers[2].Status = $status
                $r = Invoke-SHIRDailyReport rg f ir @options
                $r.Capacity.AvailableSlots | Should -Be 8
                $r.Plan.Resilience | Should -Be SlotDeficit
                $r.Plan.SlotsAfterLargestLoss | Should -Be -1
                $json = $r | ConvertTo-Json -Depth 16
                foreach ($asTable in $true,$false) {
                    $copy = $json | ConvertFrom-Json -AsHashtable:$asTable
                    [array]::Reverse($copy.Nodes)
                    $copy.Nodes[0].Limit = 32
                    (Get-SHIRPlan $copy).SlotsAfterLargestLoss | Should -Be -1
                    $copy.Nodes[0].Jobs = $null
                    (Get-SHIRPlan $copy).Resilience | Should -Be Unknown
                    (Get-SHIRPlan $copy).SlotsAfterLargestLoss | Should -BeNullOrEmpty
                    (Get-SHIRCapacity $copy).AvailableSlots | Should -Be 8
                }
            }
        }
    }
}
