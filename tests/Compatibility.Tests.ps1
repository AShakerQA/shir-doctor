Describe 'Pre-brief schema 2 snapshot' {
    It 'preserves the old gate and run detail without attributing unbounded VM readings to new timeline bars' {
        # A one-batch 2.32.1 showcase with optional sections omitted. No live telemetry.
        $json = Get-Content "$PSScriptRoot/fixtures/daily-2.32.1.json" -Raw
        Test-Json -Json $json -SchemaFile "$PSScriptRoot/../SHIRDoctor/daily.schema.json" | Should -BeTrue
        $day = $json | ConvertFrom-Json
        $null = Save-SHIRHistory $day $TestDrive
        $old = Import-SHIRHistory $TestDrive -EndUtc $day.EndUtc.AddDays(1)
        $old.ModuleVersion | Should -BeExactly '2.32.1'
        $old.Brief | Should -BeNullOrEmpty
        Test-SHIRGate $old | Should -BeTrue
        Test-SHIRGate $old -FailOn Warning | Should -BeFalse
        foreach ($format in 'Html', 'Email', 'Json', 'Markdown') {
            Export-SHIRReport $old "$TestDrive/old.$format" $format
            Export-SHIRReport $old "$TestDrive/safe.$format" $format -RedactIdentifiers
            Get-Content "$TestDrive/safe.$format" -Raw | Should -Not -Match 'demo-shir|batch-2|Daily exports|worker-01|SHIR005'
        }
        $html = Get-Content "$TestDrive/old.Html" -Raw
        $html | Should -Match '(?s)Copy execution timeline.*VM data unavailable.*Paired VM minutes'
        $html | Should -Not -Match 'Evidence confidence'
        $email = Get-Content "$TestDrive/old.Email" -Raw
        $email | Should -Match '(?s)Delivery.*Archive'
        $email | Should -Not -Match 'Evidence confidence|<script|<details'
    }
}

Describe 'Release dependencies' {
    It 'pins external actions, disables checkout credential persistence and verifies the same tools before extraction' {
        $root = Split-Path $PSScriptRoot
        $sets = foreach ($file in '.github/workflows/verify.yml', '.github/workflows/publish.yml', 'examples/daily.yml') {
            $workflow = Get-Content (Join-Path $root $file) -Raw
            $external = [regex]::Matches($workflow, '(?m)^\s*- uses: (?!\./)(\S+)')
            $external.Count | Should -BeGreaterThan 0
            foreach ($entry in $external) {
                $entry.Groups[1].Value | Should -CMatch '^[\w./-]+@[a-f0-9]{40}$'
            }
            $workflow | Should -Match '(?m)^ +persist-credentials: false\s*$'
            if ($file -eq 'examples/daily.yml') { continue }
            $workflow | Should -Match '(?s)Get-FileHash.*throw.*ExtractToDirectory'
            $pins = [regex]::Matches($workflow, "'(?:Pester|PSScriptAnalyzer)/[0-9.]+' = '[a-f0-9]{64}'")
            $pins.Count | Should -Be 2
            $pins.Value -join ','
        }
        $sets[0] | Should -BeExactly $sets[1]
    }
}
