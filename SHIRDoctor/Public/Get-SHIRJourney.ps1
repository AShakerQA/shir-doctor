function Get-SHIRJourney {
    <#
    .SYNOPSIS
    Pair explicitly classified delivery and archive observations within each run.
    .EXAMPLE
    Get-SHIRJourney $report.Pipeline
    #>
    param([Parameter(Mandatory)]$Pipeline)
    $stages = @($Pipeline.Copies | Where-Object { $_.Role -in 'Delivery', 'Archive' -and $_.RunId })
    foreach ($group in $stages | Group-Object RunId, Pipeline) {
        $items = $group.Group
        $send = @($items | Where-Object Role -EQ Delivery)
        $save = @($items | Where-Object Role -EQ Archive)
        $state = if ($send.Count -gt 1 -or $save.Count -gt 1) { 'Ambiguous' }
        elseif ($send.Status -contains 'Failed') { 'DeliveryFailed' }
        elseif ($send.Status -notcontains 'Succeeded') { 'Unknown' }
        elseif ($save.Status -contains 'Failed') { 'ArchiveFailed' }
        elseif ($save.Status -contains 'Succeeded') { 'BothSucceeded' }
        elseif (!$save.Count -and !$Pipeline.Incomplete -and $items[0].RunStatus -in 'Succeeded', 'Failed', 'Cancelled') { 'ArchiveNotObserved' }
        else { 'Unknown' }
        $delivery = if ($send.Count -eq 1 -and $send[0].Status -eq 'Succeeded') { $send[0].Bytes }
        $archive = if ($save.Count -eq 1 -and $save[0].Status -eq 'Succeeded') { $save[0].Bytes }
        [pscustomobject]@{
            Pipeline      = $items[0].Pipeline
            RunId         = $items[0].RunId
            State         = $state
            Deliveries    = $send.Count
            Archives      = $save.Count
            DeliveryBytes = $delivery
            ArchiveBytes  = $archive
            CombinedBytes = $(if ($null -ne $delivery -and $null -ne $archive) { [decimal]$delivery + [decimal]$archive })
        }
    }
}
