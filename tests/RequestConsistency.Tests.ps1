Describe 'Request, collection, gate and rendering agree' {
    InModuleScope SHIRDoctor {
        BeforeEach {
            $context = @{ Subscription = @{ Id = 'sub' } }
            $target = @{
                Environment = 'env'
                Context = $context
                SubscriptionId = 'sub'
                ResourceGroupName = 'rg'
                DataFactoryName = 'factory'
                IntegrationRuntimeName = 'ir'
            }
            $state = @{ CPU = 84.999; Records = @() }
            Mock Get-SHIRAzContext { throw 'Ambient context used' }
            Mock Invoke-SHIRRead {
                switch ($Command) {
                    Get-AzDataFactoryV2IntegrationRuntime { @{Nodes = @(@{NodeName='node'; Status='Online'; Version='5'})} }
                    Get-AzDataFactoryV2IntegrationRuntimeMetric { @{Nodes = @(@{NodeName='node'; ConcurrentJobsRunning=1; ConcurrentJobsLimit=8})} }
                    Get-AzActivityLog {
                        if ($state.DenyVM -and $Arguments.ResourceId -like '*Microsoft.Compute*') { throw 'denied' }
                        $state.Records
                    }
                    Get-AzVM {
                        @{Name=$Arguments.Name; ResourceGroupName=$Arguments.ResourceGroupName; Statuses=@(@{Code='PowerState/running'})}
                    }
                    Get-AzMetric {
                        foreach ($metric in $Arguments.MetricName) {
                            $data = @(foreach ($i in 0..59) {
                                $value = switch ($metric) {
                                    'Percentage CPU' { if ($Arguments.ResourceId -like '*/resourceGroups/compute/*') { 40 } else { 10 } }
                                    IntegrationRuntimeCpuPercentage { $state.CPU - $i%2 }
                                    IntegrationRuntimeAvailableMemory { 2GB }
                                    'Available Memory Bytes' { 2GB }
                                    default { 1 }
                                }
                                @{TimeStamp=$Arguments.StartTime.AddMinutes($i); Average=$value; Total=1}
                            })
                            [pscustomobject]@{Name=$metric; Data=$data}
                        }
                    }
                    default { throw 'Unexpected read' }
                }
            }
        }

        It 'keeps the same explicit VM, group and threshold in maps with either key comparer' {
            $inputMap = $target + @{vmname='worker'; vmresourcegroup='compute'; vmcpuwarning=35}
            $json = $inputMap | ConvertTo-Json -Depth 6 | ConvertFrom-Json -AsHashtable
            foreach ($item in $inputMap, $json) {
                $result = Invoke-SHIRFleetReport -Targets $item -LookbackHours 1
                $result.Health | Should -Be Warning
                $result.Report.VM.PeakCPU | Should -Be 40
                Test-SHIRGate $result.Report -StrictTelemetry -FailOn Warning | Should -BeFalse
                Test-SHIRGate $result.Report -StrictTelemetry | Should -BeTrue
            }
            Should -Invoke Invoke-SHIRRead -Times 2 -Exactly -ParameterFilter {
                $Command -eq 'Get-AzVM' -and $Arguments.Name -eq 'worker' -and $Arguments.ResourceGroupName -eq 'compute'
            }
            Should -Invoke Get-SHIRAzContext -Times 0 -Exactly
        }

        It 'rejects unknown, duplicate, empty or malformed fields before dispatching even the first target' {
            foreach ($bad in @(
                @{"VMCPUWarning$([char]0x200b)"=35}, @{VMNam='x'}, @{VMName=''}, @{VMResourceGroup='g'},
                @{VMName=$null}, @{VMCPUWarning=35.5}, @{VMCPUWarning=$true}, @{VMName=@('x')}
            )) {
                { Invoke-SHIRFleetReport -Targets @($target, ($target + $bad)) } | Should -Throw
            }
            $duplicate = $target | ConvertTo-Json -Depth 6 | ConvertFrom-Json -AsHashtable
            $duplicate.Add('context', $context)
            { Invoke-SHIRFleetReport -Targets $duplicate } | Should -Throw '*duplicate*'
            $target.Context = @{Subscription=@{Id="sub$([char]0x200b)"}}
            { Invoke-SHIRFleetReport -Targets $target } | Should -Throw '*mismatch*'
            Should -Invoke Invoke-SHIRRead -Times 0 -Exactly
        }

        It 'distinguishes empty, usable and unreadable log responses and keeps verified rows' {
            $end = [datetime]::new(2026,1,8,0,0,0,[DateTimeKind]::Utc)
            $valid = @{EventTimestamp=$end.AddMinutes(-1); OperationName='ok'}
            $invalid = @{EventTimestamp='private invalid value'}
            foreach ($case in @(
                @{Rows=@(); Count=0; State='Available'}
                @{Rows=@($valid); Count=1; State='Available'}
                @{Rows=@(@{}); Count=0; State='Missing'}
                @{Rows=@($invalid); Count=0; State='Missing'}
                @{Rows=@($invalid,@{},$valid); Count=1; State='Partial'}
            )) {
                $state.Records = $case.Rows
                $day = Invoke-SHIRDailyReport rg factory ir -Context $context -LookbackHours 1 -EndUtc $end -IncludeActivityLog
                ($day.Coverage | Where-Object Signal -EQ ActivityLog).State | Should -Be $case.State
                @($day.Timeline.Events | Where-Object Source -EQ ActivityLog).Count | Should -Be $case.Count
                Test-SHIRGate $day -StrictTelemetry | Should -Be ($case.State -eq 'Available')
                if ($case.State -ne 'Available') {
                    $day.Timeline.Errors | Should -Be @('ActivityLog/InvalidTime')
                    $day.Gaps | Should -Contain 'Activity log'
                    $day.Gaps = @()
                    $day.Complete = $true
                    Test-SHIRGate $day -StrictTelemetry | Should -BeFalse
                }
            }
            $state.Records = @()
            $state.DenyVM = $true
            $day = Invoke-SHIRDailyReport rg factory ir -Context $context -VMName vm -LookbackHours 1 -EndUtc $end -IncludeActivityLog
            ($day.Coverage | Where-Object Signal -EQ ActivityLog).State | Should -Be Partial
        }

        It 'preserves the side of the threshold in host tables and both copy views' {
            $t = [datetime]::new(2026,1,8,0,0,0,[DateTimeKind]::Utc)
            $copy = @{RunId='run'; Pipeline='p'; Activity='a'; Status='Succeeded'; StartUtc=$t; EndUtc=$t.AddMinutes(1)}
            foreach ($case in @(
                @{ CPU=84.999; Memory=1023.999; Health='Healthy' }
                @{ CPU=85; Memory=1024; Health='Warning' }
            )) {
                $state.CPU = $case.CPU
                $day = Invoke-SHIRDailyReport rg factory ir -Context $context -LookbackHours 1
                $day.Assessment.Health | Should -Be $case.Health
                $day.Guest = @{Counters=@(@{Source='Perf'; Signal='Memory'; MinimumMB=$case.Memory; Samples=60})}
                $table = (Format-SHIRHostSection $day $true) -join ''
                $table | Should -Match ([regex]::Escape("<td>$($case.CPU)</td>"))
                $table | Should -Match ([regex]::Escape("<td>$($case.Memory)</td>"))
                $cache = @{'Percentage CPU'=@{$t=$case.CPU}; 'Available Memory Bytes'=@{$t=($case.Memory*1MB)}}
                $window = Get-SHIRCopyWindow @($copy) $cache
                $timeline = (Format-SHIRCopyTimeline @{Copies=@($copy)} @($window) $true) -join ''
                $detail = (Format-SHIRCopyDetail $copy $window 85) -join ''
                foreach ($html in $timeline, $detail) {
                    $html | Should -Match ([regex]::Escape("$($case.CPU)%"))
                    $html | Should -Match ([regex]::Escape("$($case.Memory) MiB"))
                }
            }
        }
    }
}
