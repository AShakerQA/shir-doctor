function Format-SHIRCoverageRow {
    param($Signal, $Purpose, $Check, $Requested, $Observed, $Partial, $Unreliable)

    $state = if (!$Requested) { 'Skipped' }
    elseif ($Unreliable) { 'Unreliable' }
    elseif (!$Observed) { 'Missing' }
    elseif ($Partial) { 'Partial' }
    else { 'Available' }

    [pscustomobject]@{
        Signal    = $Signal
        State     = $state
        Purpose   = $Purpose
        NextCheck = $(if ($state -notin 'Skipped', 'Available') { $Check })
    }
}

function Get-SHIRCoverage($Report, $IncludeActivityLog) {
    $request = $Report.Requested
    $vm = $Report.VM
    $minimum = Get-SHIRMinimumSampleCount $Report.Hours
    foreach ($row in $Report.Assessment.Summary) {
        $flat = $row.Name -eq 'CpuPercentage' -and $row.Samples -ge 60 -and $row.Min -eq $row.Max
        $runtime = @{
            Requested  = $true
            Observed   = $row.Samples
            Partial    = !$row.Verified
            Unreliable = $flat -or $row.Invalid -or !(Test-SHIRSignalIdentity $Report $row.Name)
            Purpose    = 'Runtime load and availability'
            Check      = 'Compare ADF metrics and local SHIR counter evidence.'
        }
        Format-SHIRCoverageRow $row.Name @runtime
    }

    $cpu = @{
        Requested  = $request.VM
        Observed   = $vm.CPUSamples
        Partial    = $vm.CPUSamples -lt $minimum
        Unreliable = $vm.CPUSamples -and 'Percentage CPU' -in $vm.CollectionErrors.Metric
        Check      = 'Check VM scope and CPU samples.'
    }
    Format-SHIRCoverageRow VMCPU 'Host pressure' @cpu

    $memory = @{
        Requested  = $request.VM
        Observed   = $vm.AvailableMemory.Samples
        Partial    = $vm.AvailableMemory.Samples -lt $minimum
        Unreliable = $vm.AvailableMemory.Samples -and 'Available Memory Bytes' -in $vm.CollectionErrors.Metric
        Check      = 'Check memory metric support and guest counters.'
    }
    Format-SHIRCoverageRow VMMemory 'Memory headroom' @memory

    $evidence = Get-SHIRGuestEvidence $Report
    foreach ($signal in 'Disk', 'Memory') {
        $guest = @{
            Requested  = $request.Guest
            Observed   = $evidence.Counts[$signal]
            Partial    = $evidence.Sparse[$signal] -or ($Report.Gaps -like "Guest threshold coverage for $signal*")
            Unreliable = $Report.Guest -and !$evidence.Valid
            Check      = 'Check workspace access, collection rules and selected volumes.'
        }
        Format-SHIRCoverageRow "Guest$signal" 'Guest capacity' @guest
    }

    $factory = @{
        Requested = $request.Pipeline
        Observed  = $Report.Pipeline
        Check     = 'Check factory run query access.'
    }
    Format-SHIRCoverageRow FactoryRuns 'Factory outcomes' @factory

    $activities = @{
        Requested = $request.Pipeline
        Observed  = $Report.Pipeline.RunsInspected
        Partial   = $Report.Pipeline.Incomplete
        Check     = 'Check for recent runs, activity access and inspection limit.'
    }
    Format-SHIRCoverageRow ActivityDetails 'Transfer attribution' @activities

    $errors = $Report.Timeline.Errors
    $log = @{
        Requested = $IncludeActivityLog
        Observed  = $Report.Timeline.ReadableLogScopes -gt 0
        Partial   = [bool]$errors
        Check     = 'Check activity log access and record limits.'
    }
    Format-SHIRCoverageRow ActivityLog 'Control plane events' @log
}
