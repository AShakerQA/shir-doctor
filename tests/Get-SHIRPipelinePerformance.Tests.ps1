Describe 'Get-SHIRPipelinePerformance' {
    It 'isolates runtimes, omits sensitive inputs and preserves zero values' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -like '*PipelineRun') { [pscustomobject]@{Status = 'Failed'; RunId = 'a' } }
            else {
                foreach ($ir in 'ir1', 'ir2') {
                    @{ActivityType = 'Copy'; Output = @{effectiveIntegrationRuntime = $ir; throughput = 0; secret = 'sensitive' } }
                }
                @{ActivityType = 'Copy'; Output = $null }
            }
        }
        $r = Get-SHIRPipelinePerformance rg adf ir1 -Context @{}
        $r.FactoryFailures | Should -Be 1
        $r.Incomplete | Should -BeTrue
        $r.Copies.Count | Should -Be 1
        $r.MeanKBps | Should -Be 0
        $r | ConvertTo-Json -Depth 5 | Should -Not -Match sensitive
    }
    It 'handles Newtonsoft activity outputs returned by Az.DataFactory' {
        Add-Type -Path (Join-Path $PSHOME 'Newtonsoft.Json.dll')
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -like '*PipelineRun') {
                [pscustomobject]@{Status = 'Succeeded'; RunId = 'a'; PipelineName = 'copy' }
            }
            else {
                $json = '{"effectiveIntegrationRuntime":"ir1 (UK South)","throughput":12.5,"dataWritten":4096,"copyDuration":0,"durationInQueue":{"integrationRuntimeQueue":0}}'
                [pscustomobject]@{ActivityType = 'Copy'; Status = 'Succeeded'; Output = [Newtonsoft.Json.Linq.JObject]::Parse($json) }
            }
        }
        $result = Get-SHIRPipelinePerformance rg adf ir1 -Context @{}
        $result.Incomplete | Should -BeFalse
        $result.Copies.Count | Should -Be 1
        $result.MeanKBps | Should -Be 12.5
        $copy = ($result | ConvertTo-Json -Depth 10 | ConvertFrom-Json).Copies[0]
        $copy.KBps | Should -Be 12.5
        $copy.Bytes | Should -Be 4096
        $copy.Seconds | Should -Be 0
        $copy.QueueSeconds | Should -Be 0
    }
    It 'preserves missing fields and flags unattributed Newtonsoft outputs' {
        Add-Type -Path (Join-Path $PSHOME 'Newtonsoft.Json.dll')
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -like '*PipelineRun') {
                [pscustomobject]@{Status='Succeeded';RunId='a'}
            } else {
                foreach ($json in '{"effectiveIntegrationRuntime":"ir1"}', '{"throughput":0}') {
                    [pscustomobject]@{ActivityType='Copy';Output=[Newtonsoft.Json.Linq.JObject]::Parse($json)}
                }
            }
        }
        $result = Get-SHIRPipelinePerformance rg adf ir1 -Context @{}
        $result.Incomplete | Should -BeTrue
        $result.Copies.Count | Should -Be 1
        $result.Copies[0].KBps | Should -BeNullOrEmpty
        $result.Copies[0].Bytes | Should -BeNullOrEmpty
        $result.Copies[0].QueueSeconds | Should -BeNullOrEmpty
        $result.MeanKBps | Should -BeNullOrEmpty
    }
    It 'counts factory failures and marks failed unattributed copies incomplete' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -like '*PipelineRun') {
                [pscustomobject]@{Status='Failed';RunId='failed';PipelineName='failed'}
                [pscustomobject]@{Status='Succeeded';RunId='other';PipelineName='other'}
            } elseif ($Arguments.PipelineRunId -eq 'failed') {
                [pscustomobject]@{ActivityType='Copy';Status='Failed';Output=@{effectiveIntegrationRuntime='ir1'};Error=@{failureType='UserError'}}
                [pscustomobject]@{ActivityType='Copy';Status='Failed';Output=$null}
            }
        }
        $result = Get-SHIRPipelinePerformance rg adf ir1 -Context @{}
        $result.FactoryRuns | Should -Be 2
        $result.FactoryFailures | Should -Be 1
        $result.RunsInspected | Should -Be 2
        $result.Incomplete | Should -BeTrue
        $result.Copies.Count | Should -Be 1
        $result.Copies[0].Status | Should -Be Failed
        $result.Copies[0].FailureType | Should -Be UserError
    }
}
