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
| `ops.publication_attempt` | One publication attempt per run attempt |
| `ops.committed_publication_evidence` | Immutable successful publication evidence |
| `ops.publication_failure` | One sanitized failure record per failed publication attempt |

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

`created`, `running`, `load_committed`, `dbt_running`, `dbt_failed`,
`reconciliation_running`, `reconciliation_passed`, `reconciliation_failed`,
`publishing`, `published`, `publication_failed`, `failed_recoverable`,
`failed_permanent`, `retry_requested`, `quarantined`, `abandoned`.

`failed_recoverable` is the only generic failure state eligible for automatic
retry after recovery validation. `failed_permanent` requires no automatic retry.
`quarantined` requires source correction or operator intervention.

### 3.1 Allowed Pipeline Run Transitions

| Current status | Allowed next status |
|---|---|
| `created` | `running`, `failed_permanent`, `abandoned` |
| `running` | `load_committed`, `failed_recoverable`, `failed_permanent`, `abandoned`, `quarantined` |
| `load_committed` | `dbt_running`, `failed_recoverable`, `failed_permanent`, `abandoned` |
| `dbt_running` | `reconciliation_running`, `dbt_failed`, `failed_recoverable`, `failed_permanent` |
| `dbt_failed` | `retry_requested`, `failed_permanent`, `abandoned` |
| `reconciliation_running` | `reconciliation_passed`, `reconciliation_failed`, `failed_recoverable`, `failed_permanent` |
| `reconciliation_passed` | `publishing`, `abandoned`, `quarantined` |
| `reconciliation_failed` | `retry_requested`, `failed_permanent`, `abandoned`, `quarantined` |
| `publishing` | `published`, `publication_failed`, `failed_recoverable` |
| `publication_failed` | `retry_requested`, `failed_permanent`, `abandoned` |
| `failed_recoverable` | `retry_requested`, `abandoned`, `quarantined` |
| `failed_permanent` | `abandoned` |
| `retry_requested` | `created`, `running`, `abandoned` |
| `quarantined` | `retry_requested`, `abandoned` |
| `published` | None |
| `abandoned` | None |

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

Column-level specification:

- `quarantine_id UUID PRIMARY KEY`;
- `run_id UUID NOT NULL FK pipeline_run ON DELETE RESTRICT`;
- `raw_record_id UUID FK raw.source_record ON DELETE RESTRICT`;
- `source_record_key VARCHAR(255) NOT NULL`;
- `source_revision BIGINT`;
- `payload_hash CHAR(64) NOT NULL`;
- `rule_id VARCHAR(80) NOT NULL`;
- `reason VARCHAR(1000) NOT NULL`;
- `classification VARCHAR(30) NOT NULL`;
- `status VARCHAR(20) NOT NULL`;
- `corrected_payload_location VARCHAR(1000)`;
- `reprocessing_run_id UUID FK pipeline_run ON DELETE RESTRICT`;
- `created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`;
- `updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`.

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
On timeout, Airflow marks the run `blocked_by_concurrency` or `failed_recoverable` according
to retry policy; it does not start extraction.

If the lock-owning PostgreSQL session loses its connection, PostgreSQL releases
the session advisory lock immediately. Any publication task with a replacement
connection is blocked until it reacquires the source lock and verifies run
ownership. The run enters recoverable `failed_recoverable` or `retry_requested` state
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
State check: `created, running, load_committed, dbt_running, dbt_failed,
reconciliation_running, reconciliation_passed, reconciliation_failed,
publishing, published, publication_failed, failed_recoverable,
failed_permanent, retry_requested, quarantined, abandoned`.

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

Column-level specification:

