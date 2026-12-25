Describe 'Action adapter' {
    It 'validates mode and subscription and exports before enforcing severity' {
        $root = Split-Path $PSScriptRoot
        $sandbox = Join-Path $TestDrive action
        $null=New-Item "$sandbox/SHIRDoctor" -ItemType Directory -Force
        "@{RootModule='mock.psm1';ModuleVersion='1.0.0'}" | Set-Content "$sandbox/SHIRDoctor/SHIRDoctor.psd1"
        @'
function Get-AzContext { @{Subscription=@{Id='sub'}} }
function Invoke-SHIRDailyReport {param([switch]$IncludePipeline)
    if (!$IncludePipeline) {throw 'Missing pipeline request'}
    @{Complete=$true;Assessment=@{Health='Critical';Critical=@('Offline');Warnings=@();Cautions=@()}}
}
function Export-SHIRReport($report,$path,$format) { Set-Content -LiteralPath $path -Value $format }
function Test-SHIRGate {return $false}
'@ | Set-Content "$sandbox/SHIRDoctor/mock.psm1"
        $command = @'
$ErrorActionPreference='Stop'
$env:GITHUB_ACTION_PATH=$args[0]
$env:GITHUB_WORKSPACE=$args[0]
$env:GITHUB_OUTPUT=Join-Path $args[0] out.txt
$env:GITHUB_STEP_SUMMARY=Join-Path $args[0] summary.md
$env:SHIR_SUB=$args[1]
$env:SHIR_MODE=$args[2]
$env:SHIR_OUTPUT_DIRECTORY=$args[3]
$env:SHIR_GATE='Critical'
$env:SHIR_FORMAT='All'
$env:SHIR_INCLUDE_PIPELINES='true'
$env:SHIR_INCLUDE_GUEST_METRICS='false'
& $args[4]
'@
        $command | Set-Content "$sandbox/entry.ps1"
        foreach ($case in @('other','Report','wrong'),@('sub','Report','../invalid'),@('sub','Gate','blocked'),@('sub','Report','ok')) {
            $null = & pwsh -NoProfile -File "$sandbox/entry.ps1" $sandbox $case[0] $case[1] $case[2] "$root/action.ps1" 2>&1
            $LASTEXITCODE | Should -Be ([int]($case[2] -ne 'ok'))
        }
        (Get-ChildItem "$sandbox/blocked").Count | Should -Be 3
        (Get-ChildItem "$sandbox/ok").Count | Should -Be 3
        Get-Content "$sandbox/out.txt" | Should -Contain 'health=Critical'
    }
}
