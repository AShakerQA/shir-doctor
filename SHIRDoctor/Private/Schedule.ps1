function Assert-SHIRSchedule([array]$Schedule) {
    if ($Schedule.Count -gt 500) { throw 'Specify at most 500 pipeline targets.' }
    $fields = [string[]]@('name','expectedRuns','deadlineUtc','maximumDurationMinutes','minimumFilesWritten')
    $seen = @{}
    foreach ($item in $Schedule) {
        if ($item -isnot [hashtable] -or !(Test-SHIRAttributionLabel $item.name) -or $seen[$item.name]) { throw 'Specify distinct pipeline names.' }
        $seen[$item.name] = $true
        foreach ($key in $item.psbase.Keys) {
            if (!(Test-SHIRExactName $key $fields)) { throw 'Unknown schedule option.' }
        }
        foreach ($key in 'expectedRuns', 'maximumDurationMinutes', 'minimumFilesWritten') {
            if ($key -eq 'expectedRuns' -or $item.ContainsKey($key)) {
                if (($item[$key] -isnot [long] -and $item[$key] -isnot [int]) -or $item[$key] -lt 1) { throw 'Supply positive integer targets.' }
            }
        }
        if ($item.ContainsKey('deadlineUtc') -and ($item.deadlineUtc -isnot [string] -or $item.deadlineUtc -notmatch '\A([01][0-9]|2[0-3]):[0-5][0-9]\z')) { throw 'Expected UTC HH:mm.' }
    }
}
