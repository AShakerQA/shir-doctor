Describe 'Planning evidence' {
    BeforeEach {
        $samples=0..7 | ForEach-Object {
            @{Hours=24;Runtime='ir';Target='factory';Complete=$true;EndUtc=[datetime]::UtcNow.Date.AddDays(-$_)
                Capacity=@{State='NoSustainedPressure'}
                Nodes=@([pscustomobject]@{Status='Online';Limit=10;Jobs=5},[pscustomobject]@{Status='Online';Limit=5;Jobs=1})}
        }
        $r=$samples[0]
        $old=$samples[1..7]
    }
    It 'withholds conclusions from partial windows' {
        (Get-SHIRPlan $r).State | Should -Be InsufficientEvidence
        (Get-SHIRPlan $r $old).State | Should -Be NoObservedPressure
        $old[0].Capacity.State='SustainedPressure'
        (Get-SHIRPlan $r $old).State | Should -Be IsolatedPressure
        $r.Capacity.State='SustainedPressure'
        (Get-SHIRPlan $r $old).State | Should -Be RecurringPressure
        $r.Assessment=@{Cautions=@('flat')}
        (Get-SHIRPlan $r $old).State | Should -Be InsufficientEvidence
        {Get-SHIRPlan $r ($old+$old)} | Should -Throw
    }
    It 'subtracts current jobs and models only explicit prices' {
        $p=Get-SHIRPlan $r -CurrentHourlyRate 0.4 -AlternativeHourlyRate 0.32 -Currency GBP
        $p.EstimatedMonthlyCost.Difference | Should -Be 58.40
        $p.Resilience | Should -Be SlotDeficit
        $p.SlotsAfterLargestLoss | Should -Be -1
        {Get-SHIRPlan $r -CurrentHourlyRate 0} | Should -Throw
        $r.Nodes[0].Jobs=0
        (Get-SHIRPlan $r).Resilience | Should -Be SlotsCoverCurrentJobs
        $r.Nodes[1].Jobs=$null
        (Get-SHIRPlan $r).Resilience | Should -Be Unknown
        $r.Nodes=$r.Nodes[0..0]
        (Get-SHIRPlan $r).Resilience | Should -Be SingleNode
    }
}
