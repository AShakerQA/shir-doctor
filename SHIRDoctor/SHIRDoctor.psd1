@{
    RootModule        = 'SHIRDoctor.psm1'
    ModuleVersion     = '2.18.0'
    GUID              = '427d4911-98c2-41ce-8042-4146dde19a62'
    Author            = 'AShakerQA'
    Description       = 'Generate daily HTML, JSON and Markdown health reports for Azure Data Factory self-hosted integration runtimes (SHIR). Check node status, queues, VM metrics, pipeline failures, copy throughput and capacity.'
    PowerShellVersion = '7.4'
    FunctionsToExport = @('Get-SHIRCopyWindow', 'Get-SHIRAudit', 'Get-SHIRAvailability', 'Get-SHIRServiceLevel', 'Get-SHIRJourney', 'Get-SHIRPlan', 'Get-SHIRFinding', 'Get-SHIRNodeWorkload', 'Import-SHIRHistory', 'Save-SHIRHistory', 'Get-SHIRPipelineBreakdown', 'Test-SHIRHost', 'Test-SHIRPrerequisite', 'Get-SHIRCapacity', 'Get-SHIRTrend', 'Invoke-SHIRDailyReport', 'Get-SHIRGuestHealth', 'Import-SHIRConfiguration', 'Export-SHIREvidence', 'Test-SHIRGate', 'Test-SHIRConfiguration', 'Invoke-SHIRFleetReport', 'Send-SHIRDigest', 'Compare-SHIRBaseline', 'Get-SHIRBottleneck', 'Get-SHIRPipelinePerformance', 'Get-SHIRInventory', 'Get-SHIRNode', 'Get-SHIRMetric', 'Get-SHIRVMHealth', 'Test-SHIRHealth', 'Invoke-SHIRHealthReport', 'Export-SHIRReport')
    CmdletsToExport   = @()
    AliasesToExport   = @()
    VariablesToExport = @()
    PrivateData       = @{
        PSData = @{
            Tags         = @('Azure', 'DataFactory', 'SHIR', 'Monitoring', 'AzureMonitor', 'LogAnalytics', 'Reporting')
            ProjectUri   = 'https://github.com/AShakerQA/shir-doctor'
            LicenseUri   = 'https://github.com/AShakerQA/shir-doctor/blob/main/LICENSE'
            ReleaseNotes = '2.18.0 Add offline daily trends, day and week changes, recurring findings and an accessible queue heatmap. See https://github.com/AShakerQA/shir-doctor/blob/main/CHANGELOG.md#2180'
        }
    }
}
