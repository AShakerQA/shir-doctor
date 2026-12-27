function Assert-SHIRPolicy([hashtable]$Policy) {
    $limits = @{
        cpuWarningPercent     = 100
        minimumMemoryMB       = 2147483647
        minimumDiskFreeGB     = 1048576
        maximumQueueSeconds   = 2147483647
        minimumOnlineNodes    = 10000
        maximumFailurePercent = 100
    }
    if ($Policy.psbase.Count -ne 1 -or !(Test-SHIRExactName @($Policy.psbase.Keys)[0] 'thresholds') -or
        $Policy.thresholds -isnot [hashtable] -or !$Policy.thresholds.psbase.Count) {
        throw 'Provide a nonempty thresholds object.'
    }
    foreach ($key in $Policy.thresholds.psbase.Keys) {
        $v = $Policy.thresholds[$key]
        if (!(Test-SHIRExactName $key $limits.Keys) -or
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

function Resolve-SHIRGuestVolume($Volumes) {
    # The Action accepts a comma-separated input. PowerShell also accepts an array.
    $labels = @($Volumes -split ', *')
    if ($labels.Count -gt 26 -or @($labels -cnotmatch '\A[A-Za-z]:\z').Count) {
        throw 'Specify Windows drive labels such as C:.'
    }
    $labels
}

function Read-SHIRGuestCounter {
    param($Row, $Source, $Start, $End, $Seen, [switch]$Collect, [switch]$Legacy)
    if ($Row -is [array]) { throw 'Invalid guest counter shape.' }
    $minimum = $Row.MinimumMB
    $samples = $Row.Samples
    $volume = $Row.Volume
    # Only the Azure adapter may supply invariant numeric strings.
    if ($Collect) {
        if ($minimum -is [string] -and $minimum -cmatch '\A[0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?\z') {
            $minimum = [double]::Parse($minimum, [cultureinfo]::InvariantCulture)
        }
        if ($samples -is [string] -and $samples -cmatch '\A[0-9]{1,5}\z') { $samples = [int]$samples }
    }
    if (!(Test-SHIRExactName $Row.Signal @('Memory','Disk')) -or !(Test-SHIRMeasurement $minimum) -or
        ($null -ne $volume -and ($volume -isnot [string] -or ($volume.Length -and !(Test-SHIRAttributionLabel $volume)))) -or
        ($Row.Signal -eq 'Disk' -and !$volume)) { throw 'Invalid guest counter.' }
    if ($Legacy) {
        if ($Row.Sufficient -isnot [bool]) { throw 'Invalid guest coverage.' }
        return $Row
    }

    # Each query groups by signal and volume. Independent sources may see different minima.
    if (!(Test-SHIRExactName $Source @('Perf','InsightsMetrics')) -or !(Test-SHIRMeasurement $samples -Whole) -or
        $samples -lt 1 -or $samples -gt ($End - $Start).TotalMinutes) { throw 'Invalid guest observation.' }
    $label = if ($volume -cmatch '\A[A-Za-z]:\z') { $volume.ToUpperInvariant() } else { $volume }
    if (!$Seen.Add("$Source/$($Row.Signal)/$label")) { throw 'Duplicate guest group.' }
    $latest = ConvertTo-SHIRUtcDate $Row.Latest
    if ($null -ne $Row.Latest -and (!$latest -or $latest -lt $Start -or $latest -ge $End)) {
        throw 'Invalid guest counter timestamp.'
    }
    [pscustomobject]@{
        Source     = $Source
        Signal     = $Row.Signal
        Volume     = $volume
        MinimumMB  = $minimum
        Samples    = [int]$samples
        Latest     = $latest
        Sufficient = ($samples -ge (Get-SHIRMinimumSampleCount ($End - $Start).TotalHours) -and
            $latest -ge $Start.AddMinutes($samples - 1))
    }
}

function Get-SHIRGuestEvidence($Report) {
    # Rebuild coverage from the report envelope. Minimal standalone callers may
    # supply only numeric minima and coverage flags, never a partial daily envelope.
    $guest = $Report.Guest
    $result = @{Valid = $true; Counts = @{}; Sparse = @{}; Values = @{}; Failed = $false}
    if (!$guest -or $guest -is [array]) { $result.Valid = $false; return $result }
    $rows = $guest.Counters
    if ($null -eq $rows -or $rows.Count -gt 2048) { $result.Valid = $false; return $result }
    $legacy = $Report.Schema -ne 2 -and $null -eq $guest.Sources -and $null -eq $guest.StartUtc -and
        $null -eq $guest.EndUtc -and $null -eq $guest.QueryErrors
    $start = $end = $null
    $counts = @{Perf = 0; InsightsMetrics = 0}
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if (!$legacy) {
        $start = ConvertTo-SHIRUtcDate $guest.StartUtc
        $end = ConvertTo-SHIRUtcDate $guest.EndUtc
        if ($rows -isnot [array] -or !$start -or !$end -or $end -le $start -or
            !(Test-SHIRMeasurement ($end - $start).TotalHours -Whole) -or ($end - $start).TotalHours -gt 168 -or
            (($Report.Schema -eq 2 -or $null -ne $Report.StartUtc) -and (ConvertTo-SHIRUtcDate $Report.StartUtc) -ne $start) -or
            (($Report.Schema -eq 2 -or $null -ne $Report.EndUtc) -and (ConvertTo-SHIRUtcDate $Report.EndUtc) -ne $end) -or
            ($null -ne $Report.Hours -and $Report.Hours -ne ($end - $start).TotalHours)) {
            $result.Valid = $false
            return $result
        }
    }
    # Mirror collection's per-source commit. A repeated group invalidates that
    # source in either order. A stale coverage flag cannot erase a measured low.
    $rejected = @{}
    $readings = @(foreach ($row in $rows) {
            try { $reading = Read-SHIRGuestCounter $row $row.Source $start $end $seen -Legacy:$legacy }
            catch {
                $result.Valid = $false
                if (!$legacy -and $row.Source -is [string]) { $rejected[$row.Source] = $true }
                continue
            }
            if (!$legacy) {
                $counts[$reading.Source]++
                if ($row.Sufficient -isnot [bool] -or $row.Sufficient -ne $reading.Sufficient) { $result.Valid = $false }
            }
            $reading
        })
    foreach ($reading in $readings) {
        if (!$legacy -and $rejected[$reading.Source]) { continue }
        $signal = $reading.Signal
        $result.Counts[$signal]++
        if (!$reading.Sufficient) { $result.Sparse[$signal] = $true }
        # A non-drive mount point is legitimate telemetry, but cannot satisfy a Windows drive selector.
        if ($signal -eq 'Disk' -and $reading.Volume -cnotmatch '\A[A-Za-z]:\z') { continue }
        $name = if ($signal -eq 'Memory') { 'Memory' } else { "Disk/$($reading.Volume)" }
        if (!$result.Values.ContainsKey($name)) { $result.Values[$name] = @{MinimumMB = $reading.MinimumMB; Covered = $false} }
        $value = $result.Values[$name]
        if ($reading.MinimumMB -lt $value.MinimumMB) { $value.MinimumMB = $reading.MinimumMB }
        if ($reading.Sufficient) { $value.Covered = $true }
    }
    if ($legacy) { return $result }

    $errors = $guest.QueryErrors
    $failed = @(Get-SHIRFieldName $errors)
    $sources = @(Get-SHIRFieldName $guest.Sources)
    if (($errors -isnot [Collections.IDictionary] -and $errors -isnot [pscustomobject]) -or
        $failed -cnotmatch '\A(?:Perf|InsightsMetrics)\z' -or $sources.Count -ne 2 -or
        $sources -cnotmatch '\A(?:Perf|InsightsMetrics)\z') { $result.Valid = $false }
    $result.Failed = $failed.Count -gt 0
    foreach ($source in $counts.Keys) {
        if ($counts[$source] -gt 1024 -or ($counts[$source] -and $failed -contains $source) -or
            $errors.$source -eq 'InvalidGuestEvidence') { $result.Valid = $false }
        $expected = if ($counts[$source]) { 'Available' } elseif ($failed -contains $source) { 'QueryFailed' } else { 'NoData' }
        if ($guest.Sources.$source -isnot [string] -or !$expected.Equals($guest.Sources.$source)) { $result.Valid = $false }
    }
    return $result
}

function Get-SHIRGuestPolicyEvidence($Evidence, $Signal, $Volumes) {
    # A low observation still proves a breach if a different drive is missing,
    # another source is sparse or a stored coverage flag is stale.
    $names = if ($Signal -eq 'Memory') { 'Memory' } else { foreach ($drive in $Volumes) { "Disk/$drive" } }
    $complete = $Evidence.Valid -and [bool]$names
    $minimum = $null
    foreach ($name in $names) {
        $value = $Evidence.Values[$name]
        if (!$value.Covered) { $complete = $false }
        if ($value -and ($null -eq $minimum -or $value.MinimumMB -lt $minimum)) { $minimum = $value.MinimumMB }
    }
    @{MinimumMB = $minimum; Complete = $complete}
}
