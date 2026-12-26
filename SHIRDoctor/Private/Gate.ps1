function Get-SHIRGateField($Object, [string[]]$Names) {
    $keys = if ($Object -is [Collections.IDictionary]) { $Object.psbase.Keys } else { $Object.PSObject.Properties.Name }
    $fields = @{}
    foreach ($key in $keys) {
        # Preserve absent keys. The schema distinguishes missing sources from explicit nulls.
        if ($Names -notcontains $key) { continue }
        if ([array]::IndexOf($Names, $key) -lt 0) { throw 'Ambiguous gate field.' }
        $fields[$key] = $Object.$key
    }
    return $fields
}

function Test-SHIRGateContract($Report) {
    try {
        # Validate only gate fields. Reports can contain thousands of detailed run and copy records.
        $data = Get-SHIRGateField $Report @(
            'Schema', 'ModuleVersion', 'Target', 'Runtime', 'StartUtc', 'EndUtc', 'Hours', 'Requested',
            'Nodes', 'VM', 'Assessment', 'Pipeline', 'Guest', 'Gaps', 'Complete', 'PolicyResults'
        )
        if ($null -ne $data.Pipeline) {
            $counts = 'FactoryRuns', 'FactoryFailures', 'RunsSelected', 'RunsInspected', 'RunsNotSelected', 'RunsFailedToInspect'
            $data.Pipeline = Get-SHIRGateField $data.Pipeline ($counts + 'WindowBasis' + 'Incomplete' + 'Copies')
            if ($data.Pipeline.Copies -isnot [array] -or $data.Pipeline.Incomplete -isnot [bool]) { return $false }
            $data.Pipeline.Copies = @()
            foreach ($count in $counts) {
                if (!(Test-SHIRMeasurement $data.Pipeline.$count -Whole)) { return $false }
            }
            $pipeline = $data.Pipeline
            if ($pipeline.FactoryFailures -gt $pipeline.FactoryRuns -or
                $pipeline.RunsSelected + $pipeline.RunsNotSelected -ne $pipeline.FactoryRuns -or
                $pipeline.RunsInspected + $pipeline.RunsFailedToInspect -ne $pipeline.RunsSelected) { return $false }
            if (!$pipeline.Incomplete -and ($pipeline.RunsNotSelected -or $pipeline.RunsFailedToInspect)) { return $false }
        }
        $json = ConvertTo-Json -InputObject $data -Depth 12 -Compress -WarningAction Stop -ErrorAction Stop
        if (!(Test-Json -Json $json -SchemaFile "$PSScriptRoot/../daily.schema.json" -ErrorAction Stop)) { return $false }
        if (!$data.Target.Trim() -or !$data.Runtime.Trim()) { return $false }
        $window = [datetimeoffset]$data.EndUtc - [datetimeoffset]$data.StartUtc
        return $window.TotalHours -eq $data.Hours
    }
    catch { return $false }
}

function Test-SHIRRuntimeEvidence($Report, $Minimum) {
    $signals = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($row in $Report.Assessment.Summary) {
        if ($row.Name -isnot [string] -or !$signals.Add($row.Name) -or $row.Verified -isnot [bool] -or
            $row.Definition -isnot [string] -or !$row.Definition.Trim() -or
            !(Test-SHIRMeasurement $row.Samples -Whole) -or !(Test-SHIRMeasurement $row.Invalid -Whole)) { return $false }
        if ($row.Samples -gt 60 * $Report.Hours) { return $false }
        if (!$row.Samples -and !$Report.Complete) { continue }
        foreach ($field in 'Min', 'Mean', 'Max') {
            if (!(Test-SHIRMeasurement $row.$field)) { return $false }
        }
        if ($row.Min -gt $row.Max -or ($row.Name -eq 'AvailableNodeNumber' -and $row.Min -lt 1)) { return $false }
        # Averaging repeated floating-point values can round slightly outside the observed range.
        $tolerance = [math]::Max(1.0, [double]$row.Max) * 1e-10
        if ($row.Mean -lt $row.Min - $tolerance -or $row.Mean -gt $row.Max + $tolerance) { return $false }
        if ($row.Name -eq 'AvailableMemory' -and $row.Min -le 0) { return $false }
        if ($row.Name -eq 'CpuPercentage' -and $row.Max -gt 100) { return $false }
        if (!$Report.Complete) { continue }
        if ($row.Invalid -or $row.Samples -lt $Minimum) { return $false }
        if ($row.Name -eq 'CpuPercentage' -and $row.Samples -ge 60 -and $row.Min -eq $row.Max) {
            if (!$Report.Assessment.Cautions) { return $false }
        }
        elseif (!$row.Verified) { return $false }
    }
    foreach ($name in 'CpuPercentage', 'AvailableMemory', 'AvailableNodeNumber', 'QueueLength', 'AverageTaskPickupDelay') {
        if (!$signals.Contains($name)) { return $false }
    }
    if ($Report.Complete -and !$Report.Nodes.Count) { return $false }
    foreach ($node in $Report.Nodes) {
        if ($node.Status -eq 'Offline') { return $false }
        if ($Report.Complete -and ($node.Status -isnot [string] -or !$node.Status.Trim() -or !$node.Limit -or
            !(Test-SHIRMeasurement $node.Limit -Whole) -or !(Test-SHIRMeasurement $node.Jobs -Whole))) { return $false }
        if ($node.Status -and $node.Status -ne 'Online' -and $Report.Assessment.Health -eq 'Healthy') { return $false }
    }
    return $true
}

