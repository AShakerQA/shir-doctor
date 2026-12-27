$ErrorActionPreference = 'Stop'
Import-Module Pester -RequiredVersion 5.7.1
Import-Module PSScriptAnalyzer -RequiredVersion 1.24.0
$manifest = Test-ModuleManifest ./SHIRDoctor/SHIRDoctor.psd1
if (!(Select-String -SimpleMatch "## $($manifest.Version)" -Path CHANGELOG.md)) { throw 'Missing release entry' }
$issues = Invoke-ScriptAnalyzer -Path SHIRDoctor -Recurse -Severity Error,Warning
foreach ($script in './action.ps1', './.github/scripts/Assert-Release.ps1', './verify.ps1') {
    $issues = @($issues) + @(Invoke-ScriptAnalyzer -Path $script -Severity Error,Warning)
}
if ($issues) { $issues | Format-Table -AutoSize; throw 'Static analysis failed' }
$loader = Import-Module ./SHIRDoctor/SHIRDoctor.psd1 -Force -PassThru
$config = New-PesterConfiguration
$config.Run.Path = './tests'
$config.Run.PassThru = $true
$config.CodeCoverage.Enabled = $true
$config.CodeCoverage.Path = './SHIRDoctor/*/*.ps1'
$config.CodeCoverage.OutputPath = 'TestResults.xml'
$config.CodeCoverage.CoveragePercentTarget = 95
$result = Invoke-Pester -Configuration $config
if ($result.Result -ne 'Passed' -or !$result.PassedCount -or $result.CodeCoverage.CoveragePercent -lt 95) { throw 'Test or coverage gate failed' }
# An aggregate coverage percentage can hide an entirely untested command.
$exercised = @{}
foreach ($hit in $result.CodeCoverage.CommandsExecuted) {
    if ($hit.Function) { $exercised[$hit.Function] = $true }
}
$untested = @($manifest.ExportedFunctions.Keys | Where-Object { !$exercised.ContainsKey($_) })
if ($untested) { throw "Public commands without coverage: $($untested -join ', ')" }
foreach ($miss in $result.CodeCoverage.CommandsMissed) {
    if ($miss.Function -and !$exercised.ContainsKey($miss.Function)) { throw "Function without coverage: $($miss.Function)" }
}
Write-Output "Exercised all $($manifest.ExportedFunctions.Count) public commands and all instrumented functions."
$target = "./dist/SHIRDoctor/$($manifest.Version)"
if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
New-Item -ItemType Directory -Path $target -Force | Out-Null
$files = @('SHIRDoctor.psd1', 'SHIRDoctor.psm1', 'daily.schema.json', 'health.schema.json')
$files += @(& $loader { $inventory })
foreach ($relative in $files) {
    if ($relative -cnotmatch '\A(?:(?:Public|Private)/[A-Za-z0-9_-]+\.ps1|SHIRDoctor\.ps[dm]1|(?:daily|health)\.schema\.json)\z') {
        throw 'Unexpected module file path.'
    }
    $source = Get-Item -LiteralPath (Join-Path ./SHIRDoctor $relative) -Force
    if (($source.Attributes -bor $source.Directory.Attributes) -band [IO.FileAttributes]::ReparsePoint) {
        throw 'Linked module files are unsupported.'
    }
    $destination = Join-Path $target $relative
    $null = New-Item -ItemType Directory -Path (Split-Path $destination) -Force
    Copy-Item -LiteralPath $source.FullName -Destination $destination
}
Remove-Module -ModuleInfo $loader -Force
foreach ($file in 'daily.schema.json','health.schema.json') {
    $schema=Get-Content (Join-Path $target $file) -Raw | ConvertFrom-Json
    if (!$schema.required) { throw "Invalid packaged schema $file" }
}
$public = @(Get-ChildItem "$target/Public/*.ps1" | ForEach-Object {
    $ast=[scriptblock]::Create((Get-Content $_.FullName -Raw)).Ast
    foreach ($statement in $ast.EndBlock.Statements) {
        if ($statement -is [System.Management.Automation.Language.FunctionDefinitionAst]) { $statement.Name }
    }
})
$declared = (Import-PowerShellDataFile "$target/SHIRDoctor.psd1").FunctionsToExport
if (!$public.Count -or (Compare-Object $public $declared -CaseSensitive)) {
    throw 'Public functions do not match the packaged manifest.'
}
foreach ($entry in 'SHIRDoctor.psm1', 'SHIRDoctor.psd1') {
    $package = Import-Module "$target/$entry" -Force -PassThru
    try {
        $exports = @($package.ExportedFunctions.Keys)
        if ($package.ExportedVariables.Count -or $package.ExportedCommands.Count -ne $exports.Count -or
            (Compare-Object $public $exports -CaseSensitive)) {
            throw "Unexpected package exports from $entry."
        }
    }
    finally { Remove-Module -ModuleInfo $package -Force }
}
& pwsh -NoProfile -NonInteractive -File ./tests/fixtures/Test-PackagedAction.ps1 -Package $target
if ($LASTEXITCODE -ne 0) { throw 'Packaged Action verification failed.' }
