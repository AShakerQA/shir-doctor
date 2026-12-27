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
        $Context = (Get-SHIRAzContext),
        [switch]$FactoryGroupAlertsOnly
    )
    $scope = Get-SHIRAlertScope $ResourceGroupName -FactoryGroupAlertsOnly:$FactoryGroupAlertsOnly
    Assert-SHIRTarget $ResourceGroupName $DataFactoryName $IntegrationRuntimeName
    $id = "/subscriptions/$($Context.Subscription.Id)/resourceGroups/$ResourceGroupName/providers/Microsoft.DataFactory/factories/$DataFactoryName"
    try { $nodes = @(Get-SHIRNode $ResourceGroupName $DataFactoryName $IntegrationRuntimeName $Context) }
    catch { $nodes = $null }
    $inventory = Get-SHIRNodeInventory @{Nodes = $nodes}
    $redundancy = if (!$inventory) { 'Unknown' }
    elseif ($inventory.Maximum -lt $MinimumOnline) { 'BelowTarget' }
    elseif ($inventory.Minimum -ge $MinimumOnline) { 'MeetsTarget' }
    else { 'Unknown' }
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
    try {
        $rules = @(Get-SHIRFactoryAlert $id $scope $Context)
        $names = foreach ($rule in $rules) {
            foreach ($criterion in $rule.Criteria) { $criterion.MetricName }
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
        Redundancy     = $redundancy
        DiagnosticLogs = $diagnostics
        AlertRules     = $alerts
    }
}
