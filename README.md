# SHIRDoctor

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
~~~

Run manually before enabling the schedule. The action bundles SHIRDoctor. Install the required Az modules on the runner. HTML, JSON and Markdown files stay in `steps.daily.outputs.directory` for later steps in the same job.

Check **both** `health` and `complete`. A healthy runtime can still have missing evidence or failed pipelines. The default `Gate` mode enforces checks after export. Use `Report` for an advisory run.

## Example report

Synthetic data for one factory run with delivery and archive copies.

| Health | Complete | Online nodes | Evidence gaps | Factory runs | Failures | Successful copies |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Warning | False | 1 | 2 | 1 | 0 | 2 |

Set `redact-identifiers: "true"` for [aggregate exports](docs/operations.md#aggregate-exports). Detailed reports contain resource names and should stay private.

## Run in PowerShell

From a checkout with an authenticated Azure PowerShell session, confirm the subscription and use the bundled module.

~~~powershell
Import-Module ./SHIRDoctor/SHIRDoctor.psd1
Get-AzContext
$report = Invoke-SHIRDailyReport rg-demo adf-demo ir-demo -VMName vm-demo -IncludePipeline
Export-SHIRReport $report ./daily.html Html
~~~

For the [PowerShell Gallery package](https://www.powershellgallery.com/packages/SHIRDoctor), once 2.30.2 is published, use the following in place of the local import.

~~~powershell
Install-PSResource SHIRDoctor -Version 2.30.2 -Repository PSGallery -Scope CurrentUser
Import-Module SHIRDoctor -RequiredVersion 2.30.2
~~~

## Guides

- [Workflow setup](docs/operations.md) covers roles, schedules, policies, fleet targets and history.
- [Reading reports](docs/reports.md) explains schema 2, thresholds, reliability and capacity.
- [PowerShell reference](docs/powershell.md) covers prerequisites, guest monitoring, commands and verification.

[Changes](CHANGELOG.md#2302) · [Security](SECURITY.md) · [Accessibility](ACCESSIBILITY.md) · [Code of conduct](CODE_OF_CONDUCT.md)
