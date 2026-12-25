$ErrorActionPreference = 'Stop'
Import-Module Pester -RequiredVersion 5.7.1
Import-Module PSScriptAnalyzer -RequiredVersion 1.24.0
$manifest = Test-ModuleManifest ./SHIRDoctor/SHIRDoctor.psd1
if (!(Select-String -SimpleMatch "## $($manifest.Version)" -Path CHANGELOG.md)) { throw 'Missing release entry' }
$issues = Invoke-ScriptAnalyzer -Path SHIRDoctor -Recurse -Severity Error,Warning
$issues = @($issues) + @(Invoke-ScriptAnalyzer -Path ./action.ps1 -Severity Error,Warning)
if ($issues) { $issues | Format-Table -AutoSize; throw 'Static analysis failed' }
Import-Module ./SHIRDoctor/SHIRDoctor.psd1 -Force
$config = New-PesterConfiguration
$config.Run.Path = './tests'
$config.Run.PassThru = $true
$config.CodeCoverage.Enabled = $true
$config.CodeCoverage.Path = './SHIRDoctor/*/*.ps1'
$config.CodeCoverage.OutputPath = 'TestResults.xml'
$config.CodeCoverage.CoveragePercentTarget = 95
$result = Invoke-Pester -Configuration $config
if ($result.Result -ne 'Passed' -or !$result.PassedCount -or $result.CodeCoverage.CoveragePercent -lt 95) { throw 'Test or coverage gate failed' }
$target = "./dist/SHIRDoctor/$($manifest.Version)"
if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
New-Item -ItemType Directory -Path $target -Force | Out-Null
Copy-Item ./SHIRDoctor/* $target -Recurse -Force
Import-Module "$target/SHIRDoctor.psd1" -Force
$schemaPath = Join-Path $target 'daily.schema.json'
if (!(Test-Path -LiteralPath $schemaPath)) { throw 'Packaged daily schema missing' }
$commands = @(Get-Command -Module SHIRDoctor)
if ($commands.Count -ne $manifest.ExportedFunctions.Count -or !$commands.Count) { throw 'Unexpected package exports' }
