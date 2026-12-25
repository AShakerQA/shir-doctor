Describe 'Import-SHIRConfiguration' {
    It 'accepts the sample without forwarding schema metadata' {
        $cfg = Import-SHIRConfiguration "$PSScriptRoot/../examples/health.json"
        $cfg.Contains('Schema') | Should -BeFalse
        $cfg.LookbackHours | Should -Be 24
    }
    It 'rejects unsafe overrides' {
        $json = Get-Content "$PSScriptRoot/../examples/health.json" -Raw
        $json.Replace('"Schema"', '"Context":"override","Schema"') | Set-Content "$TestDrive/config.json"
        { Import-SHIRConfiguration "$TestDrive/config.json" } | Should -Throw
    }
    It 'accepts a separate VM CPU threshold' {
        $json = Get-Content "$PSScriptRoot/../examples/health.json" -Raw
        $json.Replace('"Schema"', '"VMCPUWarning":92,"Schema"') | Set-Content "$TestDrive/config.json"
        (Import-SHIRConfiguration "$TestDrive/config.json").VMCPUWarning | Should -Be 92
    }
    It 'exports a documented public surface' {
        foreach ($command in Get-Command -Module SHIRDoctor) {
            (Get-Help $command.Name -Examples).examples.example | Should -Not -BeNullOrEmpty
        }
    }
}
