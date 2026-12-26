Use an identity scoped to the intended resources. Grant only factory, runtime, monitoring data, status and metric reads plus VM instance view when requested. Some read operations require Azure action permissions. No VM execution or resource changes are required.

Keep generated reports private. They contain resource names and operational data. Export only reports produced by the module to a trusted destination. Never commit real fixtures, credentials or logs. Report security issues privately to the maintainer with synthetic examples.

## Daily reporting identity

Authenticate before running the action. GitHub job permissions control repository access and OIDC token issuance. Azure RBAC on the federated identity controls Azure access. Keep the reporting job separate from untrusted pull requests and scripts. Use a dedicated identity and restrict federation to your trusted repository and branch or environment. Pin actions by full commit SHA and use a trusted runner with reviewed versions of PowerShell 7.4+ and the required Az modules.

| Requested evidence | Read access to evaluate |
| --- | --- |
| Runtime and nodes | Az.DataFactory runtime status and monitoring data on the selected factory, plus Az.Monitor metric reads |
| Pipeline runs and copies | Factory pipeline run and activity run query actions. Avoid permissions to create or cancel runs |
| VM and node mappings | Az.Compute VM and instance view reads and Azure Monitor metrics on each mapped VM |
| Guest counters | VM extension reads plus Az.OperationalInsights query access to Perf and InsightsMetrics in the specified workspace |
| Monitoring audit | Factory diagnostics and metric alert reads. Optional VM size, extension and data collection rule association reads |
| Activity log and dependencies | Activity log reads for the requested resources and factory pipeline, dataset, trigger and linked service definition reads respectively |

Enable only the features you use. The factory group alert filter limits the query to rules stored in that group. It neither grants permissions nor includes central rules stored elsewhere. Leave audit disabled if alert enumeration is outside your approved scope. No role assignments, VM commands or agent installs are part of reporting.

## Data boundaries

The daily action writes files, job outputs and a summary locally on the runner. Snapshot history is optional. Use isolated directories with trusted parents and no concurrent writers. Protect both the workspace and temporary directory. Export checks on linked destinations and immediate parents cannot secure a shared writable filesystem. On Unix, new report files are owner-only. On Windows, restrict the destination directory ACL before collection. Review PowerShell and Azure SDK telemetry settings in the runner image separately.

The reporting path does not call Send-SHIRDigest. That separate command posts a card containing the runtime name and writes a local receipt. For Teams notifications with fewer fields, pass only the health and complete outputs to a separate trusted step that calls your approved workflow. Scope any webhook secret to that step, restrict its destination and disable redirects. Keep full reports and request URLs out of logs.

The optional email file can contain runtime names, activities, findings and operational measurements. Keep it in the private report directory. Restrict recipients and mail credentials to a separate approved delivery step. Check PDFs for local paths in browser headers and footers before sharing.

Redaction limits exported fields. It does not anonymise input settings, Azure activity, runner logs, previous reports or in-memory data. Aggregate counts can still be sensitive. Use synthetic data for public examples.

## Release verification

The manual Gallery workflow checks the release tag against the dispatched commit on `main` before packaging. Protect the branch and release tags against unauthorised changes. A matching tag establishes commit identity, without proving who approved the code. The Gallery credential is scoped to the final publishing step.

## Trust and limits

Run reviewed code on an isolated runner. Only use trusted settings and snapshots. The gate checks the consistency of evidence produced by SHIRDoctor. It cannot authenticate an edited report or protect against another process with the same account. Restrict who can modify workflows, history and runner images.

Use a job timeout. Collection limits apply as Az cmdlets return results, so an SDK may already have buffered a response. See [reporting limits](docs/operations.md#reporting-limits).
