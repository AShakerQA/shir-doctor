Describe 'Reconciling attributed copies with factory evidence' {
    BeforeEach {
        $day = [datetime]::new(2026,1,15,0,0,0,[DateTimeKind]::Utc)
        $run = [pscustomobject]@{
            PipelineName='send'; RunId='a'; Status='Succeeded'
            RunStart=$day; RunEnd=$day.AddMinutes(30); LastUpdated=$day.AddMinutes(31)
        }
        $copy = [pscustomobject]@{
            ActivityType='Copy'; ActivityName='write'; ActivityRunId='id1'; Status='Succeeded'
            ActivityRunStart=$day; ActivityRunEnd=$day.AddMinutes(30)
            Output=@{effectiveIntegrationRuntime='ir'; filesWritten=1; durationInQueue=@{integrationRuntimeQueue=30}}
        }
        $runs = @($run)
        $activities = @{a=@($copy)}
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            switch ($Command) {
                Get-AzDataFactoryV2PipelineRun { $runs }
                Get-AzDataFactoryV2ActivityRun { $activities[$Arguments.PipelineRunId] }
                default { throw 'offline' }
            }
        }
        $options = @{
            ResourceGroupName='rg'; DataFactoryName='f'; IntegrationRuntimeName='ir'
            Context=@{Subscription=@{Id='s'}}; ActivityRoles=@{write='Delivery'; keep='Archive'}
        }
        $schedule = @{name='send'; expectedRuns=1; minimumFilesWritten=1; deadlineUtc='07:00'}
        $runOnly = @{name='send'; expectedRuns=1}
        $factory = @{thresholds=@{maximumFailurePercent=0}}
        $queue = @{thresholds=@{maximumQueueSeconds=30}}
        $report = Get-Content "$PSScriptRoot/fixtures/daily-2.32.1.json" -Raw | ConvertFrom-Json -AsHashtable
        $end = $day.AddDays(1)
    }

    It 'withholds contradictory delivery evidence without losing the independent factory result' {
        $copy.ActivityRunStart = $day.AddHours(12)
        $copy.ActivityRunEnd = $day.AddHours(13)
        $r = Invoke-SHIRDailyReport @options -EndUtc $end -IncludePipeline -PipelineSchedule @($schedule) -Objectives @{DeliverySuccess=100; ServiceLevels=100; FactorySuccess=100}
        $r.Gaps | Should -Contain 'Pipeline detail incomplete'
        $r.Pipeline.InspectionErrors.InvalidCopyTime | Should -Be 1
        $r.Pipeline.SuccessfulCopies | Should -Be 0
        $r.Pipeline.FactorySucceeded | Should -Be 1
        $r.ServiceLevels[0].State | Should -Be Unknown
        ($r.Reliability | Where-Object Signal -In DeliverySuccess,ServiceLevels).State | Should -Be @('Unknown','Unknown')
        ($r.Reliability | Where-Object Signal -EQ FactorySuccess).State | Should -Be Met
        $report.Pipeline = $r.Pipeline
        Test-SHIRGate $report -AllowPartial | Should -BeFalse
        (Test-SHIRPolicy $report $factory).State | Should -Be Pass
    }

    It 'checks each available child endpoint, inclusive UTC bounds and older missing timestamps' {
        $copy.ActivityRunStart = '2026-01-15T01:00:00+01:00'
        $copy.ActivityRunEnd = '2026-01-14T19:30:00-05:00'
        $p = Get-SHIRPipelinePerformance @options -End $end
        $p.Incomplete | Should -BeFalse
        $json = $p | ConvertTo-Json -Depth 14
        foreach ($hash in $true,$false) {
            $report.Pipeline = $json | ConvertFrom-Json -AsHashtable:$hash
            $p = $report.Pipeline
            $c = $p.Copies[0]
            $p.ObservedRuns[0].End = '2026-01-15T01:30:00+01:00'
            foreach ($pair in @(@($day,$day.AddMinutes(30)), @($null,$null), @($null,$day), @($day.AddMinutes(30),$null))) {
                $c.StartUtc, $c.EndUtc = $pair
                (Get-SHIRServiceLevel $p $schedule).State | Should -Be Met
                Test-SHIRGate $report | Should -BeTrue
            }
            foreach ($pair in @(@($day.AddTicks(-1),$day), @($day,$day.AddMinutes(30).AddTicks(1)),
                @($null,$day.AddTicks(-1)), @($day.AddMinutes(30).AddTicks(1),$null))) {
                $c.StartUtc, $c.EndUtc = $pair
                (Get-SHIRServiceLevel $p $schedule).State | Should -Be Unknown
                (Get-SHIRServiceLevel $p $runOnly).State | Should -Be Met
                Test-SHIRGate $report -AllowPartial | Should -BeFalse
                (Test-SHIRPolicy $report $factory).State | Should -Be Pass
            }
        }
    }

    It 'only attributes a scalar ordinal copy label' {
        foreach ($kind in "C$([char]0x200b)opy", @('Copy'), "Co`0py") {
            $copy.ActivityType = $kind
            $p = Get-SHIRPipelinePerformance @options -End $end
            $p.Incomplete | Should -BeTrue
            $p.Copies | Should -BeNullOrEmpty
            (Get-SHIRServiceLevel $p $schedule).State | Should -Be Unknown
        }
        $copy.ActivityType = 'copy'
        (Get-SHIRPipelinePerformance @options -End $end).SuccessfulCopies | Should -Be 1
        $copy.ActivityType = 'Lookup'
        $p = Get-SHIRPipelinePerformance @options -End $end
        $p.Incomplete | Should -BeFalse
        $p.Copies | Should -BeNullOrEmpty
    }

    It 'reconciles the original scope before evaluating a delivery target' {
        $archive = $copy.PSObject.Copy()
        $archive.ActivityRunId = 'id2'
        $archive.ActivityName = 'keep'
        $archive.Output = @{effectiveIntegrationRuntime='ir'; filesWritten=7}
        $failed = $copy.PSObject.Copy()
        $failed.ActivityRunId = 'id3'
        $failed.Status = 'Failed'
        $activities.a = @($copy,$archive,$failed)
        $p = Get-SHIRPipelinePerformance @options -End $end
        $p.TransferTotals.FilesWritten.Total | Should -Be 8
        $p.TransferTotals.FilesWritten.Observed | Should -Be 2
        (Get-SHIRServiceLevel $p $schedule).State | Should -Be Met
        $schedule.minimumFilesWritten = 2
        (Get-SHIRServiceLevel $p $schedule).State | Should -Be TooFewFiles
        $json = $p | ConvertTo-Json -Depth 14
        foreach ($hash in $true,$false) {
            foreach ($change in @(
                { $p.Copies[0].FilesWritten = 2 }
                { $p.TransferTotals.FilesWritten.Observed = 1 }
                { $p.TransferTotals.FilesWritten.Total = 1 }
                { $p.TransferTotals.FilesWritten = $null }
                { $p.MaxRuns = 0 }
                { $p.InspectionErrors = @{AccessDenied=1} }
                { $p.SuccessfulCopies = 0 }
                { $p.FailedCopies = 0 }
                { $p.RunsInspected = 0 }
                { $p.RunsFailedToInspect = 1 }
                { $p.RunsSelected = '1' }
            )) {
                $p = $json | ConvertFrom-Json -AsHashtable:$hash
                & $change
                $report.Pipeline = $p
                (Get-SHIRServiceLevel $p $schedule).State | Should -Be Unknown -Because $change
                (Get-SHIRServiceLevel $p $runOnly).State | Should -Be Met
                Test-SHIRGate $report -AllowPartial | Should -BeFalse
            }
        }
    }

    It 'orders equal UTC updates by ordinal ID across every permutation and retains real queue breaches' {
        $b = $run.PSObject.Copy()
        $b.RunId = 'b'
        $b.LastUpdated = '2026-01-15T01:31:00+01:00'
        $c = $run.PSObject.Copy()
        $c.RunId = 'C'
        $activities.C = @($copy)
        $slow = $copy.PSObject.Copy()
        $slow.Output = @{effectiveIntegrationRuntime='ir';filesWritten=1;durationInQueue=@{integrationRuntimeQueue=31}}
        $activities.b = @($slow)
        foreach ($runs in @(@($run,$b,$c), @($run,$c,$b), @($b,$run,$c), @($b,$c,$run), @($c,$run,$b), @($c,$b,$run))) {
            $partial = Get-SHIRPipelinePerformance @options -End $end -MaxRuns 2
            $partial.Copies.RunId | Should -Be @('C','a')
            $partial.Incomplete | Should -BeTrue
            $partial.RunsNotSelected | Should -Be 1
            $report.Pipeline = $partial
            (Test-SHIRPolicy $report $queue).State | Should -Be Unknown
            $full = Get-SHIRPipelinePerformance @options -End $end -MaxRuns 3
            $full.Copies.RunId | Should -Be @('C','a','b')
            $report.Pipeline = $full
            (Test-SHIRPolicy $report $queue).State | Should -Be Breach
        }
        foreach ($hash in $true,$false) {
            $report.Pipeline = $partial | ConvertTo-Json -Depth 14 | ConvertFrom-Json -AsHashtable:$hash
            $report.Pipeline.Incomplete = $false
            $claim = Test-SHIRPolicy $report $queue
            $claim.State | Should -Be Unknown
            $claim.Observed | Should -BeNullOrEmpty
            Test-SHIRGate $report -AllowPartial | Should -BeFalse
            $report.Pipeline.Copies[0].QueueSeconds = 31
            (Test-SHIRPolicy $report $queue).State | Should -Be Breach
            (Test-SHIRPolicy $report $factory).State | Should -Be Pass
        }
    }

    It 'preserves an explicitly observed initial attempt in both replay orders' {
        $zero = $copy.PSObject.Copy()
        $zero | Add-Member -NotePropertyName RetryAttempt -NotePropertyValue 0
        foreach ($rows in @(@($copy,$zero), @($zero,$copy), @($copy,$copy))) {
            $activities.a = $rows
            $r = Invoke-SHIRDailyReport @options -EndUtc $end -IncludePipeline
            $r.Pipeline.SuccessfulCopies | Should -Be 1
            $r.Recovery.RetryObservations.Count | Should -Be 0
            $r.Recovery.InitialObservations | Should -Be ([int]($rows -contains $zero))
            $r.Recovery.CopiesWithoutAttempt | Should -Be ([int]($rows -notcontains $zero))
        }
    }
}

