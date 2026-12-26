Describe 'Manual Gallery release provenance' {
    BeforeAll {
        $root = Split-Path $PSScriptRoot
        $check = "$TestDrive/.github/scripts/Assert-Release.ps1"
        $null = New-Item -ItemType Directory -Path "$TestDrive/.github/scripts", "$TestDrive/SHIRDoctor"
        Copy-Item "$root/.github/scripts/Assert-Release.ps1" $check
        "@{ ModuleVersion = '2.3.4' }" | Set-Content "$TestDrive/SHIRDoctor/SHIRDoctor.psd1"

        # A hook may set GIT_DIR or GIT_INDEX_FILE. Isolate the fixture before invoking Git.
        $savedGitEnv = @(Get-ChildItem Env:GIT_*)
        foreach ($setting in $savedGitEnv) { Remove-Item -LiteralPath "Env:$($setting.Name)" }
        $env:GIT_CONFIG_NOSYSTEM = '1'
        $env:GIT_CONFIG_GLOBAL = "$TestDrive/empty-config"
        $null = New-Item -ItemType Directory "$TestDrive/empty-hooks"

        function Invoke-FixtureGit {
            git -C $TestDrive -c "core.hooksPath=$TestDrive/empty-hooks" -c user.name=Test -c user.email=test@example.invalid @args
            if ($LASTEXITCODE) { throw 'Could not prepare local release fixture.' }
        }

        Invoke-FixtureGit init -q
        Invoke-FixtureGit add .
        Invoke-FixtureGit commit -qm first
        $first = Invoke-FixtureGit rev-parse HEAD
        Invoke-FixtureGit commit -qm second --allow-empty
        $head = Invoke-FixtureGit rev-parse HEAD
    }

    AfterAll {
        Remove-Item Env:GIT_CONFIG_NOSYSTEM, Env:GIT_CONFIG_GLOBAL -ErrorAction SilentlyContinue
        foreach ($setting in $savedGitEnv) { Set-Item -LiteralPath "Env:$($setting.Name)" -Value $setting.Value }
    }

    AfterEach {
        Invoke-FixtureGit update-ref -d refs/tags/v2.3.4
    }

    It 'accepts a matching <kind> release tag' -ForEach @(
        @{kind = 'lightweight'; options = @()}
        @{kind = 'annotated'; options = @('-a', '-m', 'release')}
    ) {
        Invoke-FixtureGit tag @options v2.3.4
        (& $check -ExpectedVersion 2.3.4 -DispatchSha $head) | Should -Be ([version]'2.3.4')
    }

    It 'requires the exact tag even if a branch has the release name' {
        Invoke-FixtureGit branch v2.3.4
        { & $check 2.3.4 $head } | Should -Throw '*Missing release tag*'
    }

    It 'rejects a different commit with the same version, including through an annotated tag' {
        Invoke-FixtureGit tag -a -m stale v2.3.4 $first
        { & $check 2.3.4 $head } | Should -Throw '*tag*does not match*'
        { & $check 2.3.4 $first } | Should -Throw '*Checkout does not match*'
    }

    It 'rejects unexpected versions and untrusted ref expressions' {
        { & $check 2.3.5 $head } | Should -Throw '*manifest*'
        foreach ($inputValue in 'main', '2.3.4^', "2.3.4`n", "2.3.4$([char]0x200b)") {
            { & $check $inputValue $head } | Should -Throw '*numeric module version*'
        }
    }

    It 'keeps publication manual and checks the tag before packaging or accessing the key' {
        $workflow = Get-Content "$root/.github/workflows/publish.yml" -Raw
        $workflow | Should -Match 'workflow_dispatch:'
        $workflow | Should -Match "github.ref == 'refs/heads/main'"
        $workflow | Should -Match 'ref: \$\{\{ github.sha \}\}'
        $workflow | Should -Match 'fetch-depth: 0'
        $workflow | Should -Match 'Assert-Release\.ps1 -ExpectedVersion \$env:EXPECTED_VERSION -DispatchSha \$env:GITHUB_SHA'
        $workflow | Should -Match '(?s)Assert-Release\.ps1.*verify\.ps1.*Compress-PSResource.*secrets\.PSGALLERY_API_KEY.*Publish-PSResource'
    }
}
