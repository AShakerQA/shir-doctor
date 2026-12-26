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
