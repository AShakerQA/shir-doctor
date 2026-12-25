@{
    RootModule        = 'SHIRDoctor.psm1'
    ModuleVersion = '2.0.0'
    GUID              = '427d4911-98c2-41ce-8042-4146dde19a62'
    Author            = 'AShakerQA'
    Description       = 'Read-only health reports for Azure Data Factory self-hosted integration runtimes.'
    PowerShellVersion = '7.4'
    FunctionsToExport = @('Get-SHIRCapacity', 'Get-SHIRTrend', 'Invoke-SHIRDailyReport', 'Get-SHIRGuestHealth', 'Import-SHIRConfiguration', 'Export-SHIREvidence', 'Test-SHIRGate', 'Test-SHIRConfiguration', 'Invoke-SHIRFleetReport', 'Send-SHIRDigest', 'Compare-SHIRBaseline', 'Get-SHIRBottleneck', 'Get-SHIRPipelinePerformance', 'Get-SHIRInventory', 'Get-SHIRNode', 'Get-SHIRMetric', 'Get-SHIRVMHealth', 'Test-SHIRHealth', 'Invoke-SHIRHealthReport', 'Export-SHIRReport')
    CmdletsToExport   = @()
    AliasesToExport   = @()
    VariablesToExport = @()
}
