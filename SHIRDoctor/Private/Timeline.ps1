function Get-SHIRTimeline($Report, $Cache, $Limit, $Context, $IncludeLog) {
    $events = [Collections.Generic.List[object]]::new()
    $errors = [Collections.Generic.List[string]]::new()
    $readableScopes = 0
    function Add-Observation($At, $Source, $Kind, $Name) {
        if ($null -eq $At) { return }
        $utc = ConvertTo-SHIRUtcDate $At
        if (!$utc) {
            if (!$errors.Contains("$Source/InvalidTime")) { $errors.Add("$Source/InvalidTime") }
            return
        }
        if ($utc -ge $Report.StartUtc -and $utc -lt $Report.EndUtc) {
            $events.Add([pscustomobject]@{
                    Utc     = $utc
                    Source  = $Source
                    Event   = $Kind
                    Subject = $Name
                })
        }
    }
    foreach ($period in $Report.Availability.Periods) {
        Add-Observation $period.StartUtc SHIR ZeroNodes "$($period.Minutes) min"
        Add-Observation $period.EndUtc SHIR ZeroObservationEnded ''
    }
    $cpu = $Cache['Percentage CPU']
    foreach ($t in $cpu.Keys) {
        if ($cpu[$t] -ge $Limit) { Add-Observation $t VM HighCPU "$($cpu[$t])%" }
    }
    foreach ($run in $Report.Pipeline.ObservedRuns) {
        if ($run.Status -in 'Failed', 'Cancelled') { Add-Observation $run.End Factory $run.Status $run.Pipeline }
    }
    foreach ($copy in $Report.Pipeline.Copies) {
        if ($copy.Status -in 'Failed', 'Cancelled') { Add-Observation $copy.EndUtc Copy $copy.Status "$($copy.Pipeline)/$($copy.Activity)" }
    }
    if ($IncludeLog) {
        $sub, $rg, $factory = $Report.Target -split '/'
        $scopes = @{Factory = "/subscriptions/$sub/resourceGroups/$rg/providers/Microsoft.DataFactory/factories/$factory" }
        if ($Report.VMName) { $scopes.VM = "/subscriptions/$sub/resourceGroups/$($Report.VMResourceGroup)/providers/Microsoft.Compute/virtualMachines/$($Report.VMName)" }
        foreach ($scope in $scopes.Keys) {
            $query = @{
                ResourceId = $scopes[$scope]
                StartTime  = $Report.StartUtc
                EndTime    = $Report.EndUtc
                MaxRecord  = 200
            }
            try {
                $entries = @(Invoke-SHIRRead Get-AzActivityLog $query $Context)
                if ($entries.Count -ge 200) { $errors.Add("$scope/Limit") }
                # Empty success is evidence of a readable scope. Invalid rows
                # alone cannot establish that no activity occurred.
                $readable = !$entries.Count
                foreach ($entry in $entries) {
                    $stamp = ConvertTo-SHIRUtcDate $entry.EventTimestamp
                    if (!$stamp) {
                        if (!$errors.Contains('ActivityLog/InvalidTime')) { $errors.Add('ActivityLog/InvalidTime') }
                        continue
                    }
                    $readable = $true
                    $op = [string]($entry.OperationName.Value ?? $entry.OperationName)
                    if ($op -notmatch '\A[A-Za-z0-9./_-]{1,180}\z') { $op = 'OtherOperation' }
                    Add-Observation $stamp ActivityLog $op $scope
                }
                if ($readable) { $readableScopes++ }
            }
            catch { $errors.Add("$scope/$(Get-SHIRFailureCode $_)") }
        }
    }
    [pscustomobject]@{
        ReadableLogScopes = $readableScopes
        Events = @($events | Sort-Object Utc, Source, Event, Subject)
        Errors = $errors.ToArray()
    }
}
