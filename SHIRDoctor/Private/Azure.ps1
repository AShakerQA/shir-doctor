function Invoke-SHIRRead {
    param(
        [ValidateSet(
            'Get-AzActivityLog',
            'Get-AzDataCollectionRuleAssociation',
            'Get-AzDataFactoryV2',
            'Get-AzDataFactoryV2ActivityRun',
            'Get-AzDataFactoryV2Dataset',
            'Get-AzDataFactoryV2IntegrationRuntime',
            'Get-AzDataFactoryV2IntegrationRuntimeMetric',
            'Get-AzDataFactoryV2LinkedService',
            'Get-AzDataFactoryV2Pipeline',
            'Get-AzDataFactoryV2PipelineRun',
            'Get-AzDataFactoryV2Trigger',
            'Get-AzDiagnosticSetting',
            'Get-AzMetric',
            'Get-AzMetricAlertRuleV2',
            'Get-AzVM',
            'Get-AzVMExtension',
            'Invoke-AzOperationalInsightsQuery'
        )]
        [string]$Command,
        [hashtable]$Arguments,
        $Context
    )
    if (!$Context.Subscription.Id) { throw 'An authenticated Azure context is required.' }
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            $response = & $Command @Arguments -DefaultProfile $Context -ErrorAction Stop -WarningAction SilentlyContinue
            return $response
        }
        catch {
            if ($attempt -eq 3 -or $_.Exception.Response.StatusCode -notin 429, 500, 502, 503, 504) {
                $code = switch ([int]$_.Exception.Response.StatusCode) {
                    401 { 'Unauthenticated' }
                    403 { 'AccessDenied' }
                    404 { 'NotFound' }
                    429 { 'Throttled' }
                    500 { 'ServiceError' }
                    502 { 'ServiceError' }
                    503 { 'ServiceError' }
                    504 { 'Timeout' }
                    default { 'CollectionFailed' }
                }
                if ($_.Exception -is [System.Management.Automation.CommandNotFoundException]) { $code = 'MissingCommand' }
                $failure = [InvalidOperationException]::new("Azure read failed ($Command). $code")
                $failure.Data['SHIRCode'] = $code
                throw $failure
            }
            $delay = $_.Exception.Response.Headers.RetryAfter.Delta.TotalSeconds
            Start-Sleep -Seconds ([math]::Min(60.0, [math]::Max([double]$delay, [math]::Pow(2, $attempt - 1))))
        }
    }
}

function Get-SHIRWindow {
    param($End, $Hours)
    @{
        StartTime       = $End.AddHours(-$Hours)
        EndTime         = $End
        TimeGrain       = [timespan]::FromMinutes(1)
        AggregationType = 'Average'
    }
}

function Get-SHIRFailureCode {
    param($Failure)
    $code = $Failure.Exception.Data['SHIRCode']
    if ($code -in 'Unauthenticated', 'AccessDenied', 'NotFound', 'Throttled', 'ServiceError', 'Timeout', 'MissingCommand') { return $code }
    'CollectionFailed'
}

function Get-SHIRAlertScope {
    param([string]$ResourceGroupName, [switch]$FactoryGroupAlertsOnly)

    if (!$FactoryGroupAlertsOnly) { return @{} }
    if ([string]::IsNullOrWhiteSpace($ResourceGroupName) -or $ResourceGroupName -match '[*?\[\]]') {
        throw 'Specify a single resource group.'
    }
    @{ ResourceGroupName = $ResourceGroupName }
}

function Get-SHIRFactoryAlert {
    param($FactoryId, $Scope, $Context)

    # A rule can live in another group. Always check its target resource ID.
    Invoke-SHIRRead Get-AzMetricAlertRuleV2 $Scope $Context |
        Where-Object { $_.Enabled -and $FactoryId -in $_.Scopes }
}
