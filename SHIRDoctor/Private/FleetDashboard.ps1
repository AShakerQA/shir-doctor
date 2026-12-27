function Assert-SHIRFleetScope($Group, $Factory, $Runtime, $VM, $VMGroup) {
    Assert-SHIRTarget $Group $Factory $Runtime
    if ($null -ne $VM) { Assert-SHIRResourceName VM $VM }
    if ($null -ne $VMGroup) {
        Assert-SHIRResourceName Group $VMGroup
        if (!$VM) { throw 'A VM group requires an explicit VM.' }
    }
}

function ConvertTo-SHIRFleetRequest($Target, $Hours) {
    # The standalone interface accepts PowerShell names without regard to case.
    # JSON maps can be case sensitive. Read each value by its original key once.
    $required = 'Environment', 'SubscriptionId', 'Context', 'ResourceGroupName', 'DataFactoryName', 'IntegrationRuntimeName'
    $fields = $required + @('VMName', 'VMResourceGroup', 'VMCPUWarning')
    $values = [hashtable]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($key in $Target.psbase.Keys) {
        if ($key -isnot [string] -or $key -cnotmatch '\A[A-Za-z]+\z' -or $key -notin $fields -or
            $values.ContainsKey($key) -or $null -eq $Target[$key]) { throw 'Invalid or duplicate fleet target field.' }
        $values.Add($key, $Target[$key])
    }
    foreach ($name in $required) {
        if (!$values.ContainsKey($name)) { throw "Missing field $name." }
    }
    if (!(Test-SHIRAttributionLabel $values.Environment)) { throw 'Invalid environment name.' }
    $id = $values.Context.Subscription.Id
    foreach ($value in $id, $values.SubscriptionId) {
        if (($value -isnot [string] -and $value -isnot [guid]) -or [string]::IsNullOrWhiteSpace($value)) {
            throw 'Invalid subscription identity.'
        }
    }
    if (![string]::Equals($values.SubscriptionId, $id, [StringComparison]::OrdinalIgnoreCase)) { throw 'Subscription mismatch.' }
    Assert-SHIRFleetScope $values.ResourceGroupName $values.DataFactoryName $values.IntegrationRuntimeName $values.VMName $values.VMResourceGroup
    if ($values.ContainsKey('VMCPUWarning') -and !(Test-SHIRMeasurement $values.VMCPUWarning -Whole)) {
        throw 'VMCPUWarning must be an integer.'
    }
    $params = @{LookbackHours = $Hours }
    foreach ($field in $fields) {
        if ($field -notin 'Environment', 'SubscriptionId' -and $values.ContainsKey($field)) { $params[$field] = $values[$field] }
    }
    @{Label = $values.Environment; Params = $params }
}

function Assert-SHIRFleetTarget($Targets, $Primary) {
    if ($Targets.Count -gt 9) { throw 'Specify up to nine extra runtimes.' }
    $seen = @{}
    $seen[$Primary] = $true
    foreach ($item in $Targets) {
        if ($item -isnot [hashtable]) { throw 'Use fleet target objects.' }
        foreach ($key in $item.psbase.Keys) {
            if (!(Test-SHIRExactName $key @('group','factory','runtime','vm','vmGroup')) -or
                $item[$key] -isnot [string] -or !$item[$key]) { throw 'Invalid fleet target field.' }
        }
        if (!$item.group -or !$item.factory -or !$item.runtime -or ($item.vmGroup -and !$item.vm)) { throw 'Check fleet target names.' }
        Assert-SHIRFleetScope $item.group $item.factory $item.runtime $item.vm $item.vmGroup
        $id = "$($item.group)/$($item.factory)/$($item.runtime)"
        if ($seen[$id]) { throw 'Duplicate fleet target.' }
        $seen[$id] = $true
    }
}

function Get-SHIRFleetRow($Day, $Label) {
    $validWrites = Test-SHIRWriteTotal $Day.Pipeline
    [pscustomobject]@{
        Target       = $Label
        Health       = ($Day.Assessment.Health ?? 'Unknown')
        Complete     = [bool]$Day.Complete
        Online       = (Get-SHIRNodeInventory $Day).Exact
        Availability = if (Test-SHIRAvailabilityBreakdown $Day) { $Day.Availability.ObservedPercent }
        VMCPU        = $Day.VM.PeakCPU
        PeakQueue    = if (Test-SHIRSignalIdentity $Day QueueLength) { ($Day.Assessment.Summary | Where-Object Name -EQ QueueLength).Max }
        Runs         = $Day.Pipeline.FactoryRuns
        Failed       = $Day.Pipeline.FactoryFailures
        Copies       = $(if ($validWrites) { $Day.Pipeline.SuccessfulCopies })
        Bytes        = $(if ($validWrites) { $Day.Pipeline.SuccessfulCopyBytes })
        Status       = $(if (!$Day) { 'ReadFailed' } elseif (!$Day.Complete) { 'Incomplete' } else { 'Collected' })
    }
}

function Get-SHIRFleetDashboard($Report, $Targets, $Context, $MaxRuns, $CPUWarning, $VMCPUWarning, $QueueWarning) {
    $primary = $Report.Target -split '/', 2
    Get-SHIRFleetRow $Report "$($primary[1])/$($Report.Runtime)"
    foreach ($item in $Targets) {
        $options = @{
            ResourceGroupName      = $item.group
            DataFactoryName        = $item.factory
            IntegrationRuntimeName = $item.runtime
            VMName                 = $item.vm
            VMResourceGroup        = ($item.vmGroup ?? $item.group)
            LookbackHours          = $Report.Hours
            EndUtc                 = $Report.EndUtc
            Context                = $Context
            IncludePipeline        = $Report.Requested.Pipeline
            MaxRuns                = $MaxRuns
            CPUWarning             = $CPUWarning
            VMCPUWarning           = $VMCPUWarning
            QueueWarning           = $QueueWarning
        }
        try { $day = Invoke-SHIRDailyReport @options -ErrorAction Stop }
        catch { $day = $null }
        Get-SHIRFleetRow $day "$($item.group)/$($item.factory)/$($item.runtime)"
    }
}
