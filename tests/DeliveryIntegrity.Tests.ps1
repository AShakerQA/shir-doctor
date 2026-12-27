Describe 'Activity identity and update window' {
    BeforeEach {
        $day = [datetime]::new(2026,1,15,0,0,0,[DateTimeKind]::Utc)
        $run = [pscustomobject]@{
            PipelineName='send'; RunId='a'; Status='Succeeded'
            RunStart=$day; RunEnd=$day.AddMinutes(30); LastUpdated=$day.AddMinutes(31)
        }
        $copy = [pscustomobject]@{
            ActivityType='Copy'; ActivityName='write'; Status='Succeeded'
            ActivityRunId='abc123'; RetryAttempt=0; PipelineRunId='a'; PipelineName='send'
            ActivityRunStart=$day; ActivityRunEnd=$day.AddMinutes(30)
            Output=@{effectiveIntegrationRuntime='ir'; dataWritten=100; filesWritten=1}
        }
        $other = $copy.PSObject.Copy()
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            switch ($Command) {
                Get-AzDataFactoryV2PipelineRun { $run }
                Get-AzDataFactoryV2ActivityRun { $copy; $other }
                default { throw 'offline' }
            }
        }
        $target = @{
            ResourceGroupName='rg'; DataFactoryName='f'; IntegrationRuntimeName='ir'
            Context=@{Subscription=@{Id='s'}}; ActivityRoles=@{write='Delivery'}
        }
        $rule = @{name='send'; expectedRuns=1; minimumFilesWritten=2}
    }

    It 'checks the supplied update time before inspection, including offset boundaries and overnight runs' {
        $run.RunStart=$day.AddHours(-1)
        $run.RunEnd=$day
        $copy.ActivityRunStart=$other.ActivityRunStart=$run.RunStart
        $copy.ActivityRunEnd=$other.ActivityRunEnd=$run.RunEnd
        foreach ($bad in '2026-01-15T01:59:59+02:00','2026-01-16T02:00:00+02:00','invalid',42) {
            $run.LastUpdated=$bad
            { Get-SHIRPipelinePerformance @target -End $day.AddDays(1) } | Should -Throw '*Pipeline aggregation failed*'
        }
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -ParameterFilter { $Command -like '*ActivityRun' } -Times 0 -Exactly
        foreach ($valid in '2026-01-15T02:00:00+02:00','2026-01-15T23:59:59',$null) {
            $run.LastUpdated=$valid
            $result=Get-SHIRPipelinePerformance @target -End $day.AddDays(1)
            $result.FactorySucceeded | Should -Be 1
            $result.SuccessfulCopies | Should -Be 1
            $result.Incomplete | Should -BeFalse
        }
    }

    It 'counts a replay once in the schedule, overlap, bytes and reliability' {
        $other.ActivityRunId='ABC123'
        $other.ActivityRunEnd='2026-01-15T01:30:00+01:00'
        $r=Invoke-SHIRDailyReport @target -IncludePipeline -EndUtc $day.AddDays(1) -PipelineSchedule @($rule) -Objectives @{ServiceLevels=100}
        $r.Pipeline.Incomplete | Should -BeFalse
        $r.Pipeline.SuccessfulCopyBytes | Should -Be 100
        $r.Pipeline.TransferTotals.FilesWritten.Total | Should -Be 1
        $r.Pipeline.RunBreakdowns[0].Activities | Should -Be 1
        $r.Contention.Peak | Should -Be 1
        $r.Contention.OverlapSeconds | Should -Be 0
        $r.ServiceLevels[0].State | Should -Be TooFewFiles
        ($r.Reliability | Where-Object Signal -EQ ServiceLevels).State | Should -Be Missed
    }

    It 'keeps distinct iterations and retry attempts, including legacy activities without IDs' {
        foreach ($mode in 'iteration','attempt','legacy') {
            $other=$copy.PSObject.Copy()
            switch ($mode) {
                iteration { $other.ActivityRunId='def456' }
                attempt { $other.RetryAttempt='1' }
                legacy { $other.ActivityRunId=$copy.ActivityRunId=$null }
            }
            $p=Get-SHIRPipelinePerformance @target -End $day.AddDays(1)
            $p.SuccessfulCopyBytes | Should -Be 200 -Because $mode
            (Get-SHIRServiceLevel $p $rule).State | Should -Be Met -Because $mode
        }
    }

    It 'rejects conflicting attempts and explicit parent mismatches before attribution' {
        foreach ($change in @(
            { $other.Output=@{effectiveIntegrationRuntime='ir'; dataWritten=200; filesWritten=2} }
            { $other.Status='Failed' }
            { $other.ActivityRunStart=$day.AddMinutes(1) }
            { $other.ActivityName='elsewhere' }
            { $other.PipelineRunId='b' }
            { $other.PipelineName='other' }
            { $other.ActivityRunId=@('abc123') }
        )) {
            $other=$copy.PSObject.Copy()
            & $change
            { Get-SHIRPipelinePerformance @target -End $day.AddDays(1) } | Should -Throw '*Pipeline aggregation failed*'
        }
        $r=Invoke-SHIRDailyReport @target -IncludePipeline -EndUtc $day.AddDays(1) -PipelineSchedule @($rule)
        $r.Gaps | Should -Contain 'Pipeline query failed (ConflictingRun)'
        $r.ServiceLevels[0].State | Should -Be Unknown
    }

    It 'checks the same identities on JSON import before approving file counts' {
        $other.ActivityRunId='def456'
        $p=Get-SHIRPipelinePerformance @target -End $day.AddDays(1)
        $r=Get-Content "$PSScriptRoot/fixtures/daily-2.32.1.json" -Raw | ConvertFrom-Json -AsHashtable
        $r.Pipeline=$p | ConvertTo-Json -Depth 14 | ConvertFrom-Json -AsHashtable
        Test-SHIRGate $r | Should -BeTrue
        (Get-SHIRServiceLevel $r.Pipeline $rule).State | Should -Be Met
        foreach ($change in @(
            { $r.Pipeline.Copies[1].Pipeline='wrong' }
            { $r.Pipeline.Copies[1].RunStatus='Failed' }
            { $r.Pipeline.Copies[1].RunId='orphan' }
            { $r.Pipeline.Copies[1].ActivityRunId='ABC123' }
            { $r.Pipeline.Copies[1].ActivityRunId=' ' }
        )) {
            $r.Pipeline=$p | ConvertTo-Json -Depth 14 | ConvertFrom-Json -AsHashtable
            & $change
            Test-SHIRGate $r -AllowPartial | Should -BeFalse
            (Get-SHIRServiceLevel $r.Pipeline $rule).State | Should -Be Unknown
            (Get-SHIRServiceLevel $r.Pipeline @{name='send';expectedRuns=1}).State | Should -Be Met
        }
    }
}