function Test-SHIRHostEvidence($Report, $Minimum) {
    $vm = $Report.VM
    if ($vm.Power -and ($vm.Power -isnot [string] -or $vm.Power -ne 'PowerState/running')) { return $false }
    if ($null -ne $vm.PeakCPU -and (!(Test-SHIRMeasurement $vm.PeakCPU) -or $vm.PeakCPU -gt 100)) { return $false }
    if (!$Report.Complete) { return $true }
    if ($Report.Requested.VM) {
        $maximum = $Report.Hours * 60
        if (!$vm.Power -or $null -eq $vm.PeakCPU -or !(Test-SHIRMeasurement $vm.CPUSamples -Whole) -or
            $vm.CPUSamples -lt $Minimum -or $vm.CPUSamples -gt $maximum) { return $false }
        foreach ($counter in 'Disk Read Bytes', 'Disk Write Bytes', 'Network In Total', 'Network Out Total') {
            $io = $vm.IO.$counter
            if (!(Test-SHIRMeasurement $io.Bytes) -or !(Test-SHIRMeasurement $io.Samples -Whole) -or
                $io.Samples -lt $Minimum -or $io.Samples -gt $maximum) { return $false }
        }
    }
    if ($Report.Requested.Guest) {
        $rows = $Report.Guest.Counters
        if (!$Report.Requested.VM -or $rows -isnot [array]) { return $false }
        $errors = $Report.Guest.QueryErrors
        if ($errors -is [Collections.IDictionary]) {
            if ($errors.psbase.Count) { return $false }
        }
        elseif ($errors.PSObject.Properties.Name) { return $false }
        foreach ($row in $rows) {
            if ($row.Signal -isnot [string] -or $row.Sufficient -isnot [bool] -or !$row.Sufficient) { return $false }
        }
        if ($rows.Signal -notcontains 'Memory' -or $rows.Signal -notcontains 'Disk') { return $false }
    }
    return $true
}

function Test-SHIRDailyEvidence($Report) {
    if ($Report.Complete -isnot [bool] -or $Report.Gaps -isnot [array]) { return $false }
    if ($Report.Assessment.Summary -isnot [array] -or $Report.Nodes -isnot [array]) { return $false }
    if (!(Test-SHIRGateContract $Report)) { return $false }
    $thresholds = @{}
    foreach ($policy in $Report.PolicyResults) {
        if ($policy.Rule -isnot [string] -or $thresholds.ContainsKey($policy.Rule)) { return $false }
        $thresholds[$policy.Rule] = $policy.Limit
    }
    if ($thresholds.Count) {
        try { Assert-SHIRPolicy @{thresholds = $thresholds} }
        catch { return $false }
        foreach ($policy in $Report.PolicyResults) {
            if ($null -ne $policy.Observed -and !(Test-SHIRMeasurement $policy.Observed)) { return $false }
            $state = Get-SHIRPolicyState $policy.Rule $policy.Observed $policy.Limit
            if ($policy.State -isnot [string] -or $policy.State -cne $state) { return $false }
        }
    }
    foreach ($field in 'Critical', 'Warnings', 'Missing', 'Cautions') {
        $items = $Report.Assessment.$field
        if ($items -isnot [array]) { return $false }
        foreach ($item in $items) {
            if ($item -isnot [string] -or !$item.Trim()) { return $false }
        }
    }
    foreach ($gap in $Report.Gaps) {
        if ($gap -isnot [string] -or !$gap.Trim()) { return $false }
    }
    if ($Report.Complete -and ($Report.Assessment.Missing.Count -or $Report.Pipeline.Incomplete)) { return $false }
    foreach ($source in 'Pipeline', 'Guest', 'VM') {
        if ($Report.Requested.$source) {
            if ($Report.Complete -and $null -eq $Report.$source) { return $false }
        }
        elseif ($null -ne $Report.$source) { return $false }
    }
    $minimum = Get-SHIRMinimumSampleCount $Report.Hours
    if (!(Test-SHIRRuntimeEvidence $Report $minimum)) { return $false }
    return Test-SHIRHostEvidence $Report $minimum
}
