Describe 'Daily reporting contracts' {
    InModuleScope SHIRDoctor {
        It 'requires exactly 95 percent of whole-minute windows' {
            Get-SHIRMinimumSampleCount 1 | Should -Be 57
            Get-SHIRMinimumSampleCount 24 | Should -Be 1368
            Get-SHIRMinimumSampleCount 168 | Should -Be 9576
        }

        It 'distinguishes another runtime from missing attribution' {
            $activity = @{Output = @{effectiveIntegrationRuntime = 'other'}}
            $other = ConvertTo-SHIRCopyObservation $activity @{} 'primary' @{}
            $other.Incomplete | Should -BeFalse
            $other.Copy | Should -BeNullOrEmpty
            $activity.Output.effectiveIntegrationRuntime = '  '
            $unknown = ConvertTo-SHIRCopyObservation $activity @{} 'primary' @{}
            $unknown.Incomplete | Should -BeTrue
            $unknown.Copy | Should -BeNullOrEmpty
        }
    }

    It 'keeps the operator guides and their relative links reachable' {
        $root = Split-Path $PSScriptRoot
        $pages = Get-Item "$root/README.md", "$root/docs/*.md"
        foreach ($page in $pages) {
            $markdown = Get-Content -LiteralPath $page.FullName -Raw
            foreach ($link in [regex]::Matches($markdown, '\]\(([^)#]+)(?:#[^)]*)?\)')) {
                $path = $link.Groups[1].Value
                if ($path -match '^https?://') { continue }
                Join-Path $page.DirectoryName $path | Should -Exist
            }
        }
    }
}

Describe 'Action configuration privacy' {
    It 'rejects malformed JSON without logging the input' {
        $root = Split-Path $PSScriptRoot
        @'
Get-ChildItem Env:SHIR_* | Remove-Item
function Get-AzContext { @{Subscription = @{Id = 'demo'}} }
$env:GITHUB_ACTION_PATH = $args[0]
$env:SHIR_SUB = 'demo'
$env:SHIR_MODE = 'Report'
$env:SHIR_GATE = 'Critical'
$env:SHIR_FORMAT = 'All'
$env:RUNNER_TEMP = $PSScriptRoot
$env:SHIR_INCLUDE_PIPELINES = $env:SHIR_INCLUDE_GUEST_METRICS = 'false'
$env:SHIR_POLICY = '{"sensitive-canary":invalid}'
& (Join-Path $args[0] action.ps1)
'@ | Set-Content "$TestDrive/config.ps1"
        $log = & pwsh -NoProfile -File "$TestDrive/config.ps1" $root 2>&1 | Out-String
        $LASTEXITCODE | Should -Not -Be 0
        $log | Should -Match 'Invalid JSON for Policy'
        $log | Should -Not -Match 'sensitive-canary'
    }
}

Describe 'Single-factory alert scope' {
    BeforeEach {
        $context = @{Subscription = @{Id = 'sub'}}
        Mock Invoke-SHIRRead -ModuleName SHIRDoctor {
            if ($Command -eq 'Get-AzMetricAlertRuleV2') { throw 'denied' }
        }
    }

    It 'never retries a denied group query at subscription scope' {
        $configuration = Test-SHIRConfiguration rg factory ir -Context $context -FactoryGroupAlertsOnly
        $configuration.AlertRules.Status | Should -Be Unknown
        $audit = Get-SHIRAudit @{Target = 'sub/rg/factory'} $context -FactoryGroupAlertsOnly
        ($audit | Where-Object Check -EQ Alerts).State | Should -Be Unknown
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -Times 2 -Exactly -ParameterFilter {
            $Command -eq 'Get-AzMetricAlertRuleV2' -and $Arguments.ResourceGroupName -eq 'rg'
        }
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -Times 0 -Exactly -ParameterFilter {
            $Command -eq 'Get-AzMetricAlertRuleV2' -and !$Arguments.ResourceGroupName
        }
    }

    It 'rejects wildcard groups before any read' {
        { Test-SHIRConfiguration 'rg*' f ir -Context $context -FactoryGroupAlertsOnly } | Should -Throw '*single resource group*'
        { Get-SHIRAudit @{Target = 'sub/rg?/f'} $context -FactoryGroupAlertsOnly } | Should -Throw '*single resource group*'
        Should -Invoke Invoke-SHIRRead -ModuleName SHIRDoctor -Times 0 -Exactly
    }
}
