Describe 'Action adapter' {
    BeforeAll {
        $root = Split-Path $PSScriptRoot
        $sandbox = Join-Path $TestDrive action
        $null=New-Item "$sandbox/SHIRDoctor" -ItemType Directory -Force
        "@{RootModule='mock.psm1';ModuleVersion='1.0.0'}" | Set-Content "$sandbox/SHIRDoctor/SHIRDoctor.psd1"
        @'
function Get-AzContext {
    if ($env:SHIR_SUB -eq 'missing') { throw [System.Management.Automation.CommandNotFoundException]::new('private-canary') }
    if ($env:SHIR_SUB -eq 'broken') { throw 'private-canary' }
    @{Subscription=@{Id='sub'}}
}
function Invoke-SHIRDailyReport {param([switch]$IncludePipeline)
    if (!$IncludePipeline) {throw 'Missing pipeline request'}
    if ($script:collected) {throw 'Repeated collection'}
    $script:collected = $true
    $brief = @{Confidence='Complete'; Comparison='Comparable'; Recurring=@('SHIR004'); Changes=@('Peak queue +2')
        Priorities=@(@{Level='Critical';Title="title`n</details><img>"; Action='[link](url) @everyone'})}
    @{Brief=$brief;Complete=$true;Assessment=@{Health='Critical';Critical=@('Offline');Warnings=@();Cautions=@()}}
}
function Export-SHIRReport($report, $path, $format, [switch]$RedactIdentifiers, $View, $PrintStyle) {
    $value = if ($format -eq 'Html') { "$format $View $PrintStyle" } else { $format }
    Set-Content -LiteralPath $path -Value $value
}
function Test-SHIRGate {return $false}
'@ | Set-Content "$sandbox/SHIRDoctor/mock.psm1"
        $command = @'
param($Workspace, $Entry, $Subscription, $Mode, $Folder, $Format, $Style, $Email)

$ErrorActionPreference='Stop'
Get-ChildItem Env:SHIR_* | Remove-Item
$env:GITHUB_ACTION_PATH=$env:GITHUB_WORKSPACE=$Workspace
$env:GITHUB_OUTPUT=Join-Path $Workspace out.txt
$env:GITHUB_STEP_SUMMARY=Join-Path $Workspace summary.md
$env:SHIR_SUB=$Subscription
$env:SHIR_MODE=$Mode
$env:SHIR_OUTPUT_DIRECTORY=$Folder
$env:SHIR_GATE='Critical'
$env:SHIR_FORMAT=$Format
$env:SHIR_INCLUDE_PIPELINES='true'
$env:SHIR_INCLUDE_GUEST_METRICS='false'
if ($Style) { $env:SHIR_PRINT_STYLE=$Style }
if ($Email) { $env:SHIR_INCLUDE_EMAIL_REPORT=$Email }
& $Entry
'@
        $command | Set-Content "$sandbox/entry.ps1"

        function Invoke-TestAction($Folder, $Mode='Report', $Subscription='sub', $Format='All', $Style, $Email) {
            $inputs = $sandbox, "$root/action.ps1", $Subscription, $Mode, $Folder, $Format, "$Style", "$Email"
            $log = & pwsh -NoProfile -File "$sandbox/entry.ps1" @inputs 2>&1 | Out-String
            @{ Code=$LASTEXITCODE; Log=$log }
        }
    }

    It 'reports the context dependency without leaking runner errors' {
        $missing = Invoke-TestAction absent -Subscription missing
        $missing.Code | Should -Be 1
        $missing.Log | Should -Match 'Install Az.Accounts'
        $missing.Log | Should -Not -Match 'private-canary'
        $broken = Invoke-TestAction fault -Subscription broken
        $broken.Code | Should -Be 1
        $broken.Log | Should -Match 'Unable to read the Azure context'
        $broken.Log | Should -Not -Match 'private-canary'
    }

    It 'rejects the wrong subscription and unsafe output directories' {
        $wrong = Invoke-TestAction wrong -Subscription other
        $wrong.Code | Should -Be 1
        $wrong.Log | Should -Match 'Check Azure login'
        $unsafe = Invoke-TestAction '../invalid'
        $unsafe.Code | Should -Be 1
        $unsafe.Log | Should -Match 'Invalid directory name'
    }

    It 'exports the dashboard and optional email before enforcing the health gate' {
        $run = Invoke-TestAction blocked -Mode Gate -Style Branded -Email true
        $run.Code | Should -Be 1
        $run.Log | Should -Match 'Review health summary'
        (Get-ChildItem "$sandbox/blocked").Count | Should -Be 4
        Get-Content "$sandbox/blocked/shir-doctor.html" | Should -Be 'Html Compact Branded'
        Get-Content "$sandbox/blocked/shir-doctor-email.html" | Should -Be 'Email'
        Get-Content "$sandbox/out.txt" | Should -Contain 'health=Critical'
        $summary = Get-Content "$sandbox/summary.md" -Raw
        $summary | Should -Match '(?s)Recurring.*SHIR004.*Peak queue.*title &lt;/details&gt;&lt;img&gt;'
        $summary | Should -Not -Match '<img>|\[link\]|@everyone'
    }

    It 'keeps plain print and three files by default' {
        $run = Invoke-TestAction ok
        $run.Code | Should -Be 0 -Because $run.Log
        (Get-ChildItem "$sandbox/ok").Count | Should -Be 3
        Get-Content "$sandbox/ok/shir-doctor.html" | Should -Be 'Html Compact Plain'
        "$sandbox/ok/shir-doctor-email.html" | Should -Not -Exist
    }

    It 'supports an email alongside JSON without forcing the HTML dashboard' {
        $run = Invoke-TestAction data -Format Json -Style Plain -Email true
        $run.Code | Should -Be 0 -Because $run.Log
        (Get-ChildItem "$sandbox/data").Count | Should -Be 2
        Get-Content "$sandbox/data/shir-doctor.json" | Should -Be 'Json'
        Get-Content "$sandbox/data/shir-doctor-email.html" | Should -Be 'Email'
    }

    It 'does not accept email as a substitute for the primary format' {
        $run = Invoke-TestAction rejected -Format Email
        $run.Code | Should -Be 1
        $run.Log | Should -Match 'Invalid format'
        "$sandbox/rejected" | Should -Not -Exist
    }
}