Describe 'Ordinal recovery identities' {
    InModuleScope SHIRDoctor {
        It 'counts uncorrelated runs and groups valid identifiers without linguistic folding' {
            $a = @{Pipeline='send';RunId='a';Start='2026-01-15T00:55Z';End='2026-01-15T01:00Z';Status='Failed'}
            $b = @{Pipeline='SEND';RunId='b';Start='2026-01-15T01:55Z';End='2026-01-15T02:00Z';Status='Succeeded';IsLatest=$true}
            $p = @{FactoryRuns=2;ObservedRuns=@($a,$b)}
            foreach ($id in '   ', $null, @('g'), @{}, "g$([char]0x200b)", "g`n") {
                $a.GroupId = $b.GroupId = $id
                $recovery = Get-SHIRRecovery $p
                $recovery.Recovered | Should -Be 0
                $recovery.RunsWithoutGroup | Should -Be 2
            }
            $a.GroupId = 'g'
            $b.GroupId = "g$([char]0x200b)"
            (Get-SHIRRecovery $p).RunsWithoutGroup | Should -Be 1
            $b.GroupId = 'G'
            (Get-SHIRRecovery $p).Recovered | Should -Be 1
            $a.GroupId = [guid]::NewGuid()
            $b.GroupId = [string]$a.GroupId
            (Get-SHIRRecovery $p).Recovered | Should -Be 1
            $b.GroupId = 'other'
            (Get-SHIRRecovery $p).Recovered | Should -Be 0
            $a.GroupId = 'é'
            $b.GroupId = "e$([char]0x301)"
            (Get-SHIRRecovery $p).Recovered | Should -Be 0
        }
    }
}
