# SHIRDoctor

[![PowerShell Gallery](https://img.shields.io/powershellgallery/v/SHIRDoctor?label=PowerShell%20Gallery&color=blue)](https://www.powershellgallery.com/packages/SHIRDoctor)
[![Downloads](https://img.shields.io/powershellgallery/dt/SHIRDoctor?label=downloads&color=brightgreen)](https://www.powershellgallery.com/packages/SHIRDoctor)
[![Verify](https://github.com/AShakerQA/shir-doctor/actions/workflows/verify.yml/badge.svg?event=pull_request)](https://github.com/AShakerQA/shir-doctor/actions/workflows/verify.yml)
[![License](https://img.shields.io/badge/license-MIT-purple)](https://github.com/AShakerQA/shir-doctor/blob/main/LICENSE)

Generate a daily health report for an Azure Data Factory self-hosted integration runtime (SHIR). See node availability, queue pressure and telemetry gaps alongside optional VM metrics and pipeline activity. Azure collection is read-only and requires no VM sign-in.

## Run in GitHub Actions

Start with the [daily workflow](examples/daily.yml). Use a private repository, PowerShell 7.4+ and an [Azure identity with read access](SECURITY.md). After Azure login with PowerShell enabled, replace the local action step with the following. Pin the action to a reviewed 40-character commit SHA.

~~~yaml
- name: Collect daily SHIR report
  id: daily
  uses: AShakerQA/shir-doctor@<reviewed-commit-sha>
  with:
    subscription: ${{ vars.SUBSCRIPTION_ID }}
    group: ${{ vars.FACTORY_GROUP }}
    factory: ${{ vars.FACTORY }}
    runtime: ${{ vars.RUNTIME }}
    vm: ${{ vars.VM }}
    include-pipelines: "true"
    mode: Report
    format: All
    html-view: Compact
~~~

Run manually before enabling the schedule. The action bundles SHIRDoctor. Check the [required Az modules](docs/powershell.md#test-shirprerequisite) on the runner. HTML, JSON and Markdown files stay in `steps.daily.outputs.directory` for later steps in the same job.

Check **both** `health` and `complete`. A healthy runtime can still have missing evidence or failed pipelines. The default `Gate` mode enforces checks after export. Use `Report` for an advisory run.

## Example report

![Sample dashboard with four successful runs, 6.40 GB of delivery writes and six minutes of queued work at high CPU](docs/report-preview.png)

Try the [offline example](examples/showcase.ps1) with `pwsh -NoProfile -File ./examples/showcase.ps1`. Open `showcase.html` locally. All data is synthetic.

[Compact and Detailed views](docs/reports.md#reading-the-offline-dashboard) both contain identifiers. Keep them private or set `redact-identifiers: "true"` for [aggregate exports](docs/operations.md#aggregate-exports).

For a [static email body or branded printout](docs/operations.md#email-and-print), enable either option independently. SHIRDoctor never sends email.

## Run in PowerShell

From a checkout with an authenticated Azure PowerShell session, confirm the subscription and use the bundled module.

~~~powershell
Import-Module ./SHIRDoctor/SHIRDoctor.psd1
Get-AzContext
$report = Invoke-SHIRDailyReport rg-demo adf-demo ir-demo -VMName vm-demo -IncludePipeline
Export-SHIRReport $report ./daily.html Html
~~~

To use [SHIRDoctor 2.35.8 from PowerShell Gallery](https://www.powershellgallery.com/packages/SHIRDoctor/2.35.8), replace the local import with the following commands.

~~~powershell
Install-PSResource SHIRDoctor -Version 2.35.8 -Repository PSGallery -Scope CurrentUser
Import-Module SHIRDoctor -RequiredVersion 2.35.8
~~~

## Guides

- [Workflow setup](docs/operations.md) covers roles, schedules, policies, fleet targets and history.
- [Reading reports](docs/reports.md) explains schema 2, thresholds, reliability and capacity.
- [PowerShell reference](docs/powershell.md) covers prerequisites, guest monitoring, commands and verification.

[Changes](CHANGELOG.md) · [Security](SECURITY.md) · [Accessibility](ACCESSIBILITY.md) · [Code of conduct](CODE_OF_CONDUCT.md)
