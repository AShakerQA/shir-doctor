function Get-SHIRInventory {
    <#
    .SYNOPSIS
    List self-hosted runtimes in one resource group.
    .EXAMPLE
    Get-SHIRInventory -ResourceGroupName rg-demo
    #>
    param([Parameter(Mandatory)][string]$ResourceGroupName, $Context = (Get-AzContext))
    $query = @{ResourceGroupName = $ResourceGroupName }
    foreach ($factory in Invoke-SHIRRead Get-AzDataFactoryV2 $query $Context) {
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
    param([string]$ResourceGroupName, [string]$DataFactoryName, [string]$IntegrationRuntimeName, $Context = (Get-AzContext))
    $scope = @{ResourceGroupName = $ResourceGroupName; DataFactoryName = $DataFactoryName; Name = $IntegrationRuntimeName }
    $status = Invoke-SHIRRead Get-AzDataFactoryV2IntegrationRuntime ($scope + @{Status = $true }) $Context
    try { $jobs = (Invoke-SHIRRead Get-AzDataFactoryV2IntegrationRuntimeMetric $scope $Context).Nodes }
    catch { $jobs = @() }
    foreach ($node in $status.Nodes) {
        $match = $jobs | Where-Object NodeName -EQ $node.NodeName | Select-Object -First 1
        [pscustomobject]@{Name = $node.NodeName; Status = $node.Status; Version = $node.Version; Jobs = $match.ConcurrentJobsRunning; Limit = $match.ConcurrentJobsLimit }
    }
}

function Get-SHIRMetric {
    <#
    .SYNOPSIS
    Read one-minute runtime averages with explicit runtime filtering.
    .EXAMPLE
    Get-SHIRMetric rg-demo adf-demo ir-demo
    #>
    param([string]$ResourceGroupName, [string]$DataFactoryName,
        [ValidatePattern('^[A-Za-z0-9-]+$')][string]$IntegrationRuntimeName,
        [ValidateRange(1, 168)][int]$LookbackHours = 24, $Context = (Get-AzContext), [datetime]$End = [datetime]::UtcNow)
    $query = Get-SHIRWindow $End $LookbackHours
    $query.ResourceId = "/subscriptions/$($Context.Subscription.Id)/resourceGroups/$ResourceGroupName/providers/Microsoft.DataFactory/factories/$DataFactoryName"
    $query.MetricFilter = "IntegrationRuntimeName eq '$IntegrationRuntimeName'"
    foreach ($key in 'CpuPercentage', 'AvailableMemory', 'AvailableNodeNumber', 'QueueLength', 'AverageTaskPickupDelay') {
        $query.MetricName = "IntegrationRuntime$key"
        try {
            $data = (Invoke-SHIRRead Get-AzMetric $query $Context).Data
            $points = @($data | Where-Object { $null -ne $_.Average } | Select-Object TimeStamp, Average)
        }
        catch { $points = @() }
        [pscustomobject]@{Name = $key; Points = $points }
    }
}

function Get-SHIRVMHealth {
    <#
    .SYNOPSIS
    Read an explicitly mapped Azure VM power state and peak minute-average CPU.
    .EXAMPLE
    Get-SHIRVMHealth rg-demo vm-demo
    #>
    param([string]$ResourceGroupName, [string]$VMName, [ValidateRange(1, 168)][int]$LookbackHours = 24, $Context = (Get-AzContext), [datetime]$End = [datetime]::UtcNow)
    $vm = Invoke-SHIRRead Get-AzVM @{ResourceGroupName = $ResourceGroupName; Name = $VMName; Status = $true } $Context
    $query = Get-SHIRWindow $End $LookbackHours
    $query.ResourceId = "/subscriptions/$($Context.Subscription.Id)/resourceGroups/$ResourceGroupName/providers/Microsoft.Compute/virtualMachines/$VMName"
    $query.MetricName = 'Percentage CPU'
    $metrics = Invoke-SHIRRead Get-AzMetric $query $Context
    $cpu = @($metrics.Data | Where-Object { $null -ne $_.Average } | ForEach-Object { $_.Average })
    $io = @{}
    $query.AggregationType = 'Total'
    foreach ($counter in 'Disk Read Bytes', 'Disk Write Bytes', 'Network In Total', 'Network Out Total') {
        $query.MetricName = $counter
        try {
            $series = (Invoke-SHIRRead Get-AzMetric $query $Context).Data
            $valid = @($series | Where-Object { $null -ne $_.Total })
            $io[$counter] = [pscustomobject]@{
                Samples = $valid.Count
                Bytes   = $(if ($valid.Count) { ($valid | Measure-Object Total -Sum).Sum })
            }
        }
        catch { $io[$counter] = [pscustomobject]@{Samples = 0; Bytes = $null } }
    }
    [pscustomobject]@{IO = $io; Power = ($vm.Statuses.Code | Where-Object { $_ -like 'PowerState/*' } | Select-Object -First 1); PeakCPU = ($cpu | Measure-Object -Maximum).Maximum; CPUSamples = $cpu.Count }
}
