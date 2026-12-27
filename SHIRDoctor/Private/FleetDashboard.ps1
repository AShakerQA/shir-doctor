function Assert-SHIRFleetTarget($Targets, $Primary) {
    if ($Targets.Count -gt 9) { throw 'Specify up to nine extra runtimes.' }
    $seen = @{}
    $seen[$Primary] = $true
    foreach ($item in $Targets) {
        if ($item -isnot [hashtable]) { throw 'Use fleet target objects.' }
        foreach ($key in $item.psbase.Keys) {
            if ($key -cnotin 'group', 'factory', 'runtime', 'vm', 'vmGroup' -or $item[$key] -isnot [string] -or
                $item[$key] -cnotmatch '\A[a-zA-Z0-9_.()-]{1,90}\z' -or $item[$key] -in '.', '..') { throw 'Invalid fleet target field.' }
        }
        if (!$item.group -or !$item.factory -or $item.runtime -notmatch '\A[a-zA-Z0-9-]+\z' -or ($item.vmGroup -and !$item.vm)) { throw 'Check fleet target names.' }
        Assert-SHIRTarget $item.group $item.factory $item.runtime
        if ($item.vm) { Assert-SHIRResourceName VM $item.vm }
        if ($item.vmGroup) { Assert-SHIRResourceName Group $item.vmGroup }
        $id = "$($item.group)/$($item.factory)/$($item.runtime)"
        if ($seen[$id]) { throw 'Duplicate fleet target.' }
        $seen[$id] = $true
    }
}

function Get-SHIRFleetRow($Day, $Label) {
    [pscustomobject]@{
        Target       = $Label
        Health       = ($Day.Assessment.Health ?? 'Unknown')
        Complete     = [bool]$Day.Complete
        Online       = $(if ($Day.Nodes) { @($Day.Nodes | Where-Object { Test-SHIROnlineStatus $_.Status }).Count })
        Availability = $Day.Availability.ObservedPercent
        VMCPU        = $Day.VM.PeakCPU
        PeakQueue    = ($Day.Assessment.Summary | Where-Object Name -EQ QueueLength).Max
        Runs         = $Day.Pipeline.FactoryRuns
        Failed       = $Day.Pipeline.FactoryFailures
        Copies       = $Day.Pipeline.SuccessfulCopies
        Bytes        = $Day.Pipeline.SuccessfulCopyBytes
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
