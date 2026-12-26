Describe 'Explicit resource selection' {
    It 'rejects ambiguous targets before Azure reads' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {}
        $ctx = @{Subscription = @{Id = 's'}}
        { Get-SHIRInventory 'rg*' $ctx } | Should -Throw '*explicit Group*'
        { Get-SHIRNode rg '../f' ir $ctx } | Should -Throw '*explicit Factory*'
        { Invoke-SHIRDailyReport rg f "ir`n" -Context $ctx } | Should -Throw '*explicit Runtime*'
        { Invoke-SHIRDailyReport rg f ir -Context $ctx -VMName 'vm?' } | Should -Throw '*explicit VM*'
        { Invoke-SHIRDailyReport rg f ir -Context $ctx -NodeVMMap @{'n/*'='vm'} } | Should -Throw '*explicit Node*'
        { Get-SHIRAudit @{Target='s/rg/f/extra'} $ctx } | Should -Throw '*target*'
        { Get-SHIRVMHealth rg '..' -Context $ctx } | Should -Throw '*explicit VM*'
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -Exactly -Times 0
    }

    It 'never uses a malformed run identifier for the follow-up query' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { @{RunId='private-canary/extra'} }
        { Get-SHIRPipelinePerformance rg f ir -Context @{} } | Should -Throw 'Pipeline aggregation failed.*'
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -Exactly -Times 1
    }
}

Describe 'Pipeline evidence limits' {
    InModuleScope SHIRDoctor {
        It 'allows a full page but rejects overflow without returning partial data' {
            function Get-AzDataFactoryV2PipelineRun { 1..4 }
            $ctx = @{Subscription = @{Id = 's'}}
            @(Invoke-SHIRRead Get-AzDataFactoryV2PipelineRun @{} $ctx -MaxResults 4).Count | Should -Be 4
            $received = [Collections.Generic.List[int]]::new()
            $failureCode = $null
            try {
                Invoke-SHIRRead Get-AzDataFactoryV2PipelineRun @{} $ctx -MaxResults 3 |
                    ForEach-Object { $received.Add($_) }
            }
            catch { $failureCode = Get-SHIRFailureCode $_ }
            $failureCode | Should -Be EvidenceLimit
            $received.Count | Should -Be 0
        }

        It 'keeps the factory counts and stops inspection when the activity budget is exceeded' {
            Mock Invoke-SHIRRead {
                if ($Command -like '*PipelineRun') {
                    foreach ($id in 'a','b','c') { [pscustomobject]@{RunId=$id; Status='Succeeded'} }
                }
                elseif ($MaxResults -eq 20000) { @{ActivityType='Lookup'} }
                else {
                    $failure = [InvalidOperationException]::new('private-canary')
                    $failure.Data['SHIRCode'] = 'EvidenceLimit'
                    throw $failure
                }
            }
            $result = Get-SHIRPipelinePerformance rg f ir -Context @{}
            $result.FactoryRuns | Should -Be 3
            $result.RunsInspected | Should -Be 1
            $result.RunsFailedToInspect | Should -Be 1
            $result.RunsNotSelected | Should -Be 1
            $result.InspectionErrors.EvidenceLimit | Should -Be 1
            $result.Incomplete | Should -BeTrue
            Should -Invoke Invoke-SHIRRead -Exactly -Times 3
        }

        It 'discards oversized and deeply nested copy output' {
            foreach ($text in ('x' * (1MB + 1)), (('[' * 34) + '0' + (']' * 34))) {
                $item = ConvertTo-SHIRCopyObservation @{Output=$text} @{} ir @{}
                $item.Incomplete | Should -BeTrue
                $item.Copy | Should -BeNullOrEmpty
            }
        }
    }
}

Describe 'Offline report and configuration boundaries' {
    It 'keeps provider labels on one Markdown line without raw markup' {
        $report = @{
            Runtime = 'ir'
            EndUtc = [datetime]::UtcNow
            Nodes = @(@{ Status = "offline`n<test> [label]" })
            Assessment = @{ Health = 'Warning' }
        }
        Export-SHIRReport $report "$TestDrive/report.md" Markdown
        $body = Get-Content "$TestDrive/report.md" -Raw
        $body | Should -Match 'offline &lt;test&gt; &#91;label&#93;'
        $body | Should -Not -Match '<test>|\[label\]'
    }

    It 'rejects repeated configuration keys, oversized files and invalid encoding' {
        $path = Join-Path $TestDrive 'health.json'
        $json = Get-Content "$PSScriptRoot/../examples/health.json" -Raw
        $json.Replace('"Schema"', '"Schema":1,"Schema"') | Set-Content $path
        { Import-SHIRConfiguration $path } | Should -Throw 'Invalid SHIRDoctor schema 1 configuration.'
        (' ' * 64KB + $json) | Set-Content $path
        { Import-SHIRConfiguration $path } | Should -Throw '*configuration*'
        [IO.File]::WriteAllBytes($path, [byte[]]@(0xff, 0xff))
        { Import-SHIRConfiguration $path } | Should -Throw '*configuration*'
    }

    It 'indexes only requested pipelines and preserves schedule order and counts' {
        $rows = foreach ($name in 'a', 'B', 'c', 'b') { [pscustomobject]@{ Pipeline=$name; Status='Failed' } }
        $targets = @(@{name='b'; expectedRuns=2}, @{name='A'; expectedRuns=1})
        $result = @(Get-SHIRServiceLevel @{ObservedRuns=$rows} $targets)
        $result.Pipeline | Should -Be @('b','A')
        $result.Observed | Should -Be @(2,1)
    }
}
