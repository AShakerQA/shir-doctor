@{
    RootModule        = 'SHIRDoctor.psm1'
    ModuleVersion     = '2.2.0'
    GUID              = '427d4911-98c2-41ce-8042-4146dde19a62'
    Author            = 'AShakerQA'
    Description       = 'Generate daily HTML, JSON and Markdown health reports for Azure Data Factory self-hosted integration runtimes (SHIR). Check node status, queues, VM metrics, pipeline failures, copy throughput and capacity.'
    PowerShellVersion = '7.4'
    FunctionsToExport = @('Test-SHIRPrerequisite', 'Get-SHIRCapacity', 'Get-SHIRTrend', 'Invoke-SHIRDailyReport', 'Get-SHIRGuestHealth', 'Import-SHIRConfiguration', 'Export-SHIREvidence', 'Test-SHIRGate', 'Test-SHIRConfiguration', 'Invoke-SHIRFleetReport', 'Send-SHIRDigest', 'Compare-SHIRBaseline', 'Get-SHIRBottleneck', 'Get-SHIRPipelinePerformance', 'Get-SHIRInventory', 'Get-SHIRNode', 'Get-SHIRMetric', 'Get-SHIRVMHealth', 'Test-SHIRHealth', 'Invoke-SHIRHealthReport', 'Export-SHIRReport')
    CmdletsToExport   = @()
    AliasesToExport   = @()
    VariablesToExport = @()
    PrivateData       = @{
        PSData = @{
            Tags         = @('Azure', 'DataFactory', 'SHIR', 'Monitoring', 'AzureMonitor', 'LogAnalytics', 'Reporting')
            ProjectUri   = 'https://github.com/AShakerQA/shir-doctor'
            LicenseUri   = 'https://github.com/AShakerQA/shir-doctor/blob/main/LICENSE'
            ReleaseNotes = '2.2.0 Probe requested Azure reads and report sanitised dependency, access and evidence status before scheduling. See https://github.com/AShakerQA/shir-doctor/blob/main/CHANGELOG.md#220'
        }
    }
}
