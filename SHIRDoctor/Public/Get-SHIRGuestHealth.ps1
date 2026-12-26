function Get-SHIRGuestHealth {
    <#
    .SYNOPSIS
    Discover the VM monitoring extension and read memory and disk counters from an optional workspace.
    .EXAMPLE
    Get-SHIRGuestHealth rg-demo vm-demo -WorkspaceId $workspaceId
    #>
    param(
        [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9_.()-]+$')][string]$ResourceGroupName,
        [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9_.-]+$')][string]$VMName,
        [guid]$WorkspaceId,
        [ValidateRange(1, 168)][int]$LookbackHours = 24,
        [datetime]$End = [datetime]::UtcNow,
        $Context = (Get-AzContext)
    )
    $endTime = Get-SHIRMinute $End
    $startTime = $endTime.AddHours(-$LookbackHours)
    $subscription = [guid]$Context.Subscription.Id
    $resource = "/subscriptions/$subscription/resourceGroups/$ResourceGroupName/providers/Microsoft.Compute/virtualMachines/$VMName"
    $agent = 'NotDetected'
    try {
        $extensions = Invoke-SHIRRead Get-AzVMExtension @{ResourceGroupName = $ResourceGroupName; VMName = $VMName } $Context
        foreach ($ext in $extensions) {
            if ($ext.ExtensionType -in 'AzureMonitorWindowsAgent', 'AzureMonitorLinuxAgent') {
                $agent = $ext.ProvisioningState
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
"@
            try {
                $answer = Invoke-SHIRRead Invoke-AzOperationalInsightsQuery @{WorkspaceId = $WorkspaceId.ToString(); Query = $query } $Context
                if ($answer.Error) { throw 'Partial query result' }
                $status[$source] = 'NoData'
                foreach ($row in $answer.Results) {
                    $minimum = $row.MinimumMB
                    $samples = $row.Samples
                    # Az can represent query result numbers as invariant strings.
                    if ($minimum -is [string] -and $minimum -cmatch '\A[0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?\z') {
                        $minimum = [double]::Parse($minimum, [cultureinfo]::InvariantCulture)
                    }
                    if ($samples -is [string] -and $samples -cmatch '\A[0-9]{1,5}\z') { $samples = [int]$samples }
                    if ($row.Signal -isnot [string] -or $row.Signal -notin 'Disk', 'Memory' -or
                        ($null -ne $row.Volume -and $row.Volume -isnot [string]) -or
                        !(Test-SHIRMeasurement $minimum) -or !(Test-SHIRMeasurement $samples -Whole) -or
                        $samples -gt 60 * $LookbackHours) { throw 'Invalid counter row.' }
                    $status[$source] = 'Available'
                    [pscustomobject]@{
                        Source     = $source
                        Signal     = $row.Signal
                        Volume     = $row.Volume
                        MinimumMB  = $minimum
                        Samples    = [int]$samples
                        Latest     = $row.Latest
                        Sufficient = ([int]$samples -ge (Get-SHIRMinimumSampleCount $LookbackHours))
                    }
                }
            }
            catch { $status[$source] = 'QueryFailed'; $codes[$source] = Get-SHIRFailureCode $_ }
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
