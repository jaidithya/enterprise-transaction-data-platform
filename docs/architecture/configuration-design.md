# Metadata-Driven Configuration Design

## 1. Configuration Principles

YAML defines source behavior, mappings, schedules, dependencies, and
reconciliation. It does not contain secrets. Environment variables supply
connection and secret references.

## 2. Directory Structure

```text
config/
  domains/
    finance.yaml
    retail.yaml
    telecom.yaml
  sources/
    finance_source.yaml
    retail_partner.yaml
    telecom_api.yaml
  environments/
    local.yaml
```

## 3. Source Configuration Example

```yaml
source_id: finance_primary
domain: finance
source_type: postgresql
schema_version: "1.0"
environment_ref: local
load:
  modes: [full, incremental]
  default_mode: incremental
  watermark:
    column: updated_at
    tie_breaker: transaction_id
    overlap_interval: "00:30:00"
  batch_size: 10000
contract:
  required_fields:
    - transaction_id
    - account_id
    - transaction_type
    - amount
    - currency_code
    - updated_at
  decimal_scale: 2
duplicate:
  business_key: [transaction_id]
  authoritative_revision_field: source_revision
  stale_policy: quarantine_as_stale
  conflicting_revision_policy: quarantine_as_conflicting
  source_revision_type: bigint
payload_hash:
  algorithm: sha256
  canonical_fields: [transaction_id, account_id, transaction_type, amount, currency_code, transaction_timestamp, destination_account_id]
  decimal_normalization: fixed_scale_string
  timestamp_normalization: utc_iso8601
  null_representation: json_null
  excluded_fields: [run_id, extraction_timestamp, landing_location, schema_wrapper, payload_hash]
schedule:
  daily: "0 2 * * *"
  weekly: "0 3 * * 0"
  on_demand: true
dependencies:
  upstream: [finance_source_available]
  downstream: [dbt_finance, streamlit_refresh]
concurrency:
  prevent_overlap: true
  lock_type: postgresql_session_advisory
  active_runs_per_source: 1
  acquisition_timeout_seconds: 300
retention:
  abandoned_working_days: 7
  published_working_hours: 24
reconciliation:
  count: true
  amount_by: [transaction_type, currency_code]
  tolerance:
    count: 0
    amount: "0.00"
retry:
  max_attempts: 3
  backoff_seconds: [30, 60, 120]
environment:
  host_ref: FINANCE_DB_HOST
  database_ref: FINANCE_DB_NAME
  username_ref: FINANCE_DB_USER
  password_ref: FINANCE_DB_PASSWORD
```

## 4. Mapping Metadata

Field mappings declare source field, target field, type, nullability, format,
required value, and domain validation.

```yaml
field_mappings:
  - source: transaction_id
    target: source_transaction_id
    type: string
    required: true
  - source: amount
    target: amount
    type: decimal
    scale: 2
    required: true
  - source: updated_at
    target: source_update_timestamp
    type: timestamp
    timezone: UTC
    required: true
```

## 5. File Schedule Metadata

Retail partner files use schedule and grace configuration:

- partner ID;
- expected cadence;
- business date offset;
- file pattern;
- arrival time;
- grace period;
- missing-business-day exception;
- checksum fields;
- row mappings;
- quarantine policy.

## 6. API/JSON Metadata

Telecom API configuration declares:

- base URL environment reference;
- authentication environment reference;
- endpoints;
- page size;
- pagination field;
- cursor field;
- JSON root path;
- timestamp format;
- retry status codes;
- source revision.

## 7. Validation

Configuration validation occurs before extraction and verifies:

- required source fields;
- unique IDs and mapping targets;
- watermark column/tie-breaker;
- decimal/currency definitions;
- duplicate keys;
- schedule syntax;
- dependencies;
- backfill policy;
- reconciliation rules;
- secret references rather than secret values.
- revision precedence and stale/conflicting payload policy;
- working-table and publication configuration;
- extraction cursor separate from business revision;
- unresolved-dimension rematch policy;
- exact reportable and target reconciliation formulas.
