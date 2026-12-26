Describe 'Sanitised failure hints' {
    It 'classifies only and counts repeated failures across inspected factory runs' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -like '*PipelineRun') {
                [pscustomobject]@{PipelineName='transfer';RunId='a';Status='Succeeded';RunEnd='2026-01-01T01:00:00Z'}
                [pscustomobject]@{PipelineName='transfer';RunId='b';Status='Failed'}
            } else {
                [pscustomobject]@{ActivityName='send';ActivityType='Copy';Status='Failed'
                    Output=@{effectiveIntegrationRuntime='ir'};Error=@{message='Access denied token_xyz';failureType='token_xyz'}}
            }
        }
        $r=Get-SHIRPipelinePerformance rg adf ir -Context @{}
        $r.FailureDiagnostics[0].Occurrences | Should -Be 2
        $r.FailureDiagnostics[0].Category | Should -Be Access
        $r.FailureDiagnostics[0].LastPipelineSuccessUtc.Hour | Should -Be 1
        ($r | ConvertTo-Json -Depth 12) | Should -Not -Match 'token_xyz'
    }
    InModuleScope SHIRDoctor {
        It 'handles JSON and unknown messages' {
            (Get-SHIRFailureHint '{"message":"Login failed"}').Category | Should -Be Authentication
            (Get-SHIRFailureHint 'not json').Category | Should -Be Unknown
            (Get-SHIRFailureHint @{message='disk full'}).Category | Should -Be Storage
            (Get-SHIRFailureHint @{errorCode='ConnectionTimedOut'}).Category | Should -Be Timeout
            (Get-SHIRFailureHint @{message='connection refused'}).Category | Should -Be Connectivity
        }
    }
}
