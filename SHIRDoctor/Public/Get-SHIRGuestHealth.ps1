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
                if ($answer.Error -or $null -eq $answer.Results) { throw 'Incomplete guest query result.' }
                # Commit a source only after every row has passed validation.
                $validated = [Collections.Generic.List[object]]::new()
                foreach ($row in $answer.Results) {
                    if ($validated.Count -ge 1024) { throw 'Guest result limit exceeded.' }
                    $minimum = $row.MinimumMB
                    $samples = $row.Samples
                    # Az can represent query result numbers as invariant strings.
                    if ($minimum -is [string] -and $minimum -cmatch '\A[0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?\z') {
                        $minimum = [double]::Parse($minimum, [cultureinfo]::InvariantCulture)
                    }
                    if ($samples -is [string] -and $samples -cmatch '\A[0-9]{1,5}\z') { $samples = [int]$samples }
                    if ($row.Signal -isnot [string] -or $row.Signal -notin 'Disk', 'Memory' -or
                        ($null -ne $row.Volume -and ($row.Volume -isnot [string] -or $row.Volume -match '\p{Cc}')) -or
                        ($row.Signal -eq 'Disk' -and [string]::IsNullOrWhiteSpace($row.Volume)) -or
                        !(Test-SHIRMeasurement $minimum) -or !(Test-SHIRMeasurement $samples -Whole) -or
                        $samples -lt 1 -or $samples -gt 60 * $LookbackHours) { throw 'Invalid counter row.' }
                    $latest = $null
                    if ($null -ne $row.Latest) {
                        if ($row.Latest -is [string]) {
                            $latest = [datetimeoffset]::Parse(
                                $row.Latest, [cultureinfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal
                            ).UtcDateTime
                        }
                        elseif ($row.Latest -is [datetime] -and $row.Latest.Kind -eq 'Unspecified') {
                            $latest = [datetime]::SpecifyKind($row.Latest, [DateTimeKind]::Utc)
                        }
                        elseif ($row.Latest -is [datetime] -or $row.Latest -is [datetimeoffset]) {
                            $latest = ([datetimeoffset]$row.Latest).UtcDateTime
                        }
                        else { throw 'Invalid guest counter timestamp.' }
                        if ($latest -lt $startTime -or $latest -ge $endTime) { throw 'Guest counter outside query window.' }
                    }
                    $enoughMinutes = $samples -ge (Get-SHIRMinimumSampleCount $LookbackHours)
                    $validated.Add([pscustomobject]@{
                        Source     = $source
                        Signal     = $row.Signal
                        Volume     = $row.Volume
                        MinimumMB  = $minimum
                        Samples    = [int]$samples
                        Latest     = $latest
                        Sufficient = ($enoughMinutes -and $latest -ge $startTime.AddMinutes($samples - 1))
                    })
                }
                $status[$source] = if ($validated.Count) { 'Available' } else { 'NoData' }
                $validated.ToArray()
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
