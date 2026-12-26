Describe 'Window objectives' {
    InModuleScope SHIRDoctor {
        It 'withholds budgets for unknown intervals and handles zero tolerance' {
            $r=@{Availability=@{OnlineMinutes=99;ZeroMinutes=1;MixedMinutes=1}
                Pipeline=@{FactorySucceeded=99;FactoryFailures=1;Copies=@(
                    [pscustomobject]@{Role='Delivery';Status='Failed'},[pscustomobject]@{Role='Archive';Status='Succeeded'})}}
            $o=@{NodeAvailability=99.9;FactorySuccess=99;DeliverySuccess=100;ServiceLevels=95}
            Assert-SHIRObjective $o
            $rows=Get-SHIRScorecard $r $o
            $rows.State | Should -Be @('Unknown','Met','Missed','Unknown')
            $rows[0].Burn | Should -BeNullOrEmpty
            $rows[1].Burn | Should -Be 1
            $rows[2].BudgetLeft | Should -Be -1
            $rows[2].Total | Should -Be 1
            $rows[2].Burn | Should -BeNullOrEmpty
            { Assert-SHIRObjective @{typo=99} } | Should -Throw
            { Assert-SHIRObjective @{DeliverySuccess=101} } | Should -Throw
        }
    }
}
