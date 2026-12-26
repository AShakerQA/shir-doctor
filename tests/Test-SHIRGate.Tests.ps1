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

Describe 'Gate input compatibility' {
    It 'honours incomplete evidence even when gap details are absent' {
        $report = @{Assessment = @{Health = 'Healthy'}}
        Test-SHIRGate $report | Should -BeTrue
        $report.Complete = $false
        Test-SHIRGate $report | Should -BeFalse
        Test-SHIRGate $report -AllowPartial | Should -BeTrue
    }

    It 'rejects ambiguous severity even when partial results are allowed' {
        $report = @{Assessment = @{Health = @('Healthy','Critical')}}
        Test-SHIRGate $report -AllowPartial | Should -BeFalse
    }
}
