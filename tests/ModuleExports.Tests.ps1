Describe 'Module entry points' {
    It 'exposes only the declared commands and preserves daily metadata via <entry>' -ForEach @(
        @{entry = 'SHIRDoctor.psd1'}
        @{entry = 'SHIRDoctor.psm1'}
    ) {
        $directory = Join-Path $PSScriptRoot '../SHIRDoctor'
        $metadata = Import-PowerShellDataFile "$directory/SHIRDoctor.psd1"
        # A clean session keeps the manifest import from masking a direct loader regression.
        @'
$ErrorActionPreference = 'Stop'
$env:PSModulePath = "$PSHOME/Modules"
$module = Import-Module $args[0] -PassThru
$report = & $module {
    function Invoke-SHIRRead { throw 'offline' }
    Invoke-SHIRDailyReport rg demo runtime -Context @{Subscription = @{Id = 'offline'}} -LookbackHours 1
}
@{Commands = @($module.ExportedCommands.Keys); Version = $report.ModuleVersion} | ConvertTo-Json -Compress
'@ | Set-Content "$TestDrive/import.ps1"
        $result = & pwsh -NoProfile -NonInteractive -File "$TestDrive/import.ps1" "$directory/$entry" 2>&1
        $LASTEXITCODE | Should -Be 0 -Because "$result"
        $data = $result | ConvertFrom-Json
        $data.Version | Should -BeExactly $metadata.ModuleVersion
        Compare-Object $metadata.FunctionsToExport $data.Commands -CaseSensitive | Should -BeNullOrEmpty
        $data.Commands | Should -Not -Contain 'Invoke-SHIRRead'
        $data.Commands | Should -Not -Contain 'Write-SHIRPrivateFile'
    }
}
