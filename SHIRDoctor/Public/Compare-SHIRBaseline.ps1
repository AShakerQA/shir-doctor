function Compare-SHIRBaseline {
    <#
    .SYNOPSIS
    Compare a daily report with the preceding seven or thirty UTC days.
    .EXAMPLE
    Compare-SHIRBaseline -Report $today -History $previous -Days 7
    #>
    param(
        [Parameter(Mandatory)]$Report,
        [array]$History,
        [ValidateSet(7, 30)][int]$Days = 7,
        [ValidateRange(1, 1000)][int]$ChangePercent = 20
    )
    if ($Report.Hours -ne 24) { throw 'Daily reports required.' }
    $daysByDate = Get-SHIRComparisonIndex $Report $History $Days
    Compare-SHIRDayIndex $Report $daysByDate $Days $ChangePercent
}
