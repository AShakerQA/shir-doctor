function Get-SHIRInventory {
    <#
    .SYNOPSIS
    List self-hosted runtimes in one resource group.
    .EXAMPLE
    Get-SHIRInventory -ResourceGroupName rg-demo
    #>
    param([Parameter(Mandatory)][string]$ResourceGroupName, $Context = (Get-SHIRAzContext))
    Assert-SHIRResourceName Group $ResourceGroupName
    $query = @{ResourceGroupName = $ResourceGroupName }
    foreach ($factory in Invoke-SHIRRead Get-AzDataFactoryV2 $query $Context) {
        Assert-SHIRResourceName Factory $factory.DataFactoryName
        $scope = $query + @{DataFactoryName = $factory.DataFactoryName }
        foreach ($ir in Invoke-SHIRRead Get-AzDataFactoryV2IntegrationRuntime $scope $Context) {
            if ($ir.Type -eq 'SelfHosted') {
                [pscustomobject]@{Factory = $factory.DataFactoryName; Runtime = $ir.Name }
            }
        }
    }
}

function Get-SHIRNode {
    <#
    .SYNOPSIS
    Read current status and job counts for registered nodes.
    .EXAMPLE
    Get-SHIRNode rg-demo adf-demo ir-demo
    #>
    param(
        [string]$ResourceGroupName,
        [string]$DataFactoryName,
        [string]$IntegrationRuntimeName,
        $Context = (Get-SHIRAzContext)
    )
    Assert-SHIRTarget $ResourceGroupName $DataFactoryName $IntegrationRuntimeName
    $scope = @{
        ResourceGroupName = $ResourceGroupName
        DataFactoryName   = $DataFactoryName
        Name              = $IntegrationRuntimeName
    }
    $status = Invoke-SHIRRead Get-AzDataFactoryV2IntegrationRuntime ($scope + @{Status = $true }) $Context
    Assert-SHIRNodeResponse $status $scope
    if ($null -eq $status.Nodes) { throw 'Node inventory unavailable.' }
    $registered = Get-SHIRNodeIndex $status.Nodes NodeName
    $jobError = $null
    try {
        $snapshot = Invoke-SHIRRead Get-AzDataFactoryV2IntegrationRuntimeMetric $scope $Context
        Assert-SHIRNodeResponse $snapshot $scope
        $jobs = Get-SHIRNodeIndex $snapshot.Nodes NodeName
        # The roster can change between reads. Joining only the known names
        # would drop work while making the job snapshot look complete.
        foreach ($name in $jobs.psbase.Keys) {
            if (!$registered.ContainsKey($name)) {
                $jobError = 'InvalidNodeIdentity'
                $jobs = @{}
                break
            }
        }
    }
    catch { $jobError = Get-SHIRFailureCode $_; $jobs = @{} }
    # With no output row, an identity error would otherwise disappear.
    if (!$registered.psbase.Count -and $jobError -eq 'InvalidNodeIdentity') { throw (Get-SHIRNodeIdentityError -JobSnapshot) }
    foreach ($node in $status.Nodes) {
        $match = $jobs[$node.NodeName]
        [pscustomobject]@{
            JobError = $jobError
            Name     = $node.NodeName
            Status   = $node.Status
            Version  = $node.Version
            Jobs     = $(if (Test-SHIRMeasurement $match.ConcurrentJobsRunning -Whole) { $match.ConcurrentJobsRunning })
            Limit    = $(if (Test-SHIRMeasurement $match.ConcurrentJobsLimit -Whole) { $match.ConcurrentJobsLimit })
        }
    }
}

function Get-SHIRMetric {
    <#
    .SYNOPSIS
    Read one-minute runtime averages with explicit runtime filtering.
    .EXAMPLE
    Get-SHIRMetric rg-demo adf-demo ir-demo
    #>
    param(
        [string]$ResourceGroupName,
        [string]$DataFactoryName,
        [ValidatePattern('^[A-Za-z0-9-]+$')][string]$IntegrationRuntimeName,
        [ValidateRange(1, 168)][int]$LookbackHours = 24,
        $Context = (Get-SHIRAzContext),
        [datetime]$End = [datetime]::UtcNow
    )
    Assert-SHIRTarget $ResourceGroupName $DataFactoryName $IntegrationRuntimeName
    $query = Get-SHIRWindow $End $LookbackHours
    $query.ResourceId = "/subscriptions/$($Context.Subscription.Id)/resourceGroups/$ResourceGroupName/providers/Microsoft.DataFactory/factories/$DataFactoryName"
    $query.MetricFilter = "IntegrationRuntimeName eq '$IntegrationRuntimeName'"
    foreach ($key in 'CpuPercentage', 'AvailableMemory', 'AvailableNodeNumber', 'QueueLength', 'AverageTaskPickupDelay') {
        $code = $null
        $query.MetricName = "IntegrationRuntime$key"
        try {
            $data = (Read-SHIRMetricSeries $query $Context)[$query.MetricName]
            $points = @($data | Where-Object { $null -ne $_.Average } | Select-Object TimeStamp, Average)
        }
        catch { $code = Get-SHIRFailureCode $_; $points = @() }
        [pscustomobject]@{Name = $key; Points = $points; ErrorCode = $code }
    }
}

