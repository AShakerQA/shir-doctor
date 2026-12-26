Describe 'Daily operating brief' {
    InModuleScope SHIRDoctor {
        BeforeAll {
            function New-BriefDay([int]$Age) {
                $end = ([datetimeoffset]'2026-01-03T00:00:00Z').UtcDateTime.AddDays(-$Age)
                $rows = foreach ($name in 'CpuPercentage','AvailableMemory','AvailableNodeNumber','QueueLength','AverageTaskPickupDelay') {
                    @{Name=$name; Min=1; Max=4; Mean=2; Samples=1440; Invalid=0; Verified=$true; Definition='minute-v1'}
                }
                $day = @{
                    Schema=2; ModuleVersion='2.32.1'; Hours=24; StartUtc=$end.AddDays(-1); EndUtc=$end
                    Runtime='ir'; Target='s/rg/f'; Complete=$true; Gaps=@()
                    ComparisonProfile='[85,85,10,0,0,"rg","","",["a:3","b:3"]]'
                    Requested=@{VM=$false; Pipeline=$false; Guest=$false; Capacity=$false; History=$false}
                    Nodes=@(
                        @{Name='a';Version='1';Limit=3;Jobs=0;Status='Online'}
                        @{Name='b';Version='1';Limit=3;Jobs=0;Status='Online'}
                    )
                    VM=$null; Pipeline=$null; Guest=$null
                    Assessment=@{Health='Healthy';Summary=@($rows);Critical=@();Warnings=@();Missing=@();Cautions=@()}
                    Findings=@()
                }
                $day
            }
        }
        BeforeEach {
            $now = New-BriefDay 0
            $old = New-BriefDay 1
        }

        It 'preserves the ordered top three review items and separates caution from missing evidence' {
            $now.Assessment.Cautions = @('Constant runtime CPU. Compare with VM telemetry.')
            (Get-SHIRBrief $now @($old)).Confidence | Should -Be Caution
            $now.Complete = $false
            $now.Gaps = @('Pipeline')
            $now.Assessment.Critical = @('Offline node')
            $now.Assessment.Warnings = @('Queue threshold reached')
            $brief = Get-SHIRBrief $now @($old)
            $brief.Confidence | Should -Be Incomplete
            $brief.Comparison | Should -Be Unavailable
            $brief.Priorities.Count | Should -Be 3
            $brief.Priorities[0].Level | Should -Be Critical
            $brief.Priorities.Title | Should -Be @(Get-SHIRReviewItem $now $now.Gaps | Select-Object -First 3 -ExpandProperty Title)
        }

        It 'classifies verified rule IDs and shows only significant measured changes after a JSON round trip' {
            $now.Assessment.Health = 'Warning'
            $now.Assessment.Warnings = @('Degraded node')
            $now.Nodes[1].Status = 'Limited'
            $now.Assessment.Summary[0].Max = 9
            $now.Assessment.Summary[3].Max = 5.25
            $old.Nodes[1].Version = '2'
            $now.Findings = @(Get-SHIRFinding $now)
            $old.Findings = @(Get-SHIRFinding $old)
            $old.Findings[0].Title = 'private-canary'
            $old = $old | ConvertTo-Json -Depth 16 | ConvertFrom-Json
            $brief = Get-SHIRBrief $now @($old)
            $brief.Comparison | Should -Be Comparable
            $brief.New | Should -Be @('SHIR004')
            $brief.Recurring | Should -BeNullOrEmpty
            $brief.Resolved | Should -Be @('SHIR006')
            $brief.Changes | Should -Be @('Runtime peak CPU +5 pp', 'Peak queue +1.25', 'Online nodes -1')
            ($brief | ConvertTo-Json -Depth 8) | Should -Not -Match 'private-canary'
            $old.Nodes[0].Version = $null
            $old.Findings = @()
            (Get-SHIRBrief $now @($old)).Resolved | Should -BeNullOrEmpty
        }

        It 'keeps the online count change visible without calling loss of the last online node a resolution' {
            foreach ($day in $now, $old) {
                $day.Assessment.Health = 'Warning'
                $day.Assessment.Warnings = @('Degraded node')
                $day.Nodes[0].Status = 'Limited'
            }
            $now.Nodes[1].Status = 'Limited'
            $old.Findings = @(Get-SHIRFinding $old)
            $old.Findings.RuleId | Should -Contain SHIR004
            $brief = Get-SHIRBrief $now @($old)
            $brief.Changes | Should -Be @('Online nodes -1')
            $brief.Resolved | Should -BeNullOrEmpty
            $now.Nodes[1].Status = 'Online'
            $now.Findings = @(Get-SHIRFinding $now)
            $old.Nodes[1].Status = 'Limited'
            $old.Findings = @()
            (Get-SHIRBrief $now @($old)).New | Should -BeNullOrEmpty
        }

        It 'accepts a measured pressure change but rejects unsupported or incompatible pressure states' {
            foreach ($day in $now, $old) {
                $day.Requested.Capacity = $true
                $day.Assessment.Summary[1].Min = 512MB
                $day.Assessment.Summary[1].Max = 2GB
                $day.Assessment.Summary[1].Mean = 1GB
                $day.Capacity = @{
                    State='NoSustainedPressure'; OnlineNodes=2; AvailableSlots=6
                    Recommendations=@(); SustainedMinutes=5; Pressure=@(
                        @{Metric='CpuPercentage'; MatchedMinutes=1440; LongestQueuedPressureMinutes=0}
                        @{Metric='AvailableMemory'; MatchedMinutes=1440; LongestQueuedPressureMinutes=4}
                    )
                }
            }
            $old.Capacity.State = 'SustainedPressure'
            $old.Capacity.Pressure[1].LongestQueuedPressureMinutes = 5
            $old.Findings = @(Get-SHIRFinding $old)
            (Get-SHIRBrief $now @($old)).Resolved | Should -Be @('SHIR005')
            $json = $old | ConvertTo-Json -Depth 16
            foreach ($mutate in @(
                { $c.Pressure = @(); $c.Remove('SustainedMinutes') }
                { $c.Pressure = @() }
                { $c.SustainedMinutes = 0 }
                { $c.SustainedMinutes = 4 }
                { $c.Pressure[0].Metric = 'AvailableMemory' }
                { $c.Pressure[0].MatchedMinutes = 1367 }
                { $c.Pressure[0].MatchedMinutes = 1441 }
                { $c.Pressure[0].MatchedMinutes = 1400 }
                { $c.Pressure[0].LongestQueuedPressureMinutes = 1 }
                { $c.Pressure[1].LongestQueuedPressureMinutes = '5' }
                { $c.Pressure[1].LongestQueuedPressureMinutes = 4 }
                { $c.Pressure[1].LongestQueuedPressureMinutes = 1441 }
            )) {
                $old = $json | ConvertFrom-Json -AsHashtable
                $c = $old.Capacity
                & $mutate
                $brief = Get-SHIRBrief $now @($old)
                $brief.Comparison | Should -Be Unavailable -Because "$mutate"
                $brief.Resolved | Should -BeNullOrEmpty
            }
            $old = $json | ConvertFrom-Json -AsHashtable
            $now.Capacity.Pressure[1].LongestQueuedPressureMinutes = 5
            (Get-SHIRBrief $now @($old)).Comparison | Should -Be Unavailable
        }

        It 'checks both factory outcomes and the cap on inspected activities' {
            foreach ($day in $now, $old) {
                $day.Requested.Pipeline = $true
                $day.Pipeline = @{
                    WindowBasis='LastUpdated'; FactoryRuns=10; FactoryFailures=1; FactorySucceeded=9; SuccessPercent=90
                    RunsSelected=10; RunsInspected=10; RunsNotSelected=0; RunsFailedToInspect=0
                    Copies=@(); Incomplete=$false
                }
            }
            $old.Pipeline.FactorySucceeded = 8
            $old.Pipeline.FactoryFailures = 2
            $old.Pipeline.SuccessPercent = 80
            $now.Findings = @(Get-SHIRFinding $now)
            $old.Findings = @(Get-SHIRFinding $old)
            $old.Findings += $old.Findings[0]
            $brief = Get-SHIRBrief $now @($old)
            $brief.Recurring | Should -Be @('ADF001')
            $brief.Changes | Should -Be @('Factory failures -1')
            $now.Pipeline.FactoryFailures = 0
            $now.Pipeline.FactorySucceeded = 0
            $now.Pipeline.SuccessPercent = $null
            $now.Findings = @()
            $idle = Get-SHIRBrief $now @($old)
            $idle.Comparison | Should -Be Comparable
            $idle.Resolved | Should -BeNullOrEmpty
            $old.Pipeline.SuccessPercent = 100
            (Get-SHIRBrief $now @($old)).Comparison | Should -Be Unavailable
            $old.Pipeline.Remove('FactorySucceeded')
            (Get-SHIRBrief $now @($old)).Comparison | Should -Be Unavailable
            $old.Pipeline.Incomplete = $true
            (Get-SHIRBrief $now @($old)).Comparison | Should -Be Unavailable
        }

        It 'checks mapped hosts and guest violations against complete measured counters' {
            foreach ($day in $now, $old) {
                $day.Requested.VM = $true
                $day.Requested.Guest = $true
                $day.ComparisonProfile = '[85,85,10,512,4096,"rg","vm","C:",["a:3","b:3"]]'
                $day.VMName = 'vm'
                $day.VMResourceGroup = 'rg'
                $day.VM = @{Power='PowerState/running'; PeakCPU=50; CPUSamples=1440; IO=@{}}
                foreach ($metric in 'Disk Read Bytes','Disk Write Bytes','Network In Total','Network Out Total') {
                    $day.VM.IO[$metric] = @{Bytes=1;Samples=1440}
                }
                $day.Guest = @{
                    Sources=@{Perf='Available';InsightsMetrics='NoData'}; QueryErrors=@{}
                    StartUtc=$day.StartUtc; EndUtc=$day.EndUtc
                    Counters=@(
                        @{Source='Perf';Signal='Memory';MinimumMB=512;Samples=1440;Sufficient=$true;Latest=$day.EndUtc.AddMinutes(-1)}
                        @{Source='Perf';Signal='Disk';Volume='C:';MinimumMB=4096;Samples=1440;Sufficient=$true;Latest=$day.EndUtc.AddMinutes(-1)}
                    )
                }
            }
            $old.VM.PeakCPU = 35
            $old.Guest.Counters[0].MinimumMB = 511
            $old.Guest.Counters[1].MinimumMB = 4095
            $old.Assessment.Health = 'Warning'
            $old.GuestViolations = @(@{Signal='Memory'},@{Signal='Disk/C:'})
            $old.Findings = @(Get-SHIRFinding $old)
            $brief = Get-SHIRBrief $now @($old)
            $brief.Resolved | Should -Be @('VM001','VM002')
            $brief.Changes | Should -Be @('VM peak CPU +15 pp')
            $old.VMName = 'different'
            (Get-SHIRBrief $now @($old)).Comparison | Should -Be Unavailable
            $old.VMName = 'vm'
            $old.Guest.Counters[0].MinimumMB = 512
            (Get-SHIRBrief $now @($old)).Comparison | Should -Be Unavailable
            $old.Guest.Counters = @()
            (Get-SHIRBrief $now @($old)).Comparison | Should -Be Unavailable
        }

        It 'never classifies stale, duplicate, unverified or incompatible observations as resolved' {
            foreach ($mutate in @(
                { $old.Hours = 1 }
                { $old.EndUtc = $old.EndUtc.AddMinutes(-1) }
                { $old.EndUtc = 'invalid' }
                { $old.Runtime = 'other' }
                { $old.Target = 'other' }
                { $old.Nodes[0].Name = 'changed' }
                { $old.Nodes = @($old.Nodes[0]) }
                { $old.ComparisonProfile = $null }
                { $old.ComparisonProfile += [char]0x200b }
                { $old.Requested.Pipeline = $true }
                { $old.Complete = $false }
                { $old.Gaps = @('incomplete') }
                { $old.Assessment.Cautions = @('flat') }
                { $old.Assessment.Summary[0].Verified = $false }
                { $old.Assessment.Summary[3].Max = '7' }
                { $old.Findings = $null }
                { $old.Findings = @(@{RuleId='SHIR004'}) }
                { $old.Findings = @(@{RuleId="SHIR004$([char]0x200b)"}) }
            )) {
                $old = New-BriefDay 1
                & $mutate
                $brief = Get-SHIRBrief $now @($old)
                $brief.Comparison | Should -Be Unavailable -Because "$mutate"
                ($brief.New + $brief.Resolved + $brief.Recurring + $brief.Changes).Count | Should -Be 0
            }
            $old = New-BriefDay 1
            (Get-SHIRBrief $now @($old,$old)).Comparison | Should -Be Unavailable
            (Get-SHIRBrief $now @()).Comparison | Should -Be Unavailable
        }

        It 'uses a stable numeric format and omits tiny differences and unmeasured values' {
            $current = @{RuntimeCPU=15;VMCPU=10.25;Queue=4.1;Failures=0}
            $previous = @{RuntimeCPU=11;VMCPU=20.75;Queue=4;Failures=1}
            @(Get-SHIRBriefChange $current $previous) | Should -Be @('VM peak CPU -10.5 pp','Factory failures -1')
        }
    }

    It 'adds a brief to the real daily collector and compares the exact adjacent stored snapshot' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -eq 'Get-AzMetric') {
                return @{Data = @(foreach ($i in 1..1440) {
                    [pscustomobject]@{TimeStamp=$Arguments.EndTime.AddMinutes(-$i); Average=1+($i % 2)}
                })}
            }
            @{Nodes=@([pscustomobject]@{NodeName='worker';Status='Online';Version='1';ConcurrentJobsRunning=0;ConcurrentJobsLimit=3})}
        }
        $target = @{ResourceGroupName='rg';DataFactoryName='factory';IntegrationRuntimeName='ir';Context=@{Subscription=@{Id='s'}}}
        $end = [datetime]::UtcNow.Date
        $yesterday = Invoke-SHIRDailyReport @target -EndUtc $end.AddDays(-1) -IncludeCapacityAnalysis
        $yesterday.Brief.Comparison | Should -Be Unavailable
        $null = Save-SHIRHistory $yesterday $TestDrive
        $prior = @(Import-SHIRHistory $TestDrive -EndUtc $end)
        $today = Invoke-SHIRDailyReport @target -EndUtc $end -History $prior -IncludeCapacityAnalysis
        $today.Brief.Confidence | Should -Be Complete
        $today.Brief.Comparison | Should -Be Comparable
        $today.Brief.Recurring | Should -Contain SHIR004
        $today.Brief.Priorities.Title | Should -Contain 'One online node'
    }
}
