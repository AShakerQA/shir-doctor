function Get-SHIRCost {
    param(
        [ValidateRange(0, 1000000)][decimal]$CurrentHourlyRate,
        [ValidateRange(0, 1000000)][decimal]$AlternativeHourlyRate,
        [ValidatePattern('\A[A-Z]{3}\z')][string]$Currency,
        [ValidateRange(1, 744)][int]$MonthlyHours = 730
    )
    $cost = $null
    if ($PSBoundParameters.ContainsKey('CurrentHourlyRate') -or $PSBoundParameters.ContainsKey('AlternativeHourlyRate') -or $Currency) {
        if (!$Currency -or !$PSBoundParameters.ContainsKey('CurrentHourlyRate') -or !$PSBoundParameters.ContainsKey('AlternativeHourlyRate')) {
            throw 'Supply both rates and a currency.'
        }
        $cost = [pscustomobject]@{
            Currency    = $Currency.ToUpperInvariant()
            Hours       = $MonthlyHours
            Current     = [math]::Round($CurrentHourlyRate * $MonthlyHours, 2)
            Alternative = [math]::Round($AlternativeHourlyRate * $MonthlyHours, 2)
            Difference  = [math]::Round(($CurrentHourlyRate - $AlternativeHourlyRate) * $MonthlyHours, 2)
        }
    }
    $cost
}
