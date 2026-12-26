Describe 'Report security boundaries' {
    InModuleScope SHIRDoctor {
        It 'pins the reviewed Azure read operations' {
            $approved=@('Get-AzDataCollectionRuleAssociation',
                'Get-AzDataFactoryV2Pipeline',
                'Get-AzDataFactoryV2Dataset',
                'Get-AzDataFactoryV2LinkedService',
                'Get-AzDataFactoryV2Trigger',
                'Get-AzActivityLog',
                'Get-AzVMExtension',
                'Invoke-AzOperationalInsightsQuery',
                'Get-AzDiagnosticSetting',
                'Get-AzMetricAlertRuleV2',
                'Get-AzDataFactoryV2PipelineRun',
                'Get-AzDataFactoryV2ActivityRun',
                'Get-AzDataFactoryV2',
                'Get-AzDataFactoryV2IntegrationRuntime',
                'Get-AzDataFactoryV2IntegrationRuntimeMetric',
                'Get-AzMetric',
                'Get-AzVM')
            $contract=(Get-Command Invoke-SHIRRead).Parameters.Command.Attributes | Where-Object { $_ -is [Management.Automation.ValidateSetAttribute] }
            Compare-Object $approved $contract.ValidValues | Should -BeNullOrEmpty
            { Invoke-SHIRRead Set-AzVM @{} @{} } | Should -Throw
        }
        It 'rejects nonnumeric, fractional count and nonfinite measurements' {
            foreach ($value in $false,'2',@(1),@{},-1,0.5,[double]::NaN,[double]::PositiveInfinity) {
                Test-SHIRMeasurement $value -Whole | Should -BeFalse
            }
            Test-SHIRMeasurement 0.5 | Should -BeTrue
        }
    }
    It 'checks module inventory and dispatch boundaries for the report and action' {
        $root=Split-Path $PSScriptRoot
        $module="$root/SHIRDoctor"
        $scripts=Get-ChildItem $module -Recurse -File -Filter '*.ps1' -Force
        $inventory=(Select-String -Path "$module/SHIRDoctor.psm1" -Pattern "^    '(.+\.ps1)'$").Matches | ForEach-Object { $_.Groups[1].Value }
        $actual=$scripts | ForEach-Object { "$($_.Directory.Name)/$($_.Name)" }
        Compare-Object $actual $inventory -CaseSensitive | Should -BeNullOrEmpty
        $violations=foreach ($file in @($scripts)+(Get-Item "$root/action.ps1","$module/SHIRDoctor.psm1")) {
            $ast=[Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$null,[ref]$null)
            foreach ($call in $ast.FindAll({param($n) $n -is [Management.Automation.Language.CommandAst]},$true)) {
                $name=$call.GetCommandName() -replace '^.*\\',''
                if (!$name) {
                    $key=$file.Name+'/'+$call.CommandElements[0].Extent.Text
                    if ($key -notin 'Azure.ps1/$Command','Host.ps1/$Query','SHIRDoctor.psm1/$source.FullName') { $key }
                } elseif (($name -match '-Az' -and $name -ne 'Get-AzContext') -or
                    $name -in 'Send-SHIRDigest','Invoke-WebRequest','Invoke-Expression','Start-Process','curl','wget','az','iwr','irm','iex' -or
                    ($name -eq 'Invoke-RestMethod' -and $file.Name -ne 'Send-SHIRDigest.ps1')) { $name }
            }
        }
        $violations | Should -BeNullOrEmpty
    }
    It 'discards invalid copy values without exposing them through aggregation or exports' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -like '*PipelineRun') { [pscustomobject]@{RunId='a';Status='Succeeded'} }
            else {
                @{ActivityType='Copy';Status='Succeeded';Output=@{effectiveIntegrationRuntime='ir'
                    filesRead='canary';dataRead=@{message='canary'};filesWritten=1.5;dataWritten=0
                    throughput=$true;copyDuration=2.5;durationInQueue=@{integrationRuntimeQueue=-2}}}
                @{ActivityType='Copy';Output='[{"effectiveIntegrationRuntime":"ir","dataWritten":999}]'}
            }
        }
        $p=Get-SHIRPipelinePerformance rg adf ir -Context @{} -ErrorAction Stop
        $p.Incomplete | Should -BeTrue
        $p.Copies.Count | Should -Be 1
        $p.Copies[0].Seconds | Should -Be 2.5
        $p.Copies[0].Bytes | Should -Be 0
        foreach ($field in 'FilesRead','FilesWritten','BytesRead','KBps','QueueSeconds') {
            $p.Copies[0].$field | Should -BeNullOrEmpty
        }
        foreach ($format in 'Json','Html','Markdown') {
            Export-SHIRReport @{Pipeline=$p;Assessment=@{};EndUtc=[datetime]::UtcNow} "$TestDrive/test" $format
            Get-Content "$TestDrive/test" -Raw | Should -Not -Match canary
        }
    }
    It 'sanitises unexpected aggregation failures' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor { @{PipelineName='p';Status='Succeeded';RunEnd='private-canary'} }
        { Get-SHIRPipelinePerformance rg adf ir -Context @{} } | Should -Throw -ExpectedMessage 'Pipeline aggregation failed. Check the returned activity and run data.'
    }
    It 'drops malformed node counts and retains a legitimate zero' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            @{Nodes=@([pscustomobject]@{NodeName='n';ConcurrentJobsRunning=0;ConcurrentJobsLimit='canary'})}
        }
        $node=Get-SHIRNode rg adf ir -Context @{}
        $node.Jobs | Should -Be 0
        $node.Limit | Should -BeNullOrEmpty
    }
    It 'accepts invariant workspace numbers and isolates corrupt data' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Arguments.Query -like 'Perf*') { return @{Results=@(@{Signal='Memory';MinimumMB='1.5';Samples='1440'})} }
            @{Results=@(@{Signal='Disk';MinimumMB='canary';Samples=1})}
        }
        $g=Get-SHIRGuestHealth rg vm -WorkspaceId ([guid]::NewGuid()) -Context @{Subscription=@{Id=[guid]::NewGuid()}}
        $g.Counters[0].MinimumMB | Should -Be 1.5
        $g.Sources.InsightsMetrics | Should -Be QueryFailed
        $g | ConvertTo-Json -Depth 6 | Should -Not -Match canary
    }
    It 'limits scoped alert queries to one factory group and rejects fleet combinations' {
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {}
        $ctx=@{Subscription=@{Id='s'}}
        $null=Get-SHIRAudit @{Target='s/group/factory'} $ctx -FactoryGroupAlertsOnly
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -Exactly -Times 1 -ParameterFilter {
            $Command -eq 'Get-AzMetricAlertRuleV2' -and $Arguments.ResourceGroupName -eq 'group'
        }
        { Invoke-SHIRDailyReport rg f ir -Context $ctx -IncludeAudit -FactoryGroupAlertsOnly -FleetTargets @(@{factory='other'}) } | Should -Throw '*one explicit*'
    }
    It 'refuses linked destinations and history directories' -Skip:$IsWindows {
        Set-Content "$TestDrive/real" 'original'
        $null=New-Item -ItemType SymbolicLink -Path "$TestDrive/link" -Target "$TestDrive/real"
        { Export-SHIRReport @{} "$TestDrive/link" } | Should -Throw '*Linked*'
        Get-Content "$TestDrive/real" | Should -Be original
        $null=New-Item -ItemType SymbolicLink -Path "$TestDrive/folder" -Target "$TestDrive"
        { Import-SHIRHistory "$TestDrive/folder" } | Should -Throw '*Linked*'
        Remove-Item "$TestDrive/folder"
    }
}
