Describe 'Recovery evidence' {
    It 'distinguishes observed reruns from activity retries and missing attempts' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -like '*PipelineRun') {
                foreach ($n in 1,2) {
                    [pscustomobject]@{RunGroupId='g';PipelineName='p';RunId="r$n";IsLatest=($n -eq 2)
                        RunStart=$Arguments.LastUpdatedAfter.AddMinutes($n);RunEnd=$Arguments.LastUpdatedAfter.AddMinutes($n+1)
                        Status=$(if ($n -eq 1) {'Failed'} else {'Succeeded'})}
                }
            } elseif ($Command -like '*ActivityRun') {
                foreach ($attempt in '1','0',$null) {
                    [pscustomobject]@{ActivityType='Copy';RetryAttempt=$attempt;Output=@{effectiveIntegrationRuntime='ir'}}
                }
            } else { throw 'offline' }
        }
        $r=Invoke-SHIRDailyReport rg f ir -Context @{Subscription=@{Id='s'}} -IncludePipeline -EndUtc '2026-01-16T00:00:00Z'
        $r.Recovery.Recovered | Should -Be 1
        $r.Recovery.Groups[0].SpanSeconds | Should -Be 120
        $r.Recovery.CopiesWithoutAttempt | Should -Be 2
        $r.Recovery.RetryObservations.Count | Should -Be 2
        Export-SHIRReport $r "$TestDrive/report.html" Html
        Get-Content "$TestDrive/report.html" -Raw | Should -Match 'Recovered'
    }
    InModuleScope SHIRDoctor {
        It 'requires a known latest run' {
            $p=@{ObservedRuns=@(foreach ($i in 1,2) { [pscustomobject]@{RunId=$i;GroupId='g';Start=[datetime]::UtcNow.Date.AddHours($i);Status='Failed'} })}
            (Get-SHIRRecovery $p).Groups[0].State | Should -Be Unknown
        }
    }
}
