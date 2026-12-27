function Get-SHIRGuestHealth {
    <#
    .SYNOPSIS
    Discover the VM monitoring extension and read memory and disk counters from an optional workspace.
    .EXAMPLE
    Get-SHIRGuestHealth rg-demo vm-demo -WorkspaceId $workspaceId
    #>
    param(
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [Parameter(Mandatory)][string]$VMName,
        [guid]$WorkspaceId,
        [ValidateRange(1, 168)][int]$LookbackHours = 24,
        [datetime]$End = [datetime]::UtcNow,
        $Context = (Get-SHIRAzContext)
    )
    Assert-SHIRResourceName Group $ResourceGroupName
    Assert-SHIRResourceName VM $VMName
    $endTime = Get-SHIRMinute $End
    $startTime = $endTime.AddHours(-$LookbackHours)
    $subscription = [guid]$Context.Subscription.Id
    $resource = "/subscriptions/$subscription/resourceGroups/$ResourceGroupName/providers/Microsoft.Compute/virtualMachines/$VMName"
    $agent = 'NotDetected'
    try {
        $extensions = Invoke-SHIRRead Get-AzVMExtension @{ResourceGroupName = $ResourceGroupName; VMName = $VMName } $Context
        foreach ($ext in $extensions) {
            if ($ext.ExtensionType -in 'AzureMonitorWindowsAgent', 'AzureMonitorLinuxAgent') {
                $state = $ext.ProvisioningState
                $agent = if ($state -is [string] -and $state -in 'Succeeded', 'Failed', 'Canceled', 'Creating', 'Updating', 'Deleting') {
                    $state
                } else { 'Unknown' }
            }
        }
    }
    catch { $agent = 'Unknown' }
    $sources = [ordered]@{
        Perf            = @'
| where (ObjectName == "Memory" and CounterName == "Available MBytes")
    or (ObjectName in ("LogicalDisk","Logical Disk") and CounterName == "Free Megabytes" and InstanceName != "_Total")
| project TimeGenerated, Signal=iff(ObjectName=="Memory","Memory","Disk"), Volume=iff(ObjectName=="Memory","",InstanceName), Reading=CounterValue
'@
        InsightsMetrics = @'
| where (Namespace == "Memory" and Name == "AvailableMB") or (Namespace == "LogicalDisk" and Name == "FreeSpaceMB")
| project TimeGenerated, Signal=iff(Namespace=="Memory","Memory","Disk"), Volume=tostring(todynamic(Tags)["vm.azm.ms/mountId"]), Reading=Val
'@
    }
    $status = @{}
    $codes = @{}
    $rows = @(foreach ($source in $sources.Keys) {
            $status[$source] = 'NotRequested'
            if (!$WorkspaceId -or $WorkspaceId -eq [guid]::Empty) { continue }
            $query = @"
$source
| where _ResourceId =~ '$resource'
| where TimeGenerated >= datetime($($startTime.ToString('o'))) and TimeGenerated < datetime($($endTime.ToString('o')))
$($sources[$source])
| where isfinite(Reading) and Reading >= 0
| summarize MinimumMB=min(Reading) by Signal, Volume, Minute=bin(TimeGenerated,1m)
| summarize MinimumMB=min(MinimumMB), Samples=count(), Latest=max(Minute) by Signal, Volume
| take 1025
"@
            try {
                $answer = Invoke-SHIRRead Invoke-AzOperationalInsightsQuery @{WorkspaceId = $WorkspaceId.ToString(); Query = $query } $Context
            }
            catch { $status[$source] = 'QueryFailed'; $codes[$source] = Get-SHIRFailureCode $_; continue }
            try {
                # PowerShell member enumeration could otherwise merge distinct responses.
                if ($answer -is [array]) { throw 'Ambiguous guest query result.' }
                if ($answer.Error -or $null -eq $answer.Results) {
                    $status[$source] = 'QueryFailed'
                    $codes[$source] = 'CollectionFailed'
                    continue
                }
                # Commit a source only after every row has passed validation.
                $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                $validated = @(foreach ($row in $answer.Results) {
                        if ($seen.Count -ge 1024) { throw 'Guest result limit exceeded.' }
                        Read-SHIRGuestCounter $row $source $startTime $endTime $seen -Collect
                    })
                $status[$source] = if ($validated.Count) { 'Available' } else { 'NoData' }
                $validated
            }
            catch { $status[$source] = 'QueryFailed'; $codes[$source] = 'InvalidGuestEvidence' }
        })
    [pscustomobject]@{
        Agent       = $agent
        QueryErrors = $codes
        Sources     = $status
        Counters    = $rows
        StartUtc    = $startTime
        EndUtc      = $endTime
    }
}
