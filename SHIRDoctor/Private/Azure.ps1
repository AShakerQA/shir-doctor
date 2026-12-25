function Invoke-SHIRRead {
    param(
        [ValidateSet('Get-AzVMExtension','Invoke-AzOperationalInsightsQuery','Get-AzDiagnosticSetting','Get-AzMetricAlertRuleV2','Get-AzDataFactoryV2PipelineRun','Get-AzDataFactoryV2ActivityRun','Get-AzDataFactoryV2','Get-AzDataFactoryV2IntegrationRuntime','Get-AzDataFactoryV2IntegrationRuntimeMetric','Get-AzMetric','Get-AzVM')]
        [string]$Command, [hashtable]$Arguments, $Context
    )
    if (!$Context.Subscription.Id) { throw 'An authenticated Azure context is required.' }
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            $response = & $Command @Arguments -DefaultProfile $Context -ErrorAction Stop -WarningAction SilentlyContinue
            return $response
        } catch {
            if ($attempt -eq 3 -or $_.Exception.Response.StatusCode -notin 429,500,502,503,504) {
                throw "Azure read failed ($Command). Check modules, permissions and resource configuration."
            }
            Start-Sleep -Seconds $attempt
        }
    }
}

function Get-SHIRWindow {
    param($End, $Hours)
    @{ StartTime = $End.AddHours(-$Hours); EndTime = $End; TimeGrain = [timespan]::FromMinutes(1); AggregationType = 'Average' }
}
