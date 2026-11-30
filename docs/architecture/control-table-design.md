# Operational Control Table Design

## 1. Purpose

The `ops` schema provides run, schedule, recovery, reconciliation, lineage,
quarantine, alert, file, and watermark state. It is the operational source of
truth for the completed local platform.

## 2. Core Tables

| Table | Purpose |
|---|---|
| `ops.pipeline_run` | Unique run state and effective boundaries |
| `ops.pipeline_watermark` | Current successful incremental boundary |
| `ops.source_file` | Partner file discovery and processing state |
| `ops.reconciliation_result` | Counts, amounts, currency, differences, and status |
| `ops.quarantine_record` | Rejected or unresolved records and rule IDs |
| `ops.alert_record` | Pipeline, file, integrity, contract, and reconciliation alerts |
| `ops.lineage_record` | Source-to-target record traceability |
| `ops.concurrency_lock` | Source/range overlap control |
| `ops.retry_attempt` | Retry and recovery history |

## 3. Pipeline Run

Minimum fields:

- run ID;
- source ID;
- domain;
- load mode;
- run trigger;
- schedule or on-demand request ID;
- start and end timestamps;
- lower and upper boundaries;
- overlap settings;
- batch size;
- run state;
- extracted, landed, accepted, rejected, duplicate, inserted, updated,
  unchanged, target, and reconciled counts;
- dbt invocation ID;
- error summary;
- normal and replay/backfill indicators.

Recommended states:

`running`, `load_committed`, `dbt_running`, `reconciliation_running`,
`reconciliation_passed`, `publishing`, `published`, `reconciliation_failed`,
`failed`, `retry_requested`, `abandoned`, `quarantined`.

## 4. Watermark

A watermark record contains source ID, timestamp, source tie-break key, overlap,
revision, run ID, status, and committed timestamp.

The next extraction lower boundary:

`max(persisted timestamp - overlap, previous safe replay boundary)`

The source query is also ordered by its tie-break key. The upper boundary is
captured once at run start and is not silently extended as data arrives.

Watermarks advance only after reconciliation, dbt success, and audit completion.
Backfill runs never automatically update the normal incremental watermark.

## 5. Source File Tracking

For CSV partners:

- expected partner and business date;
- expected file identifier;
- discovery timestamp;
- arrival timestamp;
- grace period;
- state such as missing, expected, received, delayed, processing, succeeded,
  failed, quarantined;
- row counts and checksum.

Missed schedules create alerts. Delayed files remain eligible within the configured
grace period and require replay/backfill outside it.

## 6. Reconciliation

Each reconciliation result retains source, landed, accepted, rejected,
duplicate, inserted, updated, unchanged, target, and dbt counts. Amount fields
include currency and decimal precision.

The reconciliation identity uses source ID, source key/domain, run ID, effective
revision, and currency. A reconciliation failure is not warning-only unless an
approved exception policy records the acceptance.

## 7. Quarantine

Quarantine fields include source record key, run, payload reference, validation
rule ID, reason, classification, status, rematch candidate, corrected payload,
and reprocessing run ID.

Reprocessing does not overwrite original rejection evidence.

## 8. Alert and Lineage

Alerts include:

- severity;
- category;
- source/domain;
- run ID;
- file or reconciliation reference;
- timestamp;
- safe diagnostic summary.

Lineage includes raw record, source key, run, connector stage, validation
outcome, canonical record, target table/key, dbt model, and rematch history.

## 9. Concurrency

The platform prevents same-source/overlapping-range execution using:

- a session-level PostgreSQL advisory lock for active execution;
- a persisted owner and run record in `ops.concurrency_lock`;
- unique source lock identity and source run ownership.

Independent sources or ranges may execute when database capacity and
configuration permit.

## 10. Advisory Lock, Timeout and Recovery

Initial concurrency control uses a session-level PostgreSQL advisory lock per
source. It uses a dedicated PostgreSQL connection whose lifetime begins before
extraction and ends after publication or recovery abandonment.

The lock owner stores in `ops.concurrency_lock`:

- run ID;
- source ID;
- owner process or container identity;
- effective lower/upper boundaries;
- session or backend process identity;
- acquired timestamp;
- release timestamp;
- status `acquired` or `released`.

Acquisition uses a bounded wait timeout (initial recommended 5 minutes).
On timeout, Airflow marks the run `blocked_by_concurrency` or `failed` according
to retry policy; it does not start extraction.

If the lock-owning PostgreSQL session loses its connection, PostgreSQL releases
the session advisory lock immediately. Any publication task with a replacement
connection is blocked until it reacquires the source lock and verifies run
ownership. The run enters recoverable `failed` or `retry_requested` state
rather than continuing publication without the lock.

Shared dimension publication is protected by a separate PostgreSQL advisory
lock namespace. Independent-source runs may execute concurrently, but each
publication obtains the shared-dimension lock before applying dimension changes.

Crash recovery is session-loss recovery: a new run first verifies whether a
stale run remains `running`, `publishing`, or recoverable. It resumes only
from a safe checkpoint or requires operator recovery for `publishing` state.

The conservative source-level lock permits only one active run per source.
Non-overlapping range support may be added later only after tests prove
timestamp boundary isolation and publication ordering. No current BRD
requirement mandates range-level locking; FR-077 and FR-078 are satisfied by
source-level locking and independent-source concurrency.

## 11. Exact Control Tables

PostgreSQL types use UTC `TIMESTAMPTZ`.

