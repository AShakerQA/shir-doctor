Describe 'Azure boundary' {
    InModuleScope SHIRDoctor {
        It 'rejects writes and absent subscriptions' {
            { Invoke-SHIRRead Remove-AzVM @{} $null } | Should -Throw
            { Invoke-SHIRRead Get-AzVM @{} $null } | Should -Throw
        }
        It 'sanitizes failures and returns successful reads' {
            function Get-AzVM { param($DefaultProfile) throw 'private error' }
            $ctx = @{Subscription = @{Id = 'sub' } }
            { Invoke-SHIRRead Get-AzVM @{} $ctx } | Should -Throw '*Azure read failed*'
            function Get-AzVM { param($DefaultProfile) $DefaultProfile.Subscription.Id }
            Invoke-SHIRRead Get-AzVM @{} $ctx | Should -Be sub
        }
        BeforeEach { $ctx = @{Subscription = @{Id = 'sub' } } }
        It 'does not count missing samples as zero' {
            Mock Invoke-SHIRRead { throw 'private' }
            $r = Invoke-SHIRHealthReport rg adf ir1 -VMName vm -Context $ctx
            $r.Assessment.Health | Should -Be Unknown
            $r.Assessment.Summary[0].Max | Should -BeNullOrEmpty
            $r.Assessment.Missing | Should -Contain VM
        }
        It 'distinguishes empty jobs from a failed snapshot' {
            Mock Invoke-SHIRRead {
                if ($Command -like '*Metric') { throw 'no job data' }
                @{Nodes = @(@{NodeName = 'one'; Status = 'Online' }) }
            }
            (Get-SHIRNode rg adf ir1 $ctx).Jobs | Should -BeNullOrEmpty
        }
        It 'joins only self-hosted resources and renders both formats' {
            Mock Invoke-SHIRRead {
                switch ($Command) {
                    Get-AzDataFactoryV2 { @{DataFactoryName = 'adf' } }
                    Get-AzDataFactoryV2IntegrationRuntime {
                        if ($Arguments.Status) { @{Nodes = @(@{NodeName = 'one'; Status = 'Online'; Version = '5' }) } }
                        else { @{Type = 'SelfHosted'; Name = 'ir1' }; @{Type = 'Managed'; Name = 'other' } }
                    }
                    Get-AzDataFactoryV2IntegrationRuntimeMetric { @{Nodes = @(@{NodeName = 'one'; ConcurrentJobsRunning = 0; ConcurrentJobsLimit = 3 }) } }
                    Get-AzVM { [pscustomobject]@{Statuses = @([pscustomobject]@{Code = 'PowerState/running' }) } }
                    Get-AzMetric {
                        $value = if ($Arguments.MetricName -like '*QueueLength') { 0 } else { 1 }
                        @{Data = @(1..60 | ForEach-Object { [pscustomobject]@{Total=2; Average=$value; TimeStamp=$Arguments.EndTime.AddMinutes(-$_)} }) }
                    }
                }
            }
            @(Get-SHIRInventory rg $ctx).Count | Should -Be 1
            $r = Invoke-SHIRHealthReport rg adf ir1 -Context $ctx -LookbackHours 1 -VMName vm
            $r.Assessment.Health | Should -Be Healthy
            $r.Nodes[0].Jobs | Should -Be 0
            $r.VM.PeakCPU | Should -Be 1
            $r.VM.CPUSamples | Should -Be 60
            $r.VM.Power | Should -BeExactly "PowerState/running"
            $r.VM.IO["Network In Total"].Bytes | Should -Be 120
            $r.Assessment.Summary[3].Max | Should -Be 0
            Export-SHIRReport $r "$TestDrive/data.json"
            (Get-Content "$TestDrive/data.json" -Raw | ConvertFrom-Json).Runtime | Should -Be ir1
            Export-SHIRReport $r "$TestDrive/data.md" Markdown
            Get-Content "$TestDrive/data.md" -Raw | Should -Match 'QueueLength'
        }
    }
}
Describe 'Severity precedence' {
    It 'does not treat zero available memory as verified healthy telemetry' {
        $metrics = foreach ($name in 'CpuPercentage', 'AvailableMemory', 'AvailableNodeNumber', 'QueueLength', 'AverageTaskPickupDelay') {
            $value = if ($name -eq 'AvailableMemory') { 0 } else { 1 }
            [pscustomobject]@{Name = $name; Points = @(@{Average = $value }) }
        }
        $assessment = Test-SHIRHealth -Metrics $metrics -Nodes @(@{Status = 'Online'; Jobs = 0; Limit = 1 })
        $assessment.Health | Should -Be Warning
        $assessment.Warnings | Should -Contain 'Available memory is zero or negative; verify runtime telemetry'
        $assessment.Missing | Should -Contain 'AvailableMemory validity'
        Test-SHIRGate @{Assessment = $assessment } | Should -BeFalse
    }
    It 'keeps known incidents visible during gaps' {
        $r = Test-SHIRHealth -Nodes @(@{Status = 'Offline' }) -Metrics @([pscustomobject]@{Name = 'CpuPercentage'; Points = @(@{Average = 90 }) })
        $r.Health | Should -Be Critical
        $r.Warnings | Should -Contain 'CPU threshold reached'
        $r.Missing | Should -Contain 'QueueLength'
    }
    It 'warns on queue threshold equality' {
        (Test-SHIRHealth -Metrics @([pscustomobject]@{Name = 'QueueLength'; Points = @(@{Average = 10 }) })).Health | Should -Be Warning
    }
}
Describe 'Operational edge cases' {
    InModuleScope SHIRDoctor {
        It 'bounds throttled reads at three attempts' {
            function Get-AzVM {
                param($DefaultProfile)
                $e = [System.Exception]::new('transient')
                $e | Add-Member -MemberType NoteProperty -Name Response -Value @{StatusCode = 429 }
                throw $e
            }
            Mock Start-Sleep {}
            { Invoke-SHIRRead Get-AzVM @{} @{Subscription = @{Id = 'sub' } } } | Should -Throw '*Azure read failed*'
            Should -Invoke Start-Sleep -Times 2 -Exactly
        }
    }
    It 'keeps partial pipeline runs explicit' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -like '*PipelineRun') {
                [pscustomobject]@{RunId = 'x'; LastUpdated = '2026-01-15T01:00:00Z' }
                [pscustomobject]@{RunId = 'y'; LastUpdated = '2026-01-15T02:00:00Z' }
            }
            else { throw 'unavailable' }
        }
        $p = Get-SHIRPipelinePerformance rg adf ir -Context @{} -MaxRuns 1 -End '2026-01-16T00:00:00Z'
        $p.Incomplete | Should -BeTrue
        $p.FactoryRuns | Should -Be 2
        $p.RunsInspected | Should -Be 0
        $p.RunsFailedToInspect | Should -Be 1
        $p.RunsSelected | Should -Be 1
        $p.RunsNotSelected | Should -Be 1
        $p.MaxRuns | Should -Be 1
        $p.MeanKBps | Should -BeNullOrEmpty
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -ParameterFilter { $Arguments.PipelineRunId -eq 'y' } -Exactly -Times 1
    }
}
Describe 'VM status cardinality' {
    It 'assesses VM CPU separately and requires sufficient samples' {
        $vm = @{Power = 'PowerState/running'; PeakCPU = 90; CPUSamples = 59; IO = @{} }
        $assessment = Test-SHIRHealth -VM $vm -ExpectedSamples 60
        $assessment.Warnings | Should -Contain 'VM CPU threshold reached'
        $assessment.Missing | Should -Contain 'VM CPU'
        $assessment.Missing | Should -Contain 'Disk Read Bytes'
        $assessment.Missing | Should -Contain 'Network Out Total'
        $assessment = Test-SHIRHealth -VM $vm -ExpectedSamples 60 -VMCPUWarning 95
        $assessment.Warnings | Should -Not -Contain 'VM CPU threshold reached'
    }
    It 'retains a single stopped state and flags it as critical' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -eq 'Get-AzVM') { [pscustomobject]@{Statuses = @([pscustomobject]@{Code = 'PowerState/stopped' }) } }
        }
        $vm = Get-SHIRVMHealth rg vm -Context @{Subscription = @{Id = 'sub' } }
        $vm.Power | Should -BeExactly 'PowerState/stopped'
        (Test-SHIRHealth -VM $vm).Health | Should -Be Critical
    }
}
