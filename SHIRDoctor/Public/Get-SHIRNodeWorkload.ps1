function Get-SHIRNodeWorkload {
    <#
    .SYNOPSIS
    Collect CPU and memory by registered node, with optional VM mappings.
    .EXAMPLE
    Get-SHIRNodeWorkload rg factory runtime -NodeVMMap @{worker='vm01'}
    #>
    param(
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [Parameter(Mandatory)][string]$DataFactoryName,
        [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9-]+$')][string]$IntegrationRuntimeName,
        [hashtable]$NodeVMMap = @{},
        [string]$VMResourceGroup = $ResourceGroupName,
        [ValidateRange(1, 168)][int]$LookbackHours = 24,
        [datetime]$End = [datetime]::UtcNow,
        $Context = (Get-SHIRAzContext),
        [array]$Nodes
    )
    Assert-SHIRTarget $ResourceGroupName $DataFactoryName $IntegrationRuntimeName
    Assert-SHIRResourceName Group $VMResourceGroup
    if (!$PSBoundParameters.ContainsKey('Nodes')) {
        $Nodes = @(Get-SHIRNode $ResourceGroupName $DataFactoryName $IntegrationRuntimeName $Context)
    }
    $mapping = @{}
    foreach ($key in $NodeVMMap.psbase.Keys) {
        if ($mapping.ContainsKey($key)) { throw 'Ambiguous node mapping.' }
        $mapping[$key] = $NodeVMMap[$key]
        Assert-SHIRResourceName VM $NodeVMMap[$key]
        if ($key -notin $Nodes.Name) {
            throw 'Invalid node or mapped VM.'
        }
    }
    $endTime = Get-SHIRMinute $End
    $query = Get-SHIRWindow $endTime $LookbackHours
    $query.ResourceId = "/subscriptions/$($Context.Subscription.Id)/resourceGroups/$ResourceGroupName/providers/Microsoft.DataFactory/factories/$DataFactoryName"
    $jobsKnown = !@($Nodes | Where-Object { $null -eq $_.Jobs -or $_.Jobs -lt 0 }).Count
    $total = ($Nodes | Measure-Object Jobs -Sum).Sum
    foreach ($node in $Nodes) {
        Assert-SHIRResourceName Node $node.Name
        $query.MetricFilter = "IntegrationRuntimeName eq '$IntegrationRuntimeName' and NodeName eq '$($node.Name)'"
        $metrics = foreach ($name in 'CpuPercentage', 'AvailableMemory') {
            $query.MetricName = "IntegrationRuntime$name"
            try {
                $data = (Invoke-SHIRRead Get-AzMetric $query $Context).Data
                $series = Get-SHIRValidatedSeries $name $data $query.StartTime $endTime
                $stats = $series.Minutes.Values | Measure-Object -Minimum -Maximum -Average
                $flat = $name -eq 'CpuPercentage' -and $stats.Count -ge 60 -and $stats.Minimum -eq $stats.Maximum
                [pscustomobject]@{
                    Name     = $name
                    Samples  = $series.Minutes.Count
                    Min      = $stats.Minimum
                    Mean     = $stats.Average
                    Max      = $stats.Maximum
                    Verified = (!$flat -and !$series.Invalid -and $series.Minutes.Count -ge (Get-SHIRMinimumSampleCount $LookbackHours))
                }
            }
            catch { [pscustomobject]@{Name = $name; Verified = $false; Code = (Get-SHIRFailureCode $_) } }
        }
        $vmName = $mapping[$node.Name]
        $vm = if ($vmName) { Get-SHIRVMHealth $VMResourceGroup $vmName $LookbackHours $Context $endTime }
        [pscustomobject]@{
            Node              = $node.Name
            Status            = $node.Status
            Jobs              = $node.Jobs
            Limit             = $node.Limit
            JobSharePercent   = $(if ($jobsKnown -and $total -gt 0) { [math]::Round(100 * $node.Jobs / $total, 2) })
            Metrics           = $metrics
            PeakCPU           = $metrics[0].Max
            MinAvailableBytes = $metrics[1].Min
            VMName            = $vmName
            VM                = $vm
            Verified          = ($metrics.Verified -notcontains $false)
        }
    }
}