### `ops.pipeline_run`

Primary key `run_id UUID`.
Columns include `source_id VARCHAR(50) not null`,
`domain VARCHAR(30) not null`, `load_mode VARCHAR(20) not null`,
`trigger_type VARCHAR(20) not null`, `lower_timestamp TIMESTAMPTZ`,
`lower_tie_breaker UUID`, `upper_timestamp TIMESTAMPTZ`,
`upper_tie_breaker UUID`, `overlap_interval INTERVAL`,
`batch_size INTEGER`, `run_state VARCHAR(30)`, `started_at TIMESTAMPTZ`,
`finished_at TIMESTAMPTZ`, `dbt_invocation_id VARCHAR(100)`,
`error_code VARCHAR(50)`, `error_summary VARCHAR(1000)`,
`is_backfill BOOLEAN not null default false`.

Check: load mode in `full, incremental, backfill, replay`.
State check: `running, load_committed, dbt_running, reconciliation_running,
reconciliation_passed, publishing, published, reconciliation_failed, failed,
retry_requested, abandoned, quarantined`.

### `ops.pipeline_watermark`

Primary key `(source_id, normal_watermark_type)`.
Columns include `watermark_timestamp TIMESTAMPTZ not null`,
`tie_breaker UUID not null`, `overlap_interval INTERVAL not null`,
`last_successful_run_id UUID foreign key`, `committed_at TIMESTAMPTZ`,
`status VARCHAR(20) not null`.

Backfill/replay does not update this normal watermark.

### `ops.source_file`

Primary key `source_file_id UUID`.
Unique `(source_id, partner_id, business_date, file_identifier)`.
Columns include partner, business date, file identifier, checksum,
expected/arrival timestamps, grace interval, state, run ID, counts and payload
location. State check covers `expected, missing, received, delayed, processing,
succeeded, failed, quarantined, replay_required`.

### `ops.reconciliation_result`

Primary key `reconciliation_id UUID`.
Foreign key `run_id` to `pipeline_run`. Columns include extracted, landed,
accepted, rejected, duplicate, stale, superseded, conflicting_payload, inserted,
updated, unchanged, target_transaction, target_ledger_effect,
currency, amount, tolerance, status, difference values and published status.

Unique `(run_id, reconciliation_scope, currency_code)`.
Check counts are non-negative.

### `ops.quarantine_record`

Primary key `quarantine_id UUID`.
Foreign key `run_id` and optional `raw_record_id`.
Columns include source key, source revision, payload hash, rule ID, reason,
classification, status, corrected payload location, reprocessing run ID,
created/updated timestamps.

### `ops.alert_record`

Primary key `alert_id UUID`. Foreign key `run_id` nullable.
Category check: `PIPELINE_FAILURE, MISSING_FILE, DELAYED_FILE,
DATA_INTEGRITY, CONTRACT_DRIFT, RECONCILIATION_FAILURE`.

### `ops.lineage_record`

Primary key `lineage_id UUID`. Columns include `run_id`, `raw_record_id`,
`canonical_transaction_id`, `source_system`, `source_record_key`,
`source_revision`, `validation_classification`, `target_table`,
`target_key`, `target_row_version`, `dbt_model`, `created_at`.

Unique `(run_id, raw_record_id, target_table, target_key)`.

### `ops.concurrency_lock`

Primary key `lock_id UUID`; unique active `(source_id, lock_owner)` or a partial
unique constraint for `status='acquired'`. Stores run ID, owner, backend
session identity, acquired/released timestamps, lower/upper boundaries,
status and release timestamp.

### `ops.batch_checkpoint`

Primary key `(run_id, batch_number)`.
Foreign key `run_id` to `pipeline_run`.
Columns include `lower_timestamp`, `lower_tie_breaker`,
`upper_timestamp`, `upper_tie_breaker`, `expected_record_count INTEGER`,
`landed_record_count INTEGER`, `accepted_record_count INTEGER`,
`rejected_record_count INTEGER`, `duplicate_record_count INTEGER`,
`inserted_record_count INTEGER`, `updated_record_count INTEGER`,
`unchanged_record_count INTEGER`, `payload_checksum CHAR(64)`,
`status VARCHAR(20)`, `started_at TIMESTAMPTZ`, `finished_at TIMESTAMPTZ`.

Status check: `pending, running, landed, loaded, reconciled, failed, abandoned`.
Unique `(run_id, batch_number)`.

### `ops.unresolved_dimension_references`

Primary key `unresolved_reference_id UUID`.
Foreign keys `run_id` and optional `transaction_key`.
Columns include `dimension_type VARCHAR(50)`,
`dimension_business_key VARCHAR(255)`, `event_timestamp TIMESTAMPTZ`,
`status VARCHAR(20)`, `retry_count INTEGER not null default 0`,
`last_attempt_at TIMESTAMPTZ`, `rematched_dimension_key BIGINT`,
`rematch_run_id UUID`, `audit_payload JSONB`.

Unique `(transaction_key, dimension_type, dimension_business_key)` where
transaction_key is not null.

## 12. Working-Data Retention

Working data is identified by `run_id`. Cleanup runs only against terminal
runs outside the configured retention period:

- abandoned: 7 days by default;
- successful/published: 24 hours after publication by default;
- active, retryable, failed-with-recovery, or publishing runs: never delete.

Retention values are configurable. Cleanup cannot delete independent audit,
lineage, reconciliation, quarantine, watermark or alert history.
