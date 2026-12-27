function Get-SHIRAudit {
    <#
    .SYNOPSIS
    Check monitoring evidence for the resource IDs in a trusted daily report.
    .EXAMPLE
    Get-SHIRAudit $report -Context $ctx
    #>
    param([Parameter(Mandatory)]$Report, $Context = (Get-SHIRAzContext), [switch]$FactoryGroupAlertsOnly)
    if ($Report.Target -isnot [string] -or ($Report.Target -split '/').Count -ne 3) {
        throw 'Check audit subscription and target.'
    }
    $sub, $group, $factory = $Report.Target -split '/'
    if (!$sub -or $sub -ne $Context.Subscription.Id -or !$group -or !$factory) { throw 'Check audit subscription and target.' }
    $scope = Get-SHIRAlertScope $group -FactoryGroupAlertsOnly:$FactoryGroupAlertsOnly
    Assert-SHIRResourceName Group $group
    Assert-SHIRResourceName Factory $factory
    if ($Report.VMName) {
        Assert-SHIRResourceName Group $Report.VMResourceGroup
        Assert-SHIRResourceName VM $Report.VMName
    }
    $id = "/subscriptions/$sub/resourceGroups/$group/providers/Microsoft.DataFactory/factories/$factory"
    function Format-AuditRow($Check, $Value, $Detail) {
        $state = if ($null -eq $Value) { 'Unknown' } elseif ($Value) { 'Observed' } else { 'Review' }
        $row = [ordered]@{Check = $Check; State = $state; Detail = $Detail }
        if ($Check -like 'Alert/*') {
            $row.DiscoveryScope = if ($FactoryGroupAlertsOnly) { 'FactoryGroup' } else { 'Subscription' }
        }
        [pscustomobject]$row
    }
    $inventory = Get-SHIRNodeInventory $Report
    $redundant = if ($inventory.Minimum -ge 2) { $true } elseif ($inventory -and $inventory.Maximum -lt 2) { $false }
    $version = Get-SHIRVersionSummary $Report.Nodes
    Format-AuditRow Redundancy $redundant $inventory.Exact
    Format-AuditRow ConsistentVersions $version.Consistent $version.Versions.Count
    Format-AuditRow Guest $(if ($Report.Requested.Guest) { $Report.Components.Guest -eq 'Observed' }) $Report.Components.Guest
    try {
        $settings = @(Invoke-SHIRRead Get-AzDiagnosticSetting @{ResourceId = $id } $Context)
        $enabled = @($settings | Where-Object { $true -in $_.Log.Enabled -or $true -in $_.Logs.Enabled -or $true -in $_.Metric.Enabled -or $true -in $_.Metrics.Enabled })
        Format-AuditRow FactoryDiagnostics ($enabled.Count -gt 0) $enabled.Count
    }
    catch { Format-AuditRow FactoryDiagnostics $null (Get-SHIRFailureCode $_) }
    try {
        $rules = @(Get-SHIRFactoryAlert $id $scope $Context)
        foreach ($signal in 'AvailableNodeNumber', 'QueueLength', 'CpuPercentage', 'AvailableMemory', 'AverageTaskPickupDelay') {
            $matchesForMetric = @($rules | Where-Object { Test-SHIRAlertMetric $_ $signal })
            $routed = @($matchesForMetric | Where-Object { Test-SHIRAlertReference $_ })
            Format-AuditRow "Alert/$signal" ($routed.Count -gt 0) "$($routed.Count) with action group / $($matchesForMetric.Count) candidates"
        }
    }
    catch { Format-AuditRow Alerts $null (Get-SHIRFailureCode $_) }
    if (!$Report.VMName) { return }
    $vm = "/subscriptions/$sub/resourceGroups/$($Report.VMResourceGroup)/providers/Microsoft.Compute/virtualMachines/$($Report.VMName)"
    try {
        $model = Invoke-SHIRRead Get-AzVM @{ResourceGroupName = $Report.VMResourceGroup; Name = $Report.VMName } $Context
        if (!(Test-SHIRVMIdentity $model $Report.VMResourceGroup $Report.VMName $Context)) {
            Format-AuditRow VMSize $null InvalidVMIdentity
        }
        else {
            $size = $model.HardwareProfile.VmSize
            if (Test-SHIRAttributionLabel $size) { Format-AuditRow VMSize $true $size }
            else { Format-AuditRow VMSize $null $null }
        }
    }
    catch { Format-AuditRow VMSize $null (Get-SHIRFailureCode $_) }
    try {
        $agent = Get-SHIRMonitorAgent $Report.VMResourceGroup $Report.VMName $Context
        Format-AuditRow MonitorAgent $(if ($agent.State -ne 'Unknown') { $agent.Succeeded -gt 0 }) $agent.Succeeded
    }
    catch { Format-AuditRow MonitorAgent $null (Get-SHIRFailureCode $_) }
    try {
        $links = @(Invoke-SHIRRead Get-AzDataCollectionRuleAssociation @{ResourceUri = $vm } $Context | Where-Object DataCollectionRuleId)
        Format-AuditRow CollectionRules ($links.Count -gt 0) $links.Count
    }
    catch { Format-AuditRow CollectionRules $null (Get-SHIRFailureCode $_) }
}