function Get-SHIRVMHealth {
    <#
    .SYNOPSIS
    Read an explicitly mapped Azure VM power state and peak minute-average CPU.
    .EXAMPLE
    Get-SHIRVMHealth rg-demo vm-demo
    #>
    param(
        [string]$ResourceGroupName,
        [string]$VMName,
        [ValidateRange(1, 168)][int]$LookbackHours = 24,
        $Context = (Get-SHIRAzContext),
        [datetime]$End = [datetime]::UtcNow,
        [hashtable]$MinuteCache
    )
    Assert-SHIRResourceName Group $ResourceGroupName
    Assert-SHIRResourceName VM $VMName
    $End = Get-SHIRMinute $End
    if ($null -ne $MinuteCache) { $MinuteCache.Remove("Percentage CPU"); $MinuteCache.Remove("Available Memory Bytes") }
    $errors = @()
    $power = $null
    try {
        $vm = Invoke-SHIRRead Get-AzVM @{
            ResourceGroupName = $ResourceGroupName
            Name              = $VMName
            Status            = $true
        } $Context
        # Unnamed status responses are supported. Never attribute another VM's state to this request.
        foreach ($item in $vm) {
            if (($null -ne $item.Name -and ($item.Name -isnot [string] -or
                    !$VMName.Equals($item.Name, [StringComparison]::OrdinalIgnoreCase))) -or
                ($null -ne $item.ResourceGroupName -and ($item.ResourceGroupName -isnot [string] -or
                    !$ResourceGroupName.Equals($item.ResourceGroupName, [StringComparison]::OrdinalIgnoreCase)))) {
                $errors += @{Metric = 'Power'; Code = 'InvalidVMIdentity'}
                $vm = $null
                break
            }
        }
        $states = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($code in $vm.Statuses.Code) {
            if ($code -is [string] -and $code.StartsWith('PowerState/', [StringComparison]::OrdinalIgnoreCase)) {
                $null = $states.Add($code)
            }
        }
        if ($states.Count -eq 1) { $power = @($states)[0] }
        elseif ($states.Count -gt 1) {
            # At least one state is non-running. Do not pick one by response order.
            $power = 'PowerState/conflicting'
            $errors += @{Metric = 'Power'; Code = 'ConflictingPower'}
        }
    }
    catch { $errors += @{Metric = 'Power'; Code = (Get-SHIRFailureCode $_) } }
    $query = Get-SHIRWindow $End $LookbackHours
    $query.ResourceId = "/subscriptions/$($Context.Subscription.Id)/resourceGroups/$ResourceGroupName/providers/Microsoft.Compute/virtualMachines/$VMName"
    $io = @{}
    $counters = 'Disk Read Bytes', 'Disk Write Bytes', 'Network In Total', 'Network Out Total'
    $batch = @{}
    try {
        $query.MetricName = $counters
        $query.AggregationType = 'Total'
        $batch = Read-SHIRMetricSeries $query $Context
    }
    catch { $batch = @{} }
    foreach ($counter in (@('Percentage CPU', 'Available Memory Bytes') + $counters)) {
        $query.MetricName = $counter
        $query.AggregationType = if ($counter -notin $counters) { 'Average' } else { 'Total' }
        $values = @()
        try {
            $data = $batch[$counter]
            if (!$data) { $data = (Read-SHIRMetricSeries $query $Context)[$counter] }
            $series = Get-SHIRValidatedSeries $counter $data $query.StartTime $End $query.AggregationType
            if ($null -ne $MinuteCache -and $counter -notin $counters) { $MinuteCache[$counter] = $series.Minutes }
            $values = @($series.Minutes.Values)
            if ($series.Invalid) {
                $errors += @{Metric = $counter; Code = 'InvalidSamples'; Conflicts = $series.Conflicts }
            }
        }
        catch { $errors += @{Metric = $counter; Code = (Get-SHIRFailureCode $_) } }
        if ($counter -eq 'Percentage CPU') { $cpu = $values }
        elseif ($counter -eq 'Available Memory Bytes') {
            $stats = $values | Measure-Object -Minimum -Average
            $memory = [pscustomobject]@{
                Samples   = $values.Count
                MinBytes  = $stats.Minimum
                MeanBytes = $stats.Average
            }
        }
        else {
            $io[$counter] = [pscustomobject]@{
                Samples = $values.Count
                Bytes   = $(if ($values.Count) { ($values | Measure-Object -Sum).Sum })
            }
        }
    }
    $stats = $cpu | Measure-Object -Maximum -Average
    [pscustomobject]@{
        IO               = $io
        Power            = $power
        PeakCPU          = $stats.Maximum
        AverageCPU       = $stats.Average
        P95CPU           = Get-SHIRPercentile95 $cpu
        CPUSamples       = $cpu.Count
        AvailableMemory  = $memory
        CollectionErrors = $errors
    }
}