- `source_file_id UUID PRIMARY KEY`;
- `source_id VARCHAR(50) NOT NULL`;
- `partner_id VARCHAR(50) NOT NULL`;
- `business_date DATE NOT NULL`;
- `file_identifier VARCHAR(255) NOT NULL`;
- `checksum_sha256 CHAR(64)`;
- `expected_at TIMESTAMPTZ`, `arrival_at TIMESTAMPTZ`;
- `grace_interval INTERVAL NOT NULL`;
- `file_state VARCHAR(30) NOT NULL`;
- `run_id UUID FK pipeline_run ON DELETE RESTRICT`;
- `row_count BIGINT`, `accepted_count BIGINT`, `rejected_count BIGINT`;
- `payload_location VARCHAR(1000)`, `created_at`, `updated_at`.

### `ops.reconciliation_result`

Primary key `reconciliation_id UUID`.
Foreign key `run_id` to `pipeline_run`. Columns include extracted, landed,
accepted, rejected, duplicate, stale, superseded, conflicting_payload, inserted,
updated, unchanged, target_transaction, target_ledger_effect,
currency, amount, tolerance, status, difference values and published status.

Unique `(run_id, reconciliation_scope, currency_code)`.
Check counts are non-negative.

Required count columns use `BIGINT NOT NULL DEFAULT 0`:
`extracted_count`, `landed_count`, `accepted_count`, `rejected_count`,
`duplicate_count`, `stale_count`, `superseded_count`,
`conflicting_payload_count`, `inserted_count`, `updated_count`,
`unchanged_count`, `target_transaction_count`, `target_ledger_effect_count`.
Amount columns use `NUMERIC(38,6)`, `currency_code CHAR(3)`, and
`tolerance_amount NUMERIC(38,6)`. Status uses the reconciliation status check.

### `ops.quarantine_record`

Primary key `quarantine_id UUID`.
Foreign key `run_id` and optional `raw_record_id`.
Columns include source key, source revision, payload hash, rule ID, reason,
classification, status, corrected payload location, reprocessing run ID,
created/updated timestamps.

Exact columns:

- `quarantine_id UUID PRIMARY KEY`;
- `run_id UUID NOT NULL FK pipeline_run ON DELETE RESTRICT`;
- `raw_record_id UUID FK raw.source_record ON DELETE RESTRICT`;
- `source_record_key VARCHAR(255) NOT NULL`;
- `source_revision BIGINT`;
- `payload_hash CHAR(64) NOT NULL`;
- `rule_id VARCHAR(80) NOT NULL`;
- `reason VARCHAR(1000) NOT NULL`;
- `classification VARCHAR(30) NOT NULL`;
- `status VARCHAR(20) NOT NULL`;
- `corrected_payload_location VARCHAR(1000)`;
- `reprocessing_run_id UUID FK pipeline_run ON DELETE RESTRICT`;
- `created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`;
- `updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`.

### `ops.alert_record`

Primary key `alert_id UUID`. Foreign key `run_id` nullable.
Category check: `PIPELINE_FAILURE, MISSING_FILE, DELAYED_FILE,
DATA_INTEGRITY, CONTRACT_DRIFT, RECONCILIATION_FAILURE`.

Columns: `alert_id UUID PK`, `run_id UUID FK pipeline_run ON DELETE RESTRICT`,
`source_id VARCHAR(50)`, `severity VARCHAR(20)`, `category VARCHAR(40)`,
`safe_summary VARCHAR(1000)`, `occurrence_count BIGINT NOT NULL DEFAULT 1`,
`first_seen_at TIMESTAMPTZ NOT NULL`, `last_seen_at TIMESTAMPTZ NOT NULL`.

### `ops.lineage_record`

Primary key `lineage_id UUID`. Columns include `run_id`, `raw_record_id`,
`canonical_transaction_id`, `source_system`, `source_record_key`,
`source_revision`, `validation_classification`, `target_table`,
`target_key`, `target_row_version`, `dbt_model`, `created_at`.

Unique `(run_id, raw_record_id, target_table, target_key)`.

All foreign keys use `ON DELETE RESTRICT`; lineage is audit history and must
not disappear during working-data cleanup.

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

