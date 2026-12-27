Describe 'Collection, policy and replay use the same observations' {
    InModuleScope SHIRDoctor {
        BeforeEach {
            $context = @{Subscription=@{Id='demo'}}
            $options = @{
                Context=$context
                LookbackHours=1
                EndUtc=([datetimeoffset]'2026-01-02T00:00:00Z').UtcDateTime
            }
            $workers = @(foreach ($name in 'first','second') {
                [pscustomobject]@{NodeName=$name;Status='Online';Version='5';ConcurrentJobsRunning=1;ConcurrentJobsLimit=4}
            })
            $fixture = @{
                Roster=@{Name='ir';Nodes=$workers}
                Snapshot=@{Nodes=$workers}
                Power=@('PowerState/running')
            }
            Mock Invoke-SHIRRead {
                switch ($Command) {
                    Get-AzDataFactoryV2IntegrationRuntime { $fixture.Roster }
                    Get-AzDataFactoryV2IntegrationRuntimeMetric { $fixture.Snapshot }
                    Get-AzVM {
                        @{Name=$fixture.VMName;ResourceGroupName=$fixture.Group;Id=$fixture.VMId
                            Statuses=@(foreach ($state in $fixture.Power) { @{Code=$state} })
                            HardwareProfile=@{VmSize='Standard_D2'}}
                    }
                    Get-AzVMExtension { $fixture.Extensions }
                    Get-AzMetric {
                        foreach ($metric in $Arguments.MetricName) {
                            $data = @(foreach ($i in 0..59) {
                                $value = switch ($metric) {
                                    IntegrationRuntimeAvailableMemory { $fixture.Memory ?? 4GB }
                                    IntegrationRuntimeAvailableNodeNumber { 2 }
                                    'Percentage CPU' { 84.999 }
                                    'Available Memory Bytes' { 2GB }
                                    default { 2 + $i%2 }
                                }
                                @{TimeStamp=$Arguments.StartTime.AddMinutes($i);Average=$value;Total=1}
                            })
                            if ($fixture.Conflict -and $metric -eq 'IntegrationRuntimeCpuPercentage' -and
                                ($fixture.Conflict -eq 'All' -or $Arguments.MetricFilter -match 'NodeName')) {
                                $data += @{TimeStamp=$Arguments.StartTime;Average=90}
                            }
                            if ($fixture.InvalidNode -and $metric -eq 'IntegrationRuntimeAvailableNodeNumber') {
                                $data += @{TimeStamp=$Arguments.StartTime;Average=-1}
                            }
                            $label = if ($metric -eq $fixture.Relabel) { 'Different series' } else { $metric }
                            $block = [pscustomobject]@{Name=@{Value=$label};Data=$data}
                            if ($metric -eq 'Disk Read Bytes' -and $fixture.Retry) {
                                $retry = [pscustomobject]@{Name=$metric;Data=@(@{TimeStamp=$Arguments.StartTime;Total=$fixture.Retry})}
                                if ($fixture.Reverse) { $retry; $block } else { $block; $retry }
                            }
                            else { $block }
                        }
                    }
                    Get-AzDiagnosticSetting { return }
                    Get-AzMetricAlertRuleV2 { return }
                    default { throw 'Unexpected read' }
                }
            }
        }

        It 'keeps non-running evidence in either power state order and tolerates identical retries' {
            $fixture.Power = @('PowerState/running','PowerState/deallocated')
            foreach ($i in 1..2) {
                $r = Invoke-SHIRDailyReport rg factory ir @options -VMName host
                $r.VM.CollectionErrors.Code | Should -Contain ConflictingPower
                $r.Assessment.Health | Should -Be Critical
                Test-SHIRGate $r -AllowPartial | Should -BeFalse
                [array]::Reverse($fixture.Power)
            }
            $fixture.Power = @('PowerState/running','PowerState/Running')
            Test-SHIRGate (Invoke-SHIRDailyReport rg factory ir @options -VMName host) -StrictTelemetry | Should -BeTrue
        }

        It 'groups all I/O blocks before de-duplicating minutes' {
            foreach ($reverse in $false,$true) {
                $fixture.Reverse = $reverse
                $fixture.Retry = 1
                $r = Invoke-SHIRDailyReport rg factory ir @options -VMName host
                $r.VM.IO.'Disk Read Bytes'.Bytes | Should -Be 60
                Test-SHIRGate $r -StrictTelemetry | Should -BeTrue
                $fixture.Retry = 999
                $r = Invoke-SHIRDailyReport rg factory ir @options -VMName host
                $r.VM.IO.'Disk Read Bytes'.Samples | Should -Be 59
                $r.VM.IO.'Disk Read Bytes'.Bytes | Should -Be 59
                $r.Assessment.Missing | Should -Contain 'Disk Read Bytes'
                Test-SHIRGate $r -StrictTelemetry | Should -BeFalse
            }
        }

        It 'rejects explicitly mislabelled VM, runtime and node series' {
            $fixture.Relabel = 'Percentage CPU'
            $r = Invoke-SHIRDailyReport rg factory ir @options -VMName host -Policy @{thresholds=@{cpuWarningPercent=95}}
            $r.PolicyResults.State | Should -Be Unknown
            $r.VM.CPUSamples | Should -Be 0
            $r.CollectionErrors.Code | Should -Contain InvalidMetricIdentity
            Test-SHIRGate $r -AllowPartial | Should -BeFalse
            $fixture.Relabel = 'IntegrationRuntimeCpuPercentage'
            $r = Invoke-SHIRDailyReport rg factory ir @options -IncludeNodeWorkload -QueueWarning 1
            $r.Assessment.Summary[0].Samples | Should -Be 0
            $r.NodeWorkload[0].Metrics[0].Code | Should -Be InvalidMetricIdentity
            Test-SHIRGate $r -AllowPartial | Should -BeFalse
        }

        It 'rejects contradictory primary and independently mapped VMs without treating optional gaps as conflicts' {
            foreach ($mapping in @{VMName='host'},@{NodeVMMap=@{first='host'}}) {
                $fixture.VMName = 'HOST'
                $fixture.Group = 'RG'
                Test-SHIRGate (Invoke-SHIRDailyReport rg factory ir @options @mapping) -StrictTelemetry | Should -BeTrue
                foreach ($bad in @{VMName='other'},@{Group='other'},@{Relabel='Available Memory Bytes'},
                    @{Relabel='Percentage CPU'},@{Power=@('PowerState/stopped','PowerState/running')},@{Retry=999}) {
                    $key = @($bad.Keys)[0]
                    $original = $fixture[$key]
                    $fixture[$key] = $bad[$key]
                    $r = Invoke-SHIRDailyReport rg factory ir @options @mapping -QueueWarning 1
                    $r.Complete | Should -BeFalse
                    Test-SHIRGate $r -AllowPartial | Should -BeFalse
                    Test-SHIRGate ($r | ConvertTo-Json -Depth 16 | ConvertFrom-Json) -StrictTelemetry | Should -BeFalse
                    $fixture[$key] = $original
                }
            }
        }

        It 'cannot approve a conflicting minute as a declared gap on runtime or worker CPU' {
            foreach ($kind in 'All','Node') {
                $fixture.Conflict = $kind
                $r = Invoke-SHIRDailyReport rg factory ir @options -IncludeNodeWorkload -QueueWarning 1
                $r.NodeWorkload[0].Metrics[0].Conflicts | Should -Be 1
                $r.Assessment.Summary[0].Conflicts | Should -Be ([int]($fixture.Conflict -eq 'All'))
                Test-SHIRGate $r -AllowPartial | Should -BeFalse
            }
        }

        It 'distinguishes an empty roster from conflicting identities and unrelated runtime envelopes' {
            $policy = @{thresholds=@{minimumOnlineNodes=2}}
            $fixture.Roster = @{Nodes=@()}
            $r = Invoke-SHIRDailyReport rg factory ir @options -QueueWarning 1
            $r.CollectionErrors.Code | Should -Contain InvalidNodeIdentity
            $r.CollectionErrors.Metric | Should -Contain 'Job snapshot'
            Test-SHIRGate ($r | ConvertTo-Json -Depth 16 | ConvertFrom-Json) -AllowPartial | Should -BeFalse
            $fixture.Snapshot = @{Nodes=@()}
            $r = Invoke-SHIRDailyReport rg factory ir @options -Policy $policy
            $r.PolicyResults.State | Should -Be Breach
            $r.Components.OnlineNodes | Should -Be 0
            $fixture.Roster = @(@{Name='ir';Nodes=@($workers[0])},@{Name='other';Nodes=@($workers[1])})
            $r = Invoke-SHIRDailyReport rg factory ir @options -Policy $policy
            $r.PolicyResults.State | Should -Be Unknown
            Test-SHIRGate $r -AllowPartial | Should -BeFalse
            $fixture.Roster = @{Name='another';Nodes=$workers}
            { Get-SHIRNode rg factory ir -Context $context } | Should -Throw
            $fixture.Roster = @{Name='IR';Nodes=$workers}
            $fixture.Snapshot = @{IntegrationRuntimeName='other';Nodes=$workers}
            $r = Invoke-SHIRDailyReport rg factory ir @options
            $r.CollectionErrors.Code | Should -Contain InvalidNodeIdentity
            $r.Nodes[0].Jobs | Should -BeNullOrEmpty
        }

        It 'derives version findings, configuration and audit from the same scalar observations' {
            foreach ($case in @(
                @{Version='5'; State='Consistent'; Audit='Observed'}
                @{Version='6'; State='Drift'; Audit='Review'}
                @{Version=$null; State='Unknown'; Audit='Unknown'}
                @{Version='  '; State='Unknown'; Audit='Unknown'}
                @{Version="6$([char]0x200b)"; State='Unknown'; Audit='Unknown'}
                @{Version=@('6'); State='Unknown'; Audit='Unknown'}
            )) {
                $workers[0].Version = $case.Version
                (Test-SHIRConfiguration rg factory ir -Context $context).VersionState | Should -Be $case.State
                $r = Invoke-SHIRDailyReport rg factory ir @options -IncludeAudit
                ($r.Audit | Where-Object Check -EQ ConsistentVersions).State | Should -Be $case.Audit
                ($r.Findings.RuleId -contains 'SHIR006') | Should -Be ($case.State -eq 'Drift')
            }
        }

        It 'keeps proved version drift when another worker has no readable version' {
            $workers[0].Version = '6'
            $third = @{NodeName='third';Status='Online';Version='  ';ConcurrentJobsRunning=1;ConcurrentJobsLimit=4}
            $fixture.Roster.Nodes = $fixture.Snapshot.Nodes = $workers + $third
            (Test-SHIRConfiguration rg factory ir -Context $context).VersionState | Should -Be Drift
            $r = Invoke-SHIRDailyReport rg factory ir @options -IncludeAudit
            ($r.Audit | Where-Object Check -EQ ConsistentVersions).State | Should -Be Review
            ($r.Findings | Where-Object RuleId -EQ SHIR006).Evidence.Versions | Should -Be @('5','6')
            (Get-SHIRSupportedFinding $r).RuleId | Should -Contain SHIR006
            foreach ($node in $r.Nodes) { $node.Version = '5' }
            (Get-SHIRSupportedFinding $r).RuleId | Should -Not -Contain SHIR006
        }

        It 'reconciles extension rows in both orders before attributing a monitor agent' {
            $ctx = @{Subscription=@{Id=[guid]::NewGuid()}}
            $report = @{Target="$($ctx.Subscription.Id)/rg/f";VMName='vm';VMResourceGroup='rg'}
            $agent = @{ExtensionType='AzureMonitorWindowsAgent';ProvisioningState='Succeeded'}
            foreach ($case in @(
                @{Extra=@{ProvisioningState='succeeded'}; Guest='Succeeded'; Audit='Observed'}
                @{Extra=@{ProvisioningState='Failed'}; Guest='Unknown'; Audit='Unknown'}
                @{Extra=@{ProvisioningState='private'}; Guest='Unknown'; Audit='Unknown'}
                @{Extra=@{VMName='another'}; Guest='Unknown'; Audit='Unknown'}
                @{Extra=@{ResourceGroupName='another'}; Guest='Unknown'; Audit='Unknown'}
            )) {
                $other = $agent.Clone()
                foreach ($key in $case.Extra.Keys) { $other[$key] = $case.Extra[$key] }
                $fixture.Extensions = @($agent,$other)
                foreach ($i in 1..2) {
                    (Get-SHIRGuestHealth rg vm -Context $ctx).Agent | Should -BeExactly $case.Guest
                    (Get-SHIRAudit $report $ctx | Where-Object Check -EQ MonitorAgent).State | Should -Be $case.Audit
                    [array]::Reverse($fixture.Extensions)
                }
            }
            $fixture.Extensions = @(@{ExtensionType='AzureMonitorLinuxAgent';ProvisioningState='Failed'})
            (Get-SHIRGuestHealth rg vm -Context $ctx).Agent | Should -Be Failed
            (Get-SHIRAudit $report $ctx | Where-Object Check -EQ MonitorAgent).State | Should -Be Review
        }

        It 'matches VM identity before accepting either size or status and keeps conflicts in an isolated assessment' {
            $id = '/subscriptions/demo/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/host'
            foreach ($case in @(
                @{Name='HOST'; Group='RG'; Id=$id.ToUpperInvariant(); Pass=$true}
                @{Name='other'; Group='rg'; Id=$id; Pass=$false}
                @{Name='host'; Group='other'; Id=$id; Pass=$false}
                @{Name='host'; Group='rg'; Id=$id.Replace('/demo/', '/other/'); Pass=$false}
            )) {
                $fixture.VMName = $case.Name
                $fixture.Group = $case.Group
                $fixture.VMId = $case.Id
                $r = Invoke-SHIRDailyReport rg factory ir @options -QueueWarning 1 -IncludeAudit -VMName host
                $row = $r.Audit | Where-Object Check -EQ VMSize
                ($row.State -eq 'Observed') | Should -Be $case.Pass
                ($row.Detail -eq 'Standard_D2') | Should -Be $case.Pass
                ($r.VM.CollectionErrors.Code -contains 'InvalidVMIdentity') | Should -Be (!$case.Pass)
                Test-SHIRGate $r -AllowPartial | Should -Be $case.Pass
                Test-SHIRGate @{Assessment=$r.Assessment} -AllowPartial | Should -Be $case.Pass
            }
        }

        It 'retains rejected metric and job identities when a caller keeps only the assessment' {
            $end = $options.EndUtc
            $nodes = @(Get-SHIRNode rg factory ir $context)
            foreach ($kind in 'correct','metric','job','missing') {
                $fixture.Relabel = if ($kind -eq 'metric') { 'IntegrationRuntimeAvailableMemory' }
                $metrics = @(Get-SHIRMetric rg factory ir 1 $context $end)
                $nodes[0].JobError = if ($kind -eq 'job') { 'InvalidNodeIdentity' }
                if ($kind -eq 'missing') { $metrics[1].Points = @() }
                $a = Test-SHIRHealth -Metrics $metrics -Nodes $nodes -WindowStart $end.AddHours(-1) -WindowEnd $end -ExpectedSamples 57 -QueueWarning 1
                $a.Health | Should -Be Warning
                $json = @{Assessment=$a} | ConvertTo-Json -Depth 8
                foreach ($table in $true,$false) {
                    Test-SHIRGate ($json | ConvertFrom-Json -AsHashtable:$table) -AllowPartial | Should -Be ($kind -in 'correct','missing')
                }
            }
        }

        It 'distinguishes rejected identities without worker rows from an ordinary collection gap' {
            foreach ($roster in @{Name='other';Nodes=$workers}, @{Nodes=@($workers[0],$workers[0])}, @{Nodes=@()}, @{}) {
                $fixture.Roster = $roster
                $r = Invoke-SHIRHealthReport rg factory ir @options -QueueWarning 1
                $gap = !$roster.ContainsKey('Nodes')
                $r.Assessment.Health | Should -Be Warning
                Test-SHIRGate $r -AllowPartial | Should -Be $gap
                Test-SHIRGate @{Assessment=$r.Assessment} -AllowPartial | Should -Be $gap
            }
        }

        It 'requests the same complete minutes for direct VM, worker and runtime reads' {
            $end = $options.EndUtc
            $partial = $end.AddSeconds(30)
            $null = Get-SHIRMetric rg factory ir 1 $context $partial
            $null = Get-SHIRVMHealth rg vm 1 $context $partial
            $null = Get-SHIRNodeWorkload rg factory ir -Context $context -Nodes @(@{Name='a'}) -LookbackHours 1 -End $partial
            Should -Invoke Invoke-SHIRRead -Times 10 -Exactly -ParameterFilter {
                $Command -eq 'Get-AzMetric' -and $Arguments.StartTime -eq $end.AddHours(-1) -and $Arguments.EndTime -eq $end
            }
        }

        It 'rejects invalid warning levels before dispatching any read in either collector' {
            foreach ($bad in @{CPUWarning=101}, @{QueueWarning=0}, @{QueueWarning=100001}, @{VMCPUWarning=0}) {
                { Invoke-SHIRHealthReport rg factory ir @options @bad } | Should -Throw
                { Invoke-SHIRDailyReport rg factory ir @options @bad } | Should -Throw
                { Test-SHIRHealth @bad } | Should -Throw
            }
            Should -Invoke Invoke-SHIRRead -Times 0 -Exactly
        }

        It 'keeps legitimate counts while withholding an availability objective on invalid node telemetry' {
            $objective = @{NodeAvailability=100}
            $r = Invoke-SHIRDailyReport rg factory ir @options -Objectives $objective
            $r.Reliability[0].State | Should -Be Met
            $fixture.InvalidNode = $true
            $r = Invoke-SHIRDailyReport rg factory ir @options -Objectives $objective
            $r.Reliability[0].Good | Should -Be 60
            $r.Reliability[0].State | Should -Be Unknown
            $r.Reliability[0].BudgetLeft | Should -BeNullOrEmpty
            Test-SHIRGate $r -StrictTelemetry | Should -BeFalse
            { Assert-SHIRObjective @{"NodeAvail$([char]0x200b)ability"=100} } | Should -Throw
        }

        It 'rejects an out-of-domain reading at ingestion and during replay' {
            $fixture.Memory = 1e20
            $r = Invoke-SHIRDailyReport rg factory ir @options
            $row = $r.Assessment.Summary[1]
            $row.Invalid | Should -Be 60
            $row.Samples | Should -Be 0
            $row.Verified | Should -BeFalse
            Test-SHIRGate $r -StrictTelemetry | Should -BeFalse
        }

        It 'reconciles supplied memory and derived node readings on both JSON paths' {
            $r = Invoke-SHIRDailyReport rg factory ir @options -VMName host -NodeVMMap @{first='host'}
            $json = $r | ConvertTo-Json -Depth 16
            foreach ($asTable in $false,$true) {
                $day = $json | ConvertFrom-Json -AsHashtable:$asTable
                Test-SHIRGate $day -StrictTelemetry | Should -BeTrue
                foreach ($change in @(
                    { $day.VM.AvailableMemory.Samples = 61 }
                    { $day.NodeWorkload[0].VM.AvailableMemory.Samples = 59 }
                    { $day.VM.AvailableMemory.MinBytes = 3GB }
                    { $day.NodeWorkload[0].PeakCPU = 99 }
                    { $day.NodeWorkload[0].MinAvailableBytes = 1 }
                    { $day.NodeWorkload[0].JobSharePercent = 99 }
                )) {
                    $day = $json | ConvertFrom-Json -AsHashtable:$asTable
                    & $change
                    Test-SHIRGate $day -AllowPartial | Should -BeFalse -Because "$change"
                }
                $day.NodeWorkload[0].PeakCPU = 99
                $html = (ConvertTo-SHIRHtml $day Detailed Plain) -join ''
                $html | Should -Not -Match '<td>99</td>'
                $html | Should -Match '<td>50</td>'
            }
        }

        It 'preserves CPU precision, I/O and guest failure details in rendered JSON imports' {
            $r = Invoke-SHIRDailyReport rg factory ir @options -VMName host
            $r.Guest = @{Sources=@{Perf=1};QueryErrors=@{InsightsMetrics='CollectionFailed'};Counters=@()}
            $json = $r | ConvertTo-Json -Depth 16
            foreach ($asTable in $false,$true) {
                $day = $json | ConvertFrom-Json -AsHashtable:$asTable
                $html = (ConvertTo-SHIRHtml $day Detailed Plain) -join ''
                $html | Should -Match 'InsightsMetrics: CollectionFailed'
                $html | Should -Match 'Disk Read Bytes'
                $html | Should -Match '84\.999%'
                (ConvertTo-SHIRMarkdown $day) -join '' | Should -Match 'Disk Read Bytes = 60 bytes'
                (ConvertTo-SHIREmail -Report $day) -join '' | Should -Match '84\.999%'
            }
        }

        It 'uses the same minutes in health, bottleneck and deployment exports for split metric series' {
            $t = $options.EndUtc.AddMinutes(-5)
            foreach ($value in 20,90) {
                $metrics = @(
                    @{Name='QueueLength';Points=@(@{TimeStamp=$t;Average=2})}
                    @{Name='CpuPercentage';Points=@(@{TimeStamp=$t;Average=20})}
                    @{Name='CpuPercentage';Points=@(@{TimeStamp=$t;Average=$value})}
                )
                $r = @{EndUtc=$options.EndUtc;Hours=1;Assessment=(Test-SHIRHealth -Metrics $metrics)}
                $path = "$TestDrive/evidence-$value.json"
                Export-SHIREvidence $r $metrics $path -DeploymentUtc $t
                $data = Get-Content $path -Raw | ConvertFrom-Json
                $rows = @($data.Windows | Where-Object Metric -EQ CpuPercentage)
                $rows.Count | Should -Be 1
                $rows[0].AfterCount | Should -Be $r.Assessment.Summary[0].Samples
                $rows[0].AfterCount | Should -Be $data.Findings[0].Matched
                $rows[0].AfterCount | Should -Be ([int]($value -eq 20))
            }
        }
    }
}
