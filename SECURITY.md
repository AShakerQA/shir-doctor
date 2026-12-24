Use an identity scoped to the intended resources. Grant only factory, runtime, monitoring data, status and metric reads plus VM instance view when requested. Some read operations require Azure action permissions. No VM execution or resource changes are required.

Keep generated reports private. They contain resource names and operational data. Export only reports produced by the module to a trusted destination. Never commit real fixtures, credentials or logs. Report security issues privately to the maintainer with synthetic examples.