### `ops.retry_attempt`

Primary key `retry_id UUID`.

- `run_id UUID NOT NULL FK pipeline_run ON DELETE RESTRICT`;
- `attempt_number BIGINT NOT NULL`;
- `retry_status VARCHAR(20) NOT NULL`;
- `source_id VARCHAR(50) NOT NULL`;
- `safe_checkpoint VARCHAR(100)`;
- `started_at TIMESTAMPTZ NOT NULL`;
- `finished_at TIMESTAMPTZ`;
- `created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`.

Unique `(run_id, attempt_number)`.
Check retry status is `created`, `running`, `succeeded`, `failed_recoverable`,
`failed_permanent`, or `abandoned`.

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

### `ops.publication_attempt`

Primary key `attempt_id UUID`.
Columns:

- `run_id UUID NOT NULL`;
- `attempt_number BIGINT NOT NULL`;
- `attempt_status VARCHAR(20) NOT NULL`;
- `lock_owner VARCHAR(255)`;
- `started_at TIMESTAMPTZ NOT NULL`;
- `finished_at TIMESTAMPTZ`;
- `proposed_watermark_timestamp TIMESTAMPTZ`;
- `proposed_watermark_tie_breaker UUID`;
- `reconciliation_id UUID`;
- `dbt_invocation_id VARCHAR(100)`.

Unique: `(run_id, attempt_number)`.
Check: attempt status is `created`, `publishing`, `succeeded`, `failed`,
`unknown`, or `abandoned`.
Foreign keys use `ON DELETE RESTRICT`.

### `ops.committed_publication_evidence`

Primary key `evidence_id UUID`.
Immutable successful evidence; no update/delete API is permitted outside
approved archival cleanup.

- `attempt_id UUID NOT NULL`;
- `run_id UUID NOT NULL`;
- `source_id VARCHAR(50) NOT NULL`;
- `committed_at TIMESTAMPTZ NOT NULL`;
- `watermark_timestamp TIMESTAMPTZ NOT NULL`;
- `watermark_tie_breaker UUID NOT NULL`;
- `reconciliation_id UUID NOT NULL`;
- `dbt_invocation_id VARCHAR(100)`;
- `published_transaction_count BIGINT NOT NULL`;
- `published_ledger_effect_count BIGINT NOT NULL`;
- `payload_hash CHAR(64)`.

Unique: `(attempt_id)` and `(run_id, attempt_id)`.
Foreign keys use `ON DELETE RESTRICT`.
The evidence row, warehouse changes, watermark and success statuses are
committed by the same publication transaction.

### `ops.publication_failure`

Primary key `failure_id UUID`.
Columns:

- `attempt_id UUID NOT NULL`;
- `run_id UUID NOT NULL`;
- `failed_phase VARCHAR(50) NOT NULL`;
- `error_code VARCHAR(80) NOT NULL`;
- `error_class VARCHAR(40) NOT NULL`;
- `sanitized_message VARCHAR(1000) NOT NULL`;
- `sqlstate VARCHAR(5)`;
- `lock_owner VARCHAR(255)`;
- `retryable BOOLEAN NOT NULL`;
- `occurred_at TIMESTAMPTZ NOT NULL`;
- `recorded_at TIMESTAMPTZ NOT NULL`.

Unique: `(attempt_id)`.
A composite foreign key must enforce matching `(run_id, attempt_id)` against
`ops.publication_attempt`. `ON DELETE RESTRICT` prevents orphan or audit loss.

## 12. Working-Data Retention

Working data is identified by `run_id`. Cleanup runs only against terminal
runs outside the configured retention period:

- abandoned: 7 days by default;
- successful/published: 24 hours after publication by default;
- active, retryable, `failed_recoverable`, `quarantined`, or `publishing`
  runs: never delete.

Retention values are configurable. Cleanup cannot delete independent audit,
lineage, reconciliation, quarantine, watermark or alert history.
