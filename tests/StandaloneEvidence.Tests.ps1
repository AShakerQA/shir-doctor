Describe 'Standalone health and sizing evidence' {
    BeforeEach {
        $report = Get-Content "$PSScriptRoot/fixtures/daily-2.32.1.json" -Raw | ConvertFrom-Json
        $metrics = foreach ($name in 'CpuPercentage','AvailableMemory','AvailableNodeNumber','QueueLength','AverageTaskPickupDelay') {
            @{Name=$name; Points=@(@{Average=1})}
        }
    }

    It 'reads the same VM I/O counters after either JSON import' {
        $json = $report.VM | ConvertTo-Json -Depth 6
        foreach ($asTable in $true,$false) {
            $vm = $json | ConvertFrom-Json -AsHashtable:$asTable
            $result = Test-SHIRHealth $metrics $report.Nodes -VM $vm
            $result.Health | Should -Be Healthy
            Test-SHIRGate @{Assessment=$result} -StrictTelemetry | Should -BeTrue
            $vm.AverageCPU = 95
            (Test-SHIRHealth $metrics $report.Nodes -VM $vm).Missing | Should -Contain 'VM'
            $vm.AverageCPU = 25
            $vm.IO.'Disk Read Bytes'.Samples = 0
            (Test-SHIRHealth $metrics $report.Nodes -VM $vm).Missing | Should -Be @('Disk Read Bytes')
        }
    }

    It 'withholds job totals and headroom on non-numeric or fractional snapshots' {
        $report.Nodes[0].Jobs = 8
        (Get-SHIRCapacity $report).AvailableSlots | Should -Be 8
        (Get-SHIRPlan $report).SlotsAfterLargestLoss | Should -Be 0
        (Get-SHIRBottleneck -Nodes $report.Nodes)[2].State | Should -Be Full
        $path = "$TestDrive/summary.json"
        foreach ($bad in 0.5,'1',$false,-1,[double]::NaN,[double]::PositiveInfinity) {
            $report.Nodes[0].Jobs = $bad
            (Get-SHIRPlan $report).Resilience | Should -Be Unknown
            (Get-SHIRCapacity $report).AvailableSlots | Should -BeNullOrEmpty
            (Get-SHIRBottleneck -Nodes $report.Nodes)[2].State | Should -Be Unknown
            (Test-SHIRHealth $metrics $report.Nodes).Missing | Should -Contain 'Job snapshot'
            Export-SHIREvidence $report $metrics $path
            (Get-Content $path -Raw | ConvertFrom-Json).JobSlotsInUse | Should -BeNullOrEmpty
        }
        $report.Nodes[0].Jobs = 0
        $report.Nodes[0].Limit = '8'
        (Get-SHIRPlan $report).Resilience | Should -Be Unknown
        (Get-SHIRCapacity $report).AvailableSlots | Should -BeNullOrEmpty
    }

    It 'does not count a malformed job value in the per-node shares' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { @{Data=@()} }
        $report.Nodes[0].Jobs = 1
        $report.Nodes[1].Jobs = 0.5
        $rows = Get-SHIRNodeWorkload rg f ir -Context @{} -Nodes $report.Nodes
        $rows.Count | Should -Be 2
        $rows[0].JobSharePercent | Should -BeNullOrEmpty
        $rows[1].JobSharePercent | Should -BeNullOrEmpty
    }

    It 'rejects duplicate named workers without changing legacy anonymous snapshots' {
        $report.Nodes[0].Name = 'WORKER-02'
        $assessment = Test-SHIRHealth $metrics $report.Nodes
        $assessment.Health | Should -Be Unknown
        $assessment = Test-SHIRHealth $metrics $report.Nodes -QueueWarning 1
        Test-SHIRGate @{Assessment=$assessment} -AllowPartial | Should -BeFalse
        Export-SHIREvidence $report $metrics "$TestDrive/duplicate.json"
        (Get-Content "$TestDrive/duplicate.json" -Raw | ConvertFrom-Json).KnownLimits | Should -BeNullOrEmpty
        (Test-SHIRHealth $metrics @(@{Status='Online';Jobs=0;Limit=8})).Health | Should -Be Healthy
    }
}
