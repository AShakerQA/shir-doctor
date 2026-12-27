function Assert-SHIRPolicy([hashtable]$Policy) {
    $limits = @{
        cpuWarningPercent     = 100
        minimumMemoryMB       = 2147483647
        minimumDiskFreeGB     = 1048576
        maximumQueueSeconds   = 2147483647
        minimumOnlineNodes    = 10000
        maximumFailurePercent = 100
    }
    if ($Policy.psbase.Count -ne 1 -or !$Policy.ContainsKey('thresholds') -or $Policy.thresholds -isnot [hashtable] -or !$Policy.thresholds.psbase.Count) {
        throw 'Provide a nonempty thresholds object.'
    }
    foreach ($key in $Policy.thresholds.psbase.Keys) {
        $v = $Policy.thresholds[$key]
        if ($key -isnot [string] -or [array]::IndexOf([string[]]$limits.Keys, $key) -lt 0 -or
            ($v -isnot [int] -and $v -isnot [long]) -or
            $v -lt 0 -or $v -gt $limits[$key] -or (!$v -and $key -like 'minimum*')) { throw 'Invalid policy threshold.' }
    }
}

function Get-SHIRPolicyState($Rule, $Observed, $Limit) {
    if ($null -eq $Observed) { return 'Unknown' }
    if ($Rule -like 'minimum*') {
        if ($Observed -lt $Limit) { return 'Breach' }
    }
    elseif ($Observed -gt $Limit) { return 'Breach' }
    return 'Pass'
}

function Get-SHIRGuestPolicyEvidence($Counters, $Signal, $Volumes) {
    # A sparse counter can establish a low minimum. A pass needs coverage
    # for each selected drive (or for memory) and valid numeric readings.
    $covered = @{}
    if ($Signal -eq 'Memory') { $covered['Memory'] = $false }
    else { foreach ($drive in $Volumes) { $covered[$drive] = $false } }
    $minimum = $null
    $invalid = $false
    foreach ($row in $Counters) {
        if ($row.Signal -isnot [string] -or !$Signal.Equals($row.Signal, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $key = if ($Signal -eq 'Memory') { 'Memory' } else { $row.Volume }
        if ($key -isnot [string] -or !$covered.ContainsKey($key)) { continue }
        if ($row.Sufficient -isnot [bool] -or !(Test-SHIRMeasurement $row.MinimumMB)) {
            $invalid = $true
            continue
        }
        if ($row.Sufficient) { $covered[$key] = $true }
        if ($null -eq $minimum -or $row.MinimumMB -lt $minimum) { $minimum = $row.MinimumMB }
    }
    @{
        MinimumMB = $minimum
        Complete = !$invalid -and $covered.Count -gt 0 -and $covered.Values -notcontains $false
    }
}
