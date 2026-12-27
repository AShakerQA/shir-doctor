Describe 'One transfer evidence contract across callers' {
    BeforeEach {
        $day = [datetime]::new(2026,1,15,0,0,0,[DateTimeKind]::Utc)
        $end = $day.AddDays(1)
        $run = [pscustomobject]@{
            PipelineName='send'; RunId='a'; Status='Succeeded'; RunStart=$day
            RunEnd=$day.AddMinutes(30); LastUpdated=$day.AddMinutes(31)
        }
        $copy = [pscustomobject]@{
            ActivityType='Copy'; ActivityName='write'; Status='Succeeded'
            ActivityRunId='id1'; PipelineRunId='a'; PipelineName='send'
            ActivityRunStart=$day; ActivityRunEnd=$day.AddMinutes(30)
            Output=@{effectiveIntegrationRuntime='ir';dataWritten=100;filesWritten=1;copyDuration=30
                throughput=3.5;durationInQueue=@{integrationRuntimeQueue=30}}
        }
        $activities=@($copy)
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            switch ($Command) {
                Get-AzDataFactoryV2PipelineRun { $run }
                Get-AzDataFactoryV2ActivityRun { $activities }
                default { throw 'Unexpected read' }
            }
        }
        $options=@{ResourceGroupName='rg';DataFactoryName='f';IntegrationRuntimeName='ir'
            End=$end;Context=@{Subscription=@{Id='s'}};ActivityRoles=@{write='Delivery'}}
        $report=Get-Content "$PSScriptRoot/fixtures/daily-2.32.1.json" -Raw | ConvertFrom-Json -AsHashtable
        $queue=@{thresholds=@{maximumQueueSeconds=30}}
        $factory=@{thresholds=@{maximumFailurePercent=0}}
        $rule=@{name='send';expectedRuns=1;minimumFilesWritten=1}
    }

    It 'requires a real parent and supporting activity for a breach as well as a pass' {
        $report.Pipeline = Get-SHIRPipelinePerformance @options
        $raw = $report | ConvertTo-Json -Depth 24
        $strict = @{thresholds=@{maximumQueueSeconds=29}}
        (Test-SHIRPolicy $report $strict).State | Should -Be Breach
        foreach ($table in $true,$false) {
            foreach ($case in 'parent','lookup','seconds','covered','unobserved','end') {
                $saved = $raw | ConvertFrom-Json -AsHashtable:$table
                $p = $saved.Pipeline
                $timing = $p.RunBreakdowns[0]
                switch ($case) {
                    parent { $p.Copies[0].RunId='orphan' }
                    lookup { $timing.Intervals[0].Type='Lookup' }
                    seconds { $timing.Intervals[0].Seconds=99999 }
                    covered { $timing.CoveredSeconds=99999 }
                    unobserved { $timing.UnobservedSeconds=99999 }
                    end {
                        $p.ObservedRuns[0].End=$end.AddDays(1)
                        $text=($saved | ConvertTo-Json -Depth 24).Replace('"End":','"end":')
                        $saved=$text | ConvertFrom-Json -AsHashtable:$table
                        $p=$saved.Pipeline
                    }
                }
                Test-SHIRGate $saved -AllowPartial | Should -BeFalse -Because $case
                (Test-SHIRPolicy $saved $strict).State | Should -Be Unknown -Because $case
                (Test-SHIRPolicy $saved $queue).State | Should -Be Unknown -Because $case
                (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown -Because $case
                if ($case -in 'seconds','covered','unobserved') {
                    Export-SHIRReport $saved "$TestDrive/timing.html" Html -View Detailed
                    $html = Get-Content "$TestDrive/timing.html" -Raw
                    $html | Should -Match 'Inconsistent activity timing'
                    $html | Should -Not -Match '99999'
                }
            }
        }
    }

    It 'applies the same exclusive cutoff to open runs, child observations, saved rows and delivery objectives' {
        $run.Status='InProgress'
        $run.RunEnd=$null
        $run.LastUpdated=$end.AddMinutes(-10)
        $report.Pipeline=Get-SHIRPipelinePerformance @options
        $json=$report.Pipeline | ConvertTo-Json -Depth 14
        Test-SHIRGate $report -StrictTelemetry | Should -BeTrue
        $copy.ActivityRunStart=$end.AddSeconds(-15)
        $copy.ActivityRunEnd=$null
        (Get-SHIRPipelinePerformance @options).InspectionErrors.InvalidCopyTime | Should -Be 1
        foreach ($offset in -5,0,1) {
            $copy.ActivityRunStart=$end.AddMinutes($offset)
            $copy.ActivityRunEnd=$copy.ActivityRunStart.AddMinutes(5)
            $report.Pipeline=Get-SHIRPipelinePerformance @options
            $report.Pipeline.FactoryInProgress | Should -Be 1
            $report.Pipeline.InspectionErrors.InvalidCopyTime | Should -Be 1
            $report.Pipeline.SuccessfulCopies | Should -Be 0
            $report.Pipeline.SuccessfulCopyBytes | Should -BeNullOrEmpty
            (Test-SHIRPolicy $report $queue).State | Should -Be Unknown
            $score=InModuleScope SHIRDoctor -Parameters @{r=$report} {
                Get-SHIRScorecard $r @{DeliverySuccess=100} | Where-Object Signal -EQ DeliverySuccess
            }
            $score.State | Should -Be Unknown
            foreach ($table in $false,$true) {
                $report.Pipeline=$json | ConvertFrom-Json -AsHashtable:$table
                $p=$report.Pipeline
                $span=$p.RunBreakdowns[0].Intervals[0]
                $span.StartUtc=$p.Copies[0].StartUtc=$copy.ActivityRunStart
                $span.EndUtc=$p.Copies[0].EndUtc=$copy.ActivityRunEnd
                $span.Seconds=300
                Test-SHIRGate $report -AllowPartial | Should -BeFalse
                (Test-SHIRPolicy $report $queue).State | Should -Be Unknown
                if ($table) { $p.Remove('WindowStart'); $p.Remove('WindowEnd') }
                else { $p.PSObject.Properties.Remove('WindowStart'); $p.PSObject.Properties.Remove('WindowEnd') }
                Test-SHIRGate $report -StrictTelemetry | Should -BeFalse
            }
        }
    }

    It 'compares the same validated values across native and JSON replays in either order' {
        $other=$copy.PSObject.Copy()
        $other.ActivityType='copy'
        $other.Output=$copy.Output | ConvertTo-Json -Depth 6
        foreach ($activities in @(@($copy,$other),@($other,$copy))) {
            $p=Get-SHIRPipelinePerformance @options
            $p.SuccessfulCopies | Should -Be 1
            $p.SuccessfulCopyBytes | Should -Be 100
            $p.RunBreakdowns[0].Activities | Should -Be 1
            (Get-SHIRServiceLevel $p $rule).State | Should -Be Met
        }
        foreach ($field in 'dataWritten','throughput') {
            $other.Output=$copy.Output.Clone()
            $other.Output[$field]++
            { Get-SHIRPipelinePerformance @options } | Should -Throw '*Pipeline aggregation failed*'
        }
        $copy.Output.dataWritten=9007199254740993L
        $other.Output=$copy.Output.Clone()
        $other.Output.dataWritten=9007199254740992L
        { Get-SHIRPipelinePerformance @options } | Should -Throw '*Pipeline aggregation failed*'
    }

    It 'requires supplied attribution and window evidence in both JSON representations' {
        $json=Get-SHIRPipelinePerformance @options | ConvertTo-Json -Depth 14
        foreach ($table in $false,$true) {
            foreach ($case in 'valid','basis','missingName','withoutParents','lookup','duplicate','wrongPipeline') {
                $report.Pipeline=$json | ConvertFrom-Json -AsHashtable:$table
                $p=$report.Pipeline
                $detail=$p.RunBreakdowns[0]
                if ($case -in 'withoutParents','lookup','duplicate','wrongPipeline') { $p.ObservedRuns=$null }
                switch ($case) {
                    basis { $p.WindowBasis='RunStart' }
                    missingName { $p.Copies[0].Activity=$detail.Intervals[0].Name=$null }
                    lookup { $detail.Intervals[0].Type='Lookup' }
                    duplicate { $p.RunBreakdowns+=@($detail) }
                    wrongPipeline { $detail.Pipeline='other' }
                }
                $valid=$case -in 'valid','withoutParents'
                $history=InModuleScope SHIRDoctor -Parameters @{r=$report} { Get-SHIRHistoryPipeline $r }
                [bool]($history -and !$history.Incomplete) | Should -Be $valid -Because $case
                Test-SHIRGate $report -StrictTelemetry | Should -Be $valid -Because $case
                (Test-SHIRPolicy $report $queue).State | Should -Be $(if ($valid) { 'Pass' } else { 'Unknown' })
                (Test-SHIRPolicy $report $factory).State | Should -Be $(if ($case -eq 'basis') { 'Unknown' } else { 'Pass' })
                (Get-SHIRServiceLevel $p $rule).State | Should -Be $(if ($case -eq 'valid') { 'Met' } else { 'Unknown' })
            }
        }
        $copy.ActivityName=$null
        (Get-SHIRPipelinePerformance @options).InspectionErrors.InvalidCopyLabel | Should -Be 1
    }

    It 'rejects mis-cased basis fields even when the input dictionary ignores casing' {
        $p=Get-SHIRPipelinePerformance @options
        $json=($p | ConvertTo-Json -Depth 14).Replace('"WindowBasis"', '"windowbasis"')
        foreach ($candidate in ($json | ConvertFrom-Json), ($json | ConvertFrom-Json -AsHashtable)) {
            $report.Pipeline=$candidate
            (Test-SHIRPolicy $report $queue).State | Should -Be Unknown
            (Test-SHIRPolicy $report $factory).State | Should -Be Unknown
            (Get-SHIRServiceLevel $candidate $rule).State | Should -Be Unknown
            Test-SHIRGate $report -AllowPartial | Should -BeFalse
        }
    }

    It 'validates stored rates, successful run percentages and all reported copy measurements before approval' {
        $json=Get-SHIRPipelinePerformance @options | ConvertTo-Json -Depth 14
        $copy.Output.throughput=-1
        $report.Pipeline=Get-SHIRPipelinePerformance @options
        $report.Pipeline.Incomplete | Should -BeTrue
        (Get-SHIRServiceLevel $report.Pipeline $rule).State | Should -Be Unknown
        (Test-SHIRPolicy $report $queue).State | Should -Be Unknown
        foreach ($table in $false,$true) {
            $report.Pipeline=$json | ConvertFrom-Json -AsHashtable:$table
            $p=$report.Pipeline
            Test-SHIRGate $report -StrictTelemetry | Should -BeTrue
            foreach ($key in 'KBps','Seconds','QueueSeconds','Bytes','BytesRead','FilesRead','FilesWritten') {
                $saved=$p.Copies[0].$key
                $p.Copies[0].$key=-1
                Test-SHIRGate $report -AllowPartial | Should -BeFalse -Because $key
                if ($key -eq 'KBps') {
                    (Test-SHIRPolicy $report $queue).State | Should -Be Unknown
                    (Get-SHIRServiceLevel $p $rule).State | Should -Be Unknown
                    (Test-SHIRPolicy $report $factory).State | Should -Be Pass
                    Export-SHIRReport $report "$TestDrive/throughput.html" Html -View Detailed
                    Get-Content "$TestDrive/throughput.html" -Raw | Should -Not -Match '-1 KB/s'
                }
                $p.Copies[0].$key=$saved
            }
            $p.SuccessPercent=0
            Test-SHIRGate $report -AllowPartial | Should -BeFalse
            $p.SuccessPercent=100
            $p.TimedCopies=0
            Test-SHIRGate $report -AllowPartial | Should -BeFalse
            $p.TimedCopies=1
            $p.WeightedBytesPerSecond=50000
            Test-SHIRGate $report -AllowPartial | Should -BeFalse
            Export-SHIRReport $report "$TestDrive/rate.html" Html -View Detailed
            Get-Content "$TestDrive/rate.html" -Raw | Should -Not -Match 'Weighted write rate'
            $p.WeightedBytesPerSecond=100/30
            Test-SHIRGate $report -StrictTelemetry | Should -BeTrue
        }
    }

    It 'preserves a fractional queue breach in the detailed report' {
        $copy.Output.durationInQueue.integrationRuntimeQueue=30.001
        $report.Pipeline=Get-SHIRPipelinePerformance @options
        (Test-SHIRPolicy $report $queue).State | Should -Be Breach
        Export-SHIRReport $report "$TestDrive/queue.html" Html -View Detailed
        $html=Get-Content "$TestDrive/queue.html" -Raw
        $html | Should -Match 'Queue</dt><dd>30[.]001 s'
        $html | Should -Match 'P95 queue 30[.]001 s'
    }

    It 'withholds contradictory counts from every redacted format without discarding independent counts' {
        $json=Get-SHIRPipelinePerformance @options | ConvertTo-Json -Depth 14
        foreach ($table in $false,$true) {
            $report.Pipeline=$json | ConvertFrom-Json -AsHashtable:$table
            $p=$report.Pipeline
            $p.SuccessfulCopies=50000
            foreach ($format in 'Json','Email','Markdown','Html') {
                Export-SHIRReport $report "$TestDrive/redacted.txt" $format -RedactIdentifiers
                $output=Get-Content "$TestDrive/redacted.txt" -Raw
                $output | Should -Not -Match 'Successful ?Copies|50,?000'
                $output | Should -Match 'Factory ?Runs'
            }
            $p.SuccessfulCopies=1
            $p.FactoryRuns=50000
            Export-SHIRReport $report "$TestDrive/redacted.txt" Json -RedactIdentifiers
            $output=Get-Content "$TestDrive/redacted.txt" -Raw | ConvertFrom-Json
            $output.FactoryRuns | Should -BeNullOrEmpty
            $output.SuccessfulCopies | Should -Be 1
        }
    }

    It 'withholds a malformed or missing basis and never counts a future queue breach' {
        $p = Get-SHIRPipelinePerformance @options
        $row = $p | ConvertTo-Json -Depth 14 | ConvertFrom-Json -AsHashtable
        $row.Remove('WindowBasis')
        foreach ($table in $true, $false) {
            $report.Pipeline = $row | ConvertTo-Json -Depth 14 | ConvertFrom-Json -AsHashtable:$table
            (Test-SHIRPolicy $report $queue).State | Should -Be Unknown
            (Test-SHIRPolicy $report $factory).State | Should -Be Unknown
            (Get-SHIRServiceLevel $report.Pipeline $rule).State | Should -Be Unknown
            Test-SHIRGate $report -StrictTelemetry | Should -BeFalse
            $report.Pipeline = $p | ConvertTo-Json -Depth 14 | ConvertFrom-Json -AsHashtable:$table
            $candidate = $report.Pipeline.Copies[0]
            $candidate.QueueSeconds = 31
            (Test-SHIRPolicy $report $queue).State | Should -Be Breach
            $candidate.StartUtc = $end
            $candidate.EndUtc = $end.AddMinutes(5)
            (Test-SHIRPolicy $report $queue).State | Should -Be Unknown
        }
    }

    It 'treats optional transfer field names identically in objects and JSON dictionaries' {
        $p = Get-SHIRPipelinePerformance @options
        foreach ($name in 'KBps','SuccessPercent','QueueSeconds','StartUtc') {
            $json = ($p | ConvertTo-Json -Depth 14).Replace('"' + $name + '"', '"' + $name.ToLowerInvariant() + '"')
            foreach ($table in $true,$false) {
                $report.Pipeline = $json | ConvertFrom-Json -AsHashtable:$table
                Test-SHIRGate $report -AllowPartial | Should -BeFalse -Because $name
                (Test-SHIRPolicy $report $queue).State | Should -Be Unknown -Because $name
            }
        }
    }

    It 'uses the same single-precision observation for native replay, saved duration and rate' {
        $copy.Output.copyDuration = [single]30.001
        $other = $copy.PSObject.Copy()
        $other.Output = $copy.Output | ConvertTo-Json -Depth 6
        $activities = @($copy, $other)
        $report.Pipeline = Get-SHIRPipelinePerformance @options
        $report.Pipeline.SuccessfulCopies | Should -Be 1
        Test-SHIRGate $report -StrictTelemetry | Should -BeTrue
        foreach ($table in $true,$false) {
            Test-SHIRGate ($report | ConvertTo-Json -Depth 16 | ConvertFrom-Json -AsHashtable:$table) -StrictTelemetry | Should -BeTrue
        }
    }

    It 'preserves legacy integer schedule IDs when activity IDs are present' {
        $legacy = @{
            ObservedRuns = @(@{RunId=1; Pipeline='send'; Status='Succeeded'; Start=$day; End=$day.AddHours(1)})
            Copies = @(@{RunId=1; ActivityRunId='one'; Status='Succeeded'; Role='Delivery'; FilesWritten=1})
        }
        foreach ($inputRow in $legacy, ($legacy | ConvertTo-Json -Depth 6 | ConvertFrom-Json)) {
            (Get-SHIRServiceLevel $inputRow $rule).State | Should -Be Met
            $inputRow.Copies += $inputRow.Copies[0]
            (Get-SHIRServiceLevel $inputRow $rule).State | Should -Be Unknown
        }
    }
}
