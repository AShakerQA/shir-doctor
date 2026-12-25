Describe 'Daily report v2 contract' {
    BeforeEach {
        $schema=Join-Path $PSScriptRoot ../SHIRDoctor/daily.schema.json
        $params=@{ResourceGroupName='rg';DataFactoryName='factory';IntegrationRuntimeName='runtime';Context=@{Subscription=@{Id=[guid]::NewGuid()}}}
    }
    It 'exports a partial runtime-only report without credentials' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { throw 'sensitive' }
        $r=Invoke-SHIRDailyReport @params
        $json=$r | ConvertTo-Json -Depth 16
        Test-Json -Json $json -SchemaFile $schema | Should -BeTrue
        $json | Should -Not -Match 'sensitive|DefaultProfile'
        $r.Complete=$true
        Test-Json -Json ($r|ConvertTo-Json -Depth 16) -SchemaFile $schema -ErrorAction SilentlyContinue | Should -BeFalse
    }
    It 'normalises transfer counts and emits all three formats' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            switch ($Command) {
                Get-AzDataFactoryV2PipelineRun { [pscustomobject]@{RunId='id';Status='Succeeded'} }
                Get-AzDataFactoryV2ActivityRun {
                    @{ActivityType='Copy';Status='Succeeded';Output=@{effectiveIntegrationRuntime='runtime';filesRead=2;filesWritten=0;dataRead=1024;dataWritten=32}}
                    @{ActivityType='Copy';Status='Succeeded';Output=@{effectiveIntegrationRuntime='runtime'}}
                }
                Invoke-AzOperationalInsightsQuery { @{Results=@(@{Signal='Disk';Volume='C:';MinimumMB=5;Samples=1400})} }
                default { throw 'no data' }
            }
        }
        $r=Invoke-SHIRDailyReport @params -VMName vm -IncludePipeline -IncludeCapacityAnalysis -History @() -IncludeGuestMetrics -WorkspaceId ([guid]::NewGuid())
        $r.Pipeline.TransferTotals.FilesWritten.Total | Should -Be 0
        $r.Pipeline.TransferTotals.FilesWritten.Observed | Should -Be 1
        $r.Pipeline.TransferTotals.BytesRead.Total | Should -Be 1024
        $r.Pipeline.SuccessfulCopies | Should -Be 2
        $r.Pipeline.LargestCopies[0].Bytes | Should -Be 32
        foreach ($format in 'Html','Markdown','Json') { Export-SHIRReport $r "$TestDrive/report.$format" $format }
        Get-Content "$TestDrive/report.Markdown" -Raw | Should -Match 'Factory activity'
        Get-Content "$TestDrive/report.Html" -Raw | Should -Match 'Successful transfers'
        $json=Get-Content "$TestDrive/report.Json" -Raw
        Test-Json -Json $json -SchemaFile $schema | Should -BeTrue
        ($json | ConvertFrom-Json).Requested.History | Should -BeTrue
    }
}
Describe 'Sanitised failure reasons' {
    InModuleScope SHIRDoctor {
        It 'classifies <status> without passing through error payloads' -ForEach @(
            @{status=403;expected='AccessDenied'},@{status=401;expected='Unauthenticated'},
            @{status=404;expected='NotFound'},@{status=429;expected='Throttled'},
            @{status=503;expected='ServiceError'},@{status=504;expected='Timeout'}
        ) {
            Mock Start-Sleep {}
            function Get-AzMetric {
                param($DefaultProfile)
                $ex=[Exception]::new('sensitive')
                $ex | Add-Member -NotePropertyName Response -NotePropertyValue @{StatusCode=$status}
                throw $ex
            }
            $result=Get-SHIRMetric rg adf ir -Context @{Subscription=@{Id='mock'}}
            $result[0].ErrorCode | Should -Be $expected
            $result | ConvertTo-Json | Should -Not -Match 'sensitive'
        }
    }
}
