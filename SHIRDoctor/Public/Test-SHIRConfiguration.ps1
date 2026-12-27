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
    catch {
        # Only the job snapshot failed after a successful, empty inventory.
        if ($_.Exception.Data['SHIRJobSnapshot']) { $nodes = @() } else { $nodes = $null }
    }
    $inventory = Get-SHIRNodeInventory @{Nodes = $nodes}
    $redundancy = if (!$inventory) { 'Unknown' }
    elseif ($inventory.Maximum -lt $MinimumOnline) { 'BelowTarget' }
    elseif ($inventory.Minimum -ge $MinimumOnline) { 'MeetsTarget' }
    else { 'Unknown' }
    $version = Get-SHIRVersionSummary $nodes
    $versions = $version.Versions
    $versionState = if ($null -eq $version.Consistent) { 'Unknown' }
    elseif (!$version.Consistent -or ($ExpectedVersion -and $ExpectedVersion -notin $versions)) { 'Drift' }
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
        foreach ($key in 'AvailableNodeNumber', 'QueueLength', 'CpuPercentage', 'AvailableMemory', 'AverageTaskPickupDelay') {
            $alerts[$key] = if ($rules | Where-Object { Test-SHIRAlertMetric $_ $key }) { 'Candidate' } else { 'NoDirectMatch' }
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
