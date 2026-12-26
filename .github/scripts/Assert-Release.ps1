param(
    [Parameter(Mandatory)][string]$ExpectedVersion,
    [Parameter(Mandatory)][string]$DispatchSha
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$root = (Resolve-Path "$PSScriptRoot/../..").Path
if ($ExpectedVersion -cnotmatch '\A[0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)?\z') {
    throw 'Expected a numeric module version.'
}
$version = (Test-ModuleManifest "$root/SHIRDoctor/SHIRDoctor.psd1").Version
if ($version.ToString() -cne $ExpectedVersion -or $version -le [version]'1.0.0') {
    throw 'Expected version does not match a publishable module manifest.'
}

$head = git -C $root rev-parse --verify HEAD
if ($LASTEXITCODE -ne 0 -or $DispatchSha -cnotmatch '\A[0-9a-f]{40}\z' -or $head -cne $DispatchSha) {
    throw 'Checkout does not match the dispatched commit.'
}

# Require the exact tag ref, then peel either a lightweight or an annotated tag.
$tag = git -C $root show-ref --verify --hash "refs/tags/v$ExpectedVersion" 2>$null
if ($LASTEXITCODE -ne 0 -or !$tag) { throw "Missing release tag v$ExpectedVersion." }
$commit = git -C $root rev-parse --verify --quiet "$tag^{commit}"
if ($LASTEXITCODE -ne 0 -or $commit -cne $DispatchSha) {
    throw "Release tag v$ExpectedVersion does not match the dispatched commit."
}
$version
