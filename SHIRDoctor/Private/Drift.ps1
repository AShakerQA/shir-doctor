function Get-SHIRDrift($Report, $Previous) {
    if (!$Previous) { return }
    function Read-Snapshot($Day) {
        $data = @{}
        foreach ($node in $Day.Nodes) {
            if (!$node.Name) { continue }
            $data["Node/$($node.Name)/Registered"] = 'Yes'
            if ($node.Version) { $data["Node/$($node.Name)/Version"] = $node.Version }
            if ($null -ne $node.Limit) { $data["Node/$($node.Name)/Slots"] = $node.Limit }
        }
        if ($Day.VMName) { $data['MappedVM'] = "$($Day.VMResourceGroup)/$($Day.VMName)" }
        foreach ($row in $Day.Audit) {
            if ($row.State -eq 'Unknown' -or $row.Check -in 'Guest', 'Redundancy', 'ConsistentVersions') { continue }
            $key = "Audit/$($row.Check)"
            if ($row.Check -in 'CollectionRules', 'MonitorAgent', 'VMSize') { $key = "$($data['MappedVM'])/$key" }
            $data[$key] = "$($row.State) $($row.Detail)"
        }
        $data
    }
    $before = Read-Snapshot $Previous
    $after = Read-Snapshot $Report
    $inventory = $Previous.Nodes -and $Report.Nodes -and $Previous.CollectionErrors.Metric -notcontains 'Nodes' -and $Report.CollectionErrors.Metric -notcontains 'Nodes'
    foreach ($key in @($before.Keys) + @($after.Keys) | Sort-Object -Unique) {
        if ($key -like 'Node/*/Registered' -and $inventory) {
            if (!$before.ContainsKey($key)) { $before[$key] = 'No' }
            if (!$after.ContainsKey($key)) { $after[$key] = 'No' }
        }
        if ($before.ContainsKey($key) -and $after.ContainsKey($key) -and $before[$key] -ne $after[$key]) {
            [pscustomobject]@{Setting = $key; Previous = $before[$key]; Current = $after[$key] }
        }
    }
}
