function Get-SHIRJourney {
    <#
    .SYNOPSIS
    Pair explicitly classified delivery and archive observations within each run.
    .EXAMPLE
    Get-SHIRJourney $report.Pipeline
    #>
    param([Parameter(Mandatory)]$Pipeline)
    $stages = @($Pipeline.Copies | Where-Object { ('Delivery'.Equals($_.Role) -or 'Archive'.Equals($_.Role)) -and $_.RunId })
    foreach ($group in $stages | Group-Object RunId, Pipeline) {
        $items = $group.Group
        $send = @($items | Where-Object { 'Delivery'.Equals($_.Role) })
        $save = @($items | Where-Object { 'Archive'.Equals($_.Role) })
        $state = if ($send.Count -gt 1 -or $save.Count -gt 1) { 'Ambiguous' }
        elseif ('Failed'.Equals($send[0].Status)) { 'DeliveryFailed' }
        elseif (!'Succeeded'.Equals($send[0].Status)) { 'Unknown' }
        elseif ('Failed'.Equals($save[0].Status)) { 'ArchiveFailed' }
        elseif ('Succeeded'.Equals($save[0].Status)) { 'BothSucceeded' }
        elseif (!$save.Count -and !$Pipeline.Incomplete -and (Test-SHIRExactName $items[0].RunStatus @('Succeeded','Failed','Cancelled'))) { 'ArchiveNotObserved' }
        else { 'Unknown' }
        $delivery = if ($send.Count -eq 1 -and 'Succeeded'.Equals($send[0].Status)) { $send[0].Bytes }
        $archive = if ($save.Count -eq 1 -and 'Succeeded'.Equals($save[0].Status)) { $save[0].Bytes }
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
