Describe 'Daily VM read budget' {
    BeforeEach {
        $options = @{
            Context = @{Subscription=@{Id='synthetic'}}
            EndUtc = [datetime]'2026-01-02T00:00:00Z'
            LookbackHours = 1
            VMResourceGroup = 'hosts'
            VMName = 'primary'
            NodeVMMap = @{WORKER='Primary'}
        }
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            switch ($Command) {
                Get-AzVM { @{Statuses=@([pscustomobject]@{Code='PowerState/running'})} }
                Get-AzMetric {
                    foreach ($name in $Arguments.MetricName) {
                        [pscustomobject]@{Name=$name; Data=@(foreach ($i in 0..59) {
                            [pscustomobject]@{TimeStamp=$Arguments.StartTime.AddMinutes($i); Average=1 + $i % 4; Total=2}
                        })}
                    }
                }
                default { @{Nodes=@([pscustomobject]@{NodeName='worker'; Status='Online'; ConcurrentJobsRunning=1; ConcurrentJobsLimit=4})} }
            }
        }
    }

    It 'shares one collection across the primary, node, gate and all exports without aliasing the snapshots' {
        $r = Invoke-SHIRDailyReport rg factory ir @options -IncludeCapacityAnalysis
        Test-SHIRGate $r -StrictTelemetry | Should -BeTrue
        foreach ($format in 'Html', 'Json', 'Markdown', 'Email') {
            Export-SHIRReport $r "$TestDrive/report.$format" $format
        }
        # Two node reads, five runtime metrics, two node metrics, one VM status and three VM metric reads.
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -Times 13 -Exactly
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -Times 1 -Exactly -ParameterFilter {
            $Command -eq 'Get-AzVM' -and $Arguments.ResourceGroupName -eq 'hosts'
        }
        $row = $r.NodeWorkload[0]
        [object]::ReferenceEquals($r.VM.CollectionErrors, $row.VM.CollectionErrors) | Should -BeFalse
        $row.VMName | Should -BeExactly 'Primary'
        $row.VM.IO.'Disk Read Bytes'.Bytes | Should -Be 120
        $row.VM.IO.'Disk Read Bytes'.Bytes = 0
        $row.VM.AvailableMemory.Samples = 0
        $row.VM.PeakCPU = 0
        $r.VM.IO.'Disk Read Bytes'.Bytes | Should -Be 120
        $r.VM.AvailableMemory.Samples | Should -Be 60
        $r.VM.PeakCPU | Should -Be 4
    }

    It 'reuses the primary even when a node name shadows the mapping keys property' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            @{Nodes=@([pscustomobject]@{NodeName='Keys'; Status='Online'; ConcurrentJobsRunning=1; ConcurrentJobsLimit=4})}
        } -ParameterFilter { $Command -like 'Get-AzDataFactoryV2IntegrationRuntime*' }
        $options.NodeVMMap = @{Keys='primary'}
        $r = Invoke-SHIRDailyReport rg factory ir @options
        $r.NodeWorkload[0].VMName | Should -Be 'primary'
        $r.NodeWorkload[0].VM.Power | Should -Be 'PowerState/running'
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -Times 1 -Exactly -ParameterFilter { $Command -eq 'Get-AzVM' }
    }

    It 'retains failed reads for both views without retrying or sharing error objects' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { throw 'offline' } -ParameterFilter { $Command -eq 'Get-AzVM' }
        $r = Invoke-SHIRDailyReport rg factory ir @options
        $r.Complete | Should -BeFalse
        $r.Gaps | Should -Contain 'Mapped node VM'
        $r.NodeWorkload[0].VM.CollectionErrors[0].Metric | Should -Be Power
        $r.NodeWorkload[0].VM.CollectionErrors[0].Code = 'changed'
        $r.VM.CollectionErrors[0].Code | Should -Be CollectionFailed
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -Times 1 -Exactly -ParameterFilter { $Command -eq 'Get-AzVM' }
    }

    It 'collects other hosts independently and starts fresh on the next report' {
        $options.NodeVMMap = @{worker='other'}
        $first = Invoke-SHIRDailyReport rg factory ir @options
        $first.NodeWorkload[0].VMName | Should -Be other
        $options.EndUtc = $options.EndUtc.AddHours(1)
        $options.NodeVMMap = @{worker='primary'}
        $second = Invoke-SHIRDailyReport rg factory ir @options
        $second.Complete | Should -BeTrue
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -Times 2 -Exactly -ParameterFilter { $Command -eq 'Get-AzVM' -and $Arguments.Name -eq 'primary' }
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -Times 1 -Exactly -ParameterFilter { $Command -eq 'Get-AzVM' -and $Arguments.Name -eq 'other' }
    }

    It 'validates the entire mapping before selecting a snapshot' {
        $options.NodeVMMap = @{missing='primary'}
        { Invoke-SHIRDailyReport rg factory ir @options } | Should -Throw '*Invalid node*'
        $options.NodeVMMap = '{"worker":"primary","WORKER":"other"}' | ConvertFrom-Json -AsHashtable
        { Invoke-SHIRDailyReport rg factory ir @options } | Should -Throw '*Ambiguous node*'
    }
}
