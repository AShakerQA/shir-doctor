function Test-SHIRConfiguration {
    <#
    .SYNOPSIS
    Audit runtime redundancy and directly scoped Azure monitoring settings.
    .EXAMPLE
    Test-SHIRConfiguration rg-demo adf-demo ir-demo -MinimumOnline 2
    #>
    param(
        [string]$ResourceGroupName,
        [string]$DataFactoryName,
        [string]$IntegrationRuntimeName,
        [ValidateRange(1, 100)][int]$MinimumOnline = 2,
        [string]$ExpectedVersion,
        $Context = (Get-AzContext),
        [switch]$FactoryGroupAlertsOnly
    )
    $id = "/subscriptions/$($Context.Subscription.Id)/resourceGroups/$ResourceGroupName/providers/Microsoft.DataFactory/factories/$DataFactoryName"
    try { $nodes = @(Get-SHIRNode $ResourceGroupName $DataFactoryName $IntegrationRuntimeName $Context) }
    catch { $nodes = @() }
    $online = @($nodes | Where-Object Status -EQ Online).Count
    $versions = @($nodes.Version | Where-Object { $_ } | Sort-Object -Unique)
    $versionState = if (!$nodes -or @($nodes | Where-Object { !$_.Version }).Count) { 'Unknown' }
    elseif ($versions.Count -gt 1 -or ($ExpectedVersion -and $ExpectedVersion -notin $versions)) { 'Drift' }
    else { 'Consistent' }
    $diagnostics = 'Unknown'
    try {
        $settings = @(Invoke-SHIRRead Get-AzDiagnosticSetting @{ResourceId = $id } $Context)
        $logs = foreach ($setting in $settings) { $setting.Log; $setting.Logs }
        $diagnostics = if ($logs | Where-Object Enabled -EQ $true) { 'Enabled' } else { 'NoEnabledLogsFound' }
    }
    catch { $diagnostics = 'Unknown' }
    $alerts = @{}
    $scope = @{}
    if ($FactoryGroupAlertsOnly) {
        if ([string]::IsNullOrWhiteSpace($ResourceGroupName) -or $ResourceGroupName -match '[*?\[\]]') { throw 'Specify a single resource group.' }
        $scope.ResourceGroupName = $ResourceGroupName
    }
    try {
        $rules = @(Invoke-SHIRRead Get-AzMetricAlertRuleV2 $scope $Context)
        $names = foreach ($rule in $rules) {
            if ($rule.Enabled -and $id -in $rule.Scopes) {
                foreach ($criterion in $rule.Criteria) { $criterion.MetricName }
            }
        }
        foreach ($key in 'AvailableNodeNumber', 'QueueLength', 'CpuPercentage', 'AvailableMemory', 'AverageTaskPickupDelay') {
            $alerts[$key] = if ("IntegrationRuntime$key" -in $names) { 'Candidate' } else { 'NoDirectMatch' }
        }
    }
    catch { $alerts = @{Status = 'Unknown' } }
    [pscustomobject]@{
        Runtime        = $IntegrationRuntimeName
        Versions       = $versions
        VersionState   = $versionState
        Redundancy     = $(if (!$nodes) { 'Unknown' } elseif ($online -lt $MinimumOnline) { 'BelowTarget' } else { 'MeetsTarget' })
        DiagnosticLogs = $diagnostics
        AlertRules     = $alerts
    }
}
