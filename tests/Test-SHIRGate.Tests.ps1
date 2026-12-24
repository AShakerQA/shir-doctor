Describe 'Test-SHIRGate' {
    It 'fails closed and respects the selected severity' {
        foreach ($state in 'Unknown','Critical','') {
            Test-SHIRGate @{Assessment=@{Health=$state}} | Should -BeFalse
        }
        $r = @{Assessment=@{Health='Warning';Missing=@('VM')}}
        Test-SHIRGate $r | Should -BeFalse
        Test-SHIRGate $r -AllowPartial | Should -BeTrue
        Test-SHIRGate $r -AllowPartial -FailOn Warning | Should -BeFalse
    }
}
