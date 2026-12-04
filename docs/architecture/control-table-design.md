# Operational Control Table Design

## 1. Purpose

The `ops` schema provides run, schedule, recovery, reconciliation, lineage,
quarantine, alert, file, and watermark state. It is the operational source of
truth for the completed local platform.

## 2. Core Tables

Sections 2-10 provide conceptual and historical design summaries. The exact,
implementation-authoritative physical definitions are in section 11; they
supersede any conflicting earlier summary, including reconciliation grain
uniqueness, raw source-key representation, lineage versioning, and persistent
lock uniqueness.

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
- `source_id VARCHAR(50) NOT NULL`;
- `source_record_key_original TEXT`;
- `source_entity_type VARCHAR(50) NOT NULL`;
- `source_identifier_type VARCHAR(50) NOT NULL`;
- `source_identifier_mapping_version VARCHAR(20) NOT NULL`;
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

The advisory lock, not an `acquired` metadata row, gates execution. A recovery
owner must first acquire the source advisory lock, then may mark prior
`acquired` rows for that source `released` and insert its own row in one
transaction. It must not infer lock loss from `backend_pid` reuse or elapsed
time alone. If the advisory lock cannot be acquired, it must not alter active
metadata. This ordering ensures stale rows cannot permanently block recovery.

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
`batch_size INTEGER`, `run_status VARCHAR(30)`, `started_at TIMESTAMPTZ`,
`finished_at TIMESTAMPTZ`, `dbt_invocation_id VARCHAR(100)`,
`error_code VARCHAR(50)`, `error_summary VARCHAR(1000)`,
`is_backfill BOOLEAN not null`.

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

Aggregate and record-level reconciliation results use separate partial unique
indexes so both grains can coexist; section 11.1 defines their exact key
columns, NULL handling, and predicates.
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
- `source_id VARCHAR(50) NOT NULL`;
- `source_record_key UUID NULL`;
- `source_record_key_original TEXT NULL`;
- `source_entity_type VARCHAR(50) NOT NULL`;
- `source_identifier_type VARCHAR(50) NOT NULL`;
- `source_identifier_mapping_version VARCHAR(20) NOT NULL`;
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

Target lineage uniqueness includes `target_row_version` and uses
`NULLS NOT DISTINCT`; section 11.1 defines the exact index.

All foreign keys use `ON DELETE RESTRICT`; lineage is audit history and must
not disappear during working-data cleanup.

### `ops.concurrency_lock`

Primary key `lock_id UUID`; one active row per source is enforced by the
partial unique index specified in section 11.1. Stores run ID, owner, backend
session identity, acquired/released timestamps, lower/upper cursor tuples,
status and release timestamp. The session advisory lock, not this persistent
row, determines ownership.

### `ops.batch_checkpoint`

Primary key `(run_id, batch_number)`.
Foreign key `run_id` to `pipeline_run`.
Columns include `lower_timestamp`, `lower_tie_breaker`,
`upper_timestamp`, `upper_tie_breaker`, `expected_record_count BIGINT`,
`landed_record_count BIGINT`, `accepted_record_count BIGINT`,
`rejected_record_count BIGINT`, `duplicate_record_count BIGINT`,
`inserted_record_count BIGINT`, `updated_record_count BIGINT`,
`unchanged_record_count BIGINT`, `payload_checksum CHAR(64)`,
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
Immutable successful evidence; no application or archival API may update or
delete committed rows. Any future archival design must preserve an immutable
copy and requires separate approval.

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

### 11.1 Completed Physical Definitions

This subsection is authoritative for physical details and supersedes conflicting
physical summaries in sections 1–10. It does not replace the approved business
policies, state-transition rules, or recovery behavior described there.
Unless explicitly marked NULL, columns are NOT NULL. All
timestamps are `TIMESTAMPTZ` in UTC. `CURRENT_TIMESTAMP` is PostgreSQL
transaction-start time. Named indexes below include their exact column order
and partial-index predicate. The matching warehouse-wide inventory is in
`data-model.md` section 11.

#### `ops.pipeline_run`

Columns: `run_id UUID`, `source_id VARCHAR(50)`, `domain VARCHAR(30)`,
`load_mode VARCHAR(20)`, `trigger_type VARCHAR(20)`,
`trigger_reference VARCHAR(100) NULL`, `run_status VARCHAR(30)`,
`lower_timestamp TIMESTAMPTZ NULL`, `lower_tie_breaker UUID NULL`,
`upper_timestamp TIMESTAMPTZ NULL`, `upper_tie_breaker UUID NULL`,
`overlap_interval INTERVAL NULL`, `batch_size INTEGER`,
`started_at TIMESTAMPTZ`, `finished_at TIMESTAMPTZ NULL`,
`dbt_invocation_id VARCHAR(100) NULL`, `error_code VARCHAR(80) NULL`,
`error_summary VARCHAR(1000) NULL`, `is_backfill BOOLEAN`,
`extracted_count BIGINT DEFAULT 0`, `landed_count BIGINT DEFAULT 0`,
`accepted_count BIGINT DEFAULT 0`, `rejected_count BIGINT DEFAULT 0`,
`duplicate_count BIGINT DEFAULT 0`, `inserted_count BIGINT DEFAULT 0`,
`updated_count BIGINT DEFAULT 0`, `unchanged_count BIGINT DEFAULT 0`,
`target_count BIGINT DEFAULT 0`, `reconciled_count BIGINT DEFAULT 0`,
`created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP`,
`updated_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP`.

PK `pk_ops_pipeline_run(run_id)`; unique
`uq_ops_pipeline_run_run_source(run_id, source_id)`; check
`ck_ops_pipeline_run_load_mode` allows `full`, `incremental`, `backfill`,
`replay`; check `ck_ops_pipeline_run_domain` allows `FINANCE`, `RETAIL`,
`TELECOM`; check `ck_ops_pipeline_run_status` allows `created`, `running`,
`load_committed`, `dbt_running`, `dbt_failed`, `reconciliation_running`,
`reconciliation_passed`, `reconciliation_failed`, `publishing`, `published`,
`publication_failed`, `failed_recoverable`, `failed_permanent`,
`retry_requested`, `quarantined`, `abandoned`.
Check `ck_ops_pipeline_run_counts_nonnegative` requires every run count to be
nonnegative. `trigger_reference` stores the schedule or on-demand request
identity without prescribing a scheduler-specific ID format.
Checks `ck_ops_pipeline_run_lower_cursor_pair` and
`ck_ops_pipeline_run_upper_cursor_pair` require each timestamp/tie-breaker pair
to be either both NULL or both non-NULL. Check
`ck_ops_pipeline_run_cursor_bounds_order` requires
`(lower_timestamp, lower_tie_breaker) <= (upper_timestamp, upper_tie_breaker)`
when both tuples are complete.
Indexes: `ix_ops_pipeline_run_source_status(source_id, run_status)`,
`ix_ops_pipeline_run_started(started_at)`,
`ix_ops_pipeline_run_source_upper(source_id, upper_timestamp)`.
`trigger_type` has no enum check because no closed vocabulary is approved.
`updated_at` is maintained by the application; there is no database trigger.

#### `ops.pipeline_watermark`

Columns: `source_id VARCHAR(50)`, `normal_watermark_type VARCHAR(50)`,
`watermark_timestamp TIMESTAMPTZ`, `tie_breaker UUID`,
`source_revision BIGINT`, `overlap_interval INTERVAL`,
`last_successful_run_id UUID NULL`,
`committed_at TIMESTAMPTZ NULL`, `status VARCHAR(20)`,
`created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP`.

Composite PK `pk_ops_pipeline_watermark(source_id, normal_watermark_type)`;
composite FK `fk_ops_pipeline_watermark_run_source(last_successful_run_id,
source_id)` to `ops.pipeline_run(run_id, source_id) ON DELETE RESTRICT`.
Index `ix_ops_pipeline_watermark_last_run(last_successful_run_id)`.
No status check is defined because the approved design does not enumerate
watermark status values. Backfill/replay never advances this normal watermark.
On publication, `committed_at` stores the same near-commit
`clock_timestamp()` sample as committed evidence; it is not PostgreSQL's exact
commit instant.

#### `ops.source_file`

Columns: `source_file_id UUID`, `source_id VARCHAR(50)`,
`partner_id VARCHAR(50)`, `business_date DATE`,
`file_identifier VARCHAR(255)`, `checksum_sha256 CHAR(64) NULL`,
`expected_at TIMESTAMPTZ NULL`, `arrival_at TIMESTAMPTZ NULL`,
`grace_interval INTERVAL`, `file_state VARCHAR(30)`, `run_id UUID NULL`,
`row_count BIGINT NULL`, `accepted_count BIGINT NULL`,
`rejected_count BIGINT NULL`, `payload_location VARCHAR(1000) NULL`,
`created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP`,
`updated_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP`.

PK `pk_ops_source_file(source_file_id)`; unique
`uq_ops_source_file_schedule(source_id, partner_id, business_date,
file_identifier)`; composite FK `fk_ops_source_file_run_source(run_id,
source_id)` to `ops.pipeline_run(run_id, source_id) ON DELETE RESTRICT`; check
`ck_ops_source_file_state` allows `expected`, `missing`, `received`, `delayed`,
`processing`, `succeeded`, `failed`, `quarantined`, `replay_required`.
Indexes: `ix_ops_source_file_due(source_id, file_state, expected_at)`;
`ix_ops_source_file_run(run_id)`.
`updated_at` is maintained by the application; there is no database trigger.

#### `ops.reconciliation_result`

Columns: `reconciliation_id UUID`, `run_id UUID`, `source_id VARCHAR(50)`,
`reconciliation_scope VARCHAR(100)`, `source_record_key UUID NULL`,
`domain VARCHAR(30) NULL`, `source_revision BIGINT NULL`,
`target_revision BIGINT NULL`, `currency_code CHAR(3) NULL`,
`extracted_count BIGINT DEFAULT 0`, `landed_count BIGINT DEFAULT 0`,
`accepted_count BIGINT DEFAULT 0`, `rejected_count BIGINT DEFAULT 0`,
`duplicate_count BIGINT DEFAULT 0`, `stale_count BIGINT DEFAULT 0`,
`superseded_count BIGINT DEFAULT 0`,
`conflicting_payload_count BIGINT DEFAULT 0`,
`inserted_count BIGINT DEFAULT 0`, `updated_count BIGINT DEFAULT 0`,
`unchanged_count BIGINT DEFAULT 0`, `target_transaction_count BIGINT DEFAULT 0`,
`target_ledger_effect_count BIGINT DEFAULT 0`,
`source_amount NUMERIC(38,6) NULL`, `target_amount NUMERIC(38,6) NULL`,
`difference_amount NUMERIC(38,6) NULL`, `tolerance_amount NUMERIC(38,6) NULL`,
`status VARCHAR(20)`, `reason VARCHAR(1000) NULL`,
`published BOOLEAN DEFAULT FALSE`,
`created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP`.

PK `pk_ops_reconciliation_result(reconciliation_id)`; unique
`uq_ops_reconciliation_result_run_id(run_id, reconciliation_id)` for
run-qualified references; partial unique index
`uq_ops_reconciliation_result_aggregate_scope(run_id, source_id,
reconciliation_scope, domain, currency_code, source_revision, target_revision)
NULLS NOT DISTINCT WHERE source_record_key IS NULL`; partial unique index
`uq_ops_reconciliation_result_record_scope(run_id, source_id,
reconciliation_scope, domain, source_record_key, source_revision,
target_revision, currency_code) NULLS NOT DISTINCT WHERE source_record_key IS
NOT NULL`; composite FK `fk_ops_reconciliation_result_run_source(run_id,
source_id)` to `ops.pipeline_run(run_id, source_id) ON DELETE RESTRICT`; check
`ck_ops_reconciliation_result_status` allows `warning`, `failed`, `passed`;
check `ck_ops_reconciliation_result_counts_nonnegative` requires every count
to be nonnegative; check `ck_ops_reconciliation_result_amounts` requires
either all four amount/tolerance fields to be NULL, or all four to be NOT NULL
with a non-NULL currency, `difference_amount = source_amount - target_amount`,
and `tolerance_amount >= 0`. Its separate aggregate and record-level indexes
allow both result grains in one run.
Index `ix_ops_reconciliation_result_run_status(run_id, status)`.
`reconciliation_scope` identifies the rule/metric scope within a run; optional
source key and revision fields retain record-level context. NULL currency is
allowed only for count-only results; monetary comparison, including an
explicitly converted cross-currency comparison, requires one comparison
currency. Count-only checks set all four
amount/tolerance fields to NULL. `difference_amount` is the exact signed
source-minus-target difference; tolerance is explicit and nonnegative.
`published` is the publication state of this result, not a result status.

#### `ops.quarantine_record`

Columns: `quarantine_id UUID`, `run_id UUID`, `raw_record_id UUID NULL`,
`source_id VARCHAR(50)`,
`source_record_key_original TEXT NULL`, `source_entity_type VARCHAR(50)`,
`source_identifier_type VARCHAR(50)`,
`source_identifier_mapping_version VARCHAR(20)`,
`source_revision BIGINT NULL`,
`payload_hash CHAR(64)`, `rule_id VARCHAR(80)`, `reason VARCHAR(1000)`,
`classification VARCHAR(30)`, `status VARCHAR(20)`,
`corrected_payload_location VARCHAR(1000) NULL`,
`reprocessing_run_id UUID NULL`,
`created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP`,
`updated_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP`.

PK `pk_ops_quarantine_record(quarantine_id)`;
composite FK `fk_ops_quarantine_record_run_source(run_id, source_id)` to
`ops.pipeline_run(run_id, source_id) ON DELETE RESTRICT`;
composite FK `fk_ops_quarantine_record_raw(run_id, raw_record_id)` to
`raw.source_record(run_id, raw_record_id) ON DELETE RESTRICT`;
composite FK `fk_ops_quarantine_record_reprocessing_source(reprocessing_run_id,
source_id)` to `ops.pipeline_run(run_id, source_id) ON DELETE RESTRICT`.
Check `ck_ops_quarantine_record_identifier_mapping` permits `native-v1` only
with identifier type `uuid` and `uuid5-v1` only with a non-UUID identifier
type.
Indexes: `ix_ops_quarantine_record_run_status(run_id, status)`,
`ix_ops_quarantine_record_raw(raw_record_id)`.
No closed status or classification vocabulary is approved for quarantine; the
rule ID and classification are validated against source configuration.
When `raw_record_id` is present, the copied source identifier metadata,
revision, and payload hash must match that raw occurrence; the application
validates this invariant before creating or reprocessing the quarantine row.

#### `ops.alert_record`

Columns: `alert_id UUID`, `run_id UUID NULL`, `source_id VARCHAR(50) NULL`,
`domain VARCHAR(30) NULL`, `severity VARCHAR(20)`, `category VARCHAR(40)`,
`safe_summary VARCHAR(1000)`, `occurrence_count BIGINT DEFAULT 1`,
`first_seen_at TIMESTAMPTZ`, `last_seen_at TIMESTAMPTZ`.

PK `pk_ops_alert_record(alert_id)`; check
`ck_ops_alert_record_run_source_pair` requires a source ID whenever run ID is
present; composite FK `fk_ops_alert_record_run_source(run_id, source_id)` to
`ops.pipeline_run(run_id, source_id) ON DELETE RESTRICT`; check
`ck_ops_alert_record_category` allows
`PIPELINE_FAILURE`, `MISSING_FILE`, `DELAYED_FILE`, `DATA_INTEGRITY`,
`CONTRACT_DRIFT`, `RECONCILIATION_FAILURE`.
Indexes: `ix_ops_alert_record_category_last_seen(category, last_seen_at)`,
`ix_ops_alert_record_run_category(run_id, category, last_seen_at)`.
No severity vocabulary check is defined because none is approved.

#### `ops.lineage_record`

Columns: `lineage_id UUID`, `run_id UUID`, `raw_record_id UUID`,
`canonical_transaction_id UUID NULL`, `source_system VARCHAR(50)`,
`source_entity_type VARCHAR(50)`, `source_identifier_type VARCHAR(50)`,
`source_identifier_mapping_version VARCHAR(20)`,
`source_record_key UUID NULL`, `source_record_key_original TEXT NULL`,
`source_revision BIGINT NULL`,
`validation_classification VARCHAR(30)`, `target_table VARCHAR(100)`,
`target_key VARCHAR(255)`, `target_row_version VARCHAR(100) NULL`,
`dbt_model VARCHAR(100) NULL`,
`created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP`.

PK `pk_ops_lineage_record(lineage_id)`; FK
`fk_ops_lineage_record_run(run_id)` to `ops.pipeline_run(run_id)
ON DELETE RESTRICT`; composite FK
`fk_ops_lineage_record_raw(run_id, raw_record_id)` to raw source record
`ON DELETE RESTRICT`; check
`ck_ops_lineage_record_validation_classification` uses `selected`, `new`,
`newer_revision`, or `identical_revision`;
check `ck_ops_lineage_record_identifier_mapping` permits `native-v1` only with
identifier type `uuid` and `uuid5-v1` only with a non-UUID identifier type;
check `ck_ops_lineage_record_original_identifier` requires original identifier
text whenever the canonical source key is present;
unique index `uq_ops_lineage_record_target_version(run_id, raw_record_id,
target_table, target_key, target_row_version) NULLS NOT DISTINCT`.
Indexes: `ix_ops_lineage_record_raw(raw_record_id, created_at)`,
`ix_ops_lineage_record_target(target_table, target_key)`.
The copied source identity fields (source system, entity type, identifier type,
mapping version, original identifier, canonical key, and revision) must equal
the referenced raw occurrence. The composite FK enforces run ownership; the
publisher validates the copied identity before inserting immutable lineage.
`target_key` and `target_row_version` are VARCHAR because lineage targets are
polymorphic across UUID, BIGINT, and versioned dimension records. The canonical
ID is retained as audit evidence and intentionally has no FK to a cleanable
working table. For ledger rows, `target_key` stores the stable
`ledger_effect_id`; distinct effects therefore have distinct lineage keys, and
Type 2 target versions are distinguished by `target_row_version`.

#### `ops.concurrency_lock`

Columns: `lock_id UUID`, `run_id UUID`, `source_id VARCHAR(50)`,
`lock_owner VARCHAR(255)`, `backend_pid INTEGER`,
`lower_timestamp TIMESTAMPTZ NULL`, `lower_tie_breaker UUID NULL`,
`upper_timestamp TIMESTAMPTZ NULL`, `upper_tie_breaker UUID NULL`,
`status VARCHAR(20)`, `acquired_at TIMESTAMPTZ`,
`released_at TIMESTAMPTZ NULL`,
`created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP`.

PK `pk_ops_concurrency_lock(lock_id)`; composite FK
`fk_ops_concurrency_lock_run_source(run_id, source_id)` to
`ops.pipeline_run(run_id, source_id) ON DELETE RESTRICT`; check
`ck_ops_concurrency_lock_status` allows `acquired` and `released`; check
`ck_ops_concurrency_lock_release` requires acquired rows to have no release
time and released rows to have one; checks
`ck_ops_concurrency_lock_lower_cursor_pair` and
`ck_ops_concurrency_lock_upper_cursor_pair` require each timestamp/tie-breaker
pair to be both NULL or both non-NULL; check
`ck_ops_concurrency_lock_cursor_bounds_order` requires
`(lower_timestamp, lower_tie_breaker) <= (upper_timestamp, upper_tie_breaker)`
when both tuples are complete.
Partial unique index `uq_ops_concurrency_lock_active_source(source_id)
WHERE status = 'acquired'`; index
`ix_ops_concurrency_lock_run_status(run_id, status)`.
`backend_pid` records the PostgreSQL backend observed by the owner. This row
does not acquire or prove ownership of the session advisory lock. The live
PostgreSQL connection's advisory-lock state is authoritative; the row is
persistent operational metadata and may remain stale after connection loss.
Recovery first acquires the session advisory lock; only then may it mark stale
`acquired` rows released and insert a new active row. A stale row therefore
cannot block recovery permanently, and PID or timeout alone never authorizes
release.

#### `ops.batch_checkpoint`

Columns: `run_id UUID`, `batch_number INTEGER`,
`lower_timestamp TIMESTAMPTZ NULL`, `lower_tie_breaker UUID NULL`,
`upper_timestamp TIMESTAMPTZ NULL`, `upper_tie_breaker UUID NULL`,
`expected_record_count BIGINT`, `landed_record_count BIGINT`,
`accepted_record_count BIGINT`, `rejected_record_count BIGINT`,
`duplicate_record_count BIGINT`, `inserted_record_count BIGINT`,
`updated_record_count BIGINT`, `unchanged_record_count BIGINT`,
`payload_checksum CHAR(64) NULL`, `status VARCHAR(20)`,
`started_at TIMESTAMPTZ NULL`, `finished_at TIMESTAMPTZ NULL`.

Composite PK `pk_ops_batch_checkpoint(run_id, batch_number)`;
FK `fk_ops_batch_checkpoint_run(run_id)` to `ops.pipeline_run(run_id)
ON DELETE RESTRICT`;
check `ck_ops_batch_checkpoint_status` allows `pending`, `running`, `landed`,
`loaded`, `reconciled`, `failed`, `abandoned`; check
`ck_ops_batch_checkpoint_counts_nonnegative` applies to all count columns.
Checks `ck_ops_batch_checkpoint_lower_cursor_pair` and
`ck_ops_batch_checkpoint_upper_cursor_pair` require each timestamp/tie-breaker
pair to be both NULL or both non-NULL; check
`ck_ops_batch_checkpoint_cursor_bounds_order` requires
`(lower_timestamp, lower_tie_breaker) <= (upper_timestamp, upper_tie_breaker)`
when both tuples are complete.
Index `ix_ops_batch_checkpoint_status_started(status, started_at)`.

#### `ops.retry_attempt`

Columns: `retry_id UUID`, `run_id UUID`, `attempt_number BIGINT`,
`retry_status VARCHAR(20)`, `source_id VARCHAR(50)`,
`safe_checkpoint VARCHAR(100) NULL`, `started_at TIMESTAMPTZ`,
`finished_at TIMESTAMPTZ NULL`,
`created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP`.

PK `pk_ops_retry_attempt(retry_id)`; unique
`uq_ops_retry_attempt_run_number(run_id, attempt_number)`;
composite FK `fk_ops_retry_attempt_run_source(run_id, source_id)` to
`ops.pipeline_run(run_id, source_id) ON DELETE RESTRICT`;
check `ck_ops_retry_attempt_status` allows `created`, `running`, `succeeded`,
`failed_recoverable`, `failed_permanent`, `abandoned`.
Index `ix_ops_retry_attempt_run_started(run_id, started_at)`.

#### `ops.unresolved_dimension_references`

Columns: `unresolved_reference_id UUID`, `run_id UUID`,
`transaction_key BIGINT NULL`, `dimension_type VARCHAR(50)`,
`dimension_business_key VARCHAR(255)`, `event_timestamp TIMESTAMPTZ`,
`status VARCHAR(20)`, `retry_count INTEGER DEFAULT 0`,
`last_attempt_at TIMESTAMPTZ NULL`, `rematched_dimension_key BIGINT NULL`,
`rematch_run_id UUID NULL`, `audit_payload JSONB NULL`,
`created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP`.

PK `pk_ops_unresolved_dimension_references(unresolved_reference_id)`;
FK `fk_ops_unresolved_dimension_references_run(run_id)` to
`ops.pipeline_run(run_id) ON DELETE RESTRICT`;
FK `fk_ops_unresolved_dimension_references_rematch_run(rematch_run_id)` to
`ops.pipeline_run(run_id) ON DELETE RESTRICT`; deferred composite FK
`fk_ops_unresolved_dimension_references_run_transaction(run_id,
transaction_key)` to `warehouse.fact_transactions(run_id, transaction_key)
ON DELETE RESTRICT`, added after the fact table exists. This prevents a
reference created by one run from attaching to another run's fact. Unique
partial index
`uq_ops_unresolved_dimension_references_transaction(transaction_key,
dimension_type, dimension_business_key) WHERE transaction_key IS NOT NULL`.
Indexes: `ix_ops_unresolved_dimension_references_run_status(run_id, status)`,
`ix_ops_unresolved_dimension_references_retry(status, last_attempt_at)`.
No closed status vocabulary is specified in the approved design.
`rematched_dimension_key` has no FK because it is polymorphic across dimension
tables; `dimension_type` identifies its target relation.

#### `ops.publication_attempt`

Columns: `attempt_id UUID`, `run_id UUID`, `attempt_number BIGINT`,
`attempt_status VARCHAR(20)`, `lock_owner VARCHAR(255) NULL`,
`started_at TIMESTAMPTZ`, `finished_at TIMESTAMPTZ NULL`,
`proposed_watermark_timestamp TIMESTAMPTZ NULL`,
`proposed_watermark_tie_breaker UUID NULL`,
`reconciliation_id UUID NULL`, `dbt_invocation_id VARCHAR(100) NULL`.

PK `pk_ops_publication_attempt(attempt_id)`; unique
`uq_ops_publication_attempt_run_number(run_id, attempt_number)`;
unique `uq_ops_publication_attempt_run_id(run_id, attempt_id)` and
`uq_ops_publication_attempt_run_id_number(run_id, attempt_id, attempt_number)`
for matching audit evidence; FK `fk_ops_publication_attempt_run(run_id)` to
`ops.pipeline_run(run_id) ON DELETE RESTRICT`; composite FK
`fk_ops_publication_attempt_reconciliation(run_id, reconciliation_id)` to
`ops.reconciliation_result(run_id, reconciliation_id) ON DELETE RESTRICT`;
check `ck_ops_publication_attempt_status` allows `created`, `publishing`,
`succeeded`, `failed`, `unknown`, `abandoned`; check
`ck_ops_publication_attempt_watermark_pair` requires the proposed watermark
timestamp and tie-breaker to be both NULL or both non-NULL.
Index `ix_ops_publication_attempt_run_status(run_id, attempt_status,
started_at)`.

#### `ops.committed_publication_evidence`

Columns: `evidence_id UUID`, `attempt_id UUID`, `run_id UUID`,
`attempt_number BIGINT`, `source_id VARCHAR(50)`,
`source_revision_upper_bound BIGINT`,
`cursor_upper_timestamp TIMESTAMPTZ`,
`cursor_upper_tie_breaker UUID`, `committed_at TIMESTAMPTZ`,
`watermark_timestamp TIMESTAMPTZ`,
`watermark_tie_breaker UUID`, `reconciliation_id UUID`,
`dbt_invocation_id VARCHAR(100) NULL`,
`published_transaction_count BIGINT`, `published_ledger_effect_count BIGINT`,
`payload_hash CHAR(64) NULL`.

PK `pk_ops_committed_publication_evidence(evidence_id)`; unique
`uq_ops_committed_publication_evidence_attempt(attempt_id)` and
`uq_ops_committed_publication_evidence_run_attempt(run_id, attempt_id)`;
composite FK `fk_ops_committed_publication_evidence_attempt(run_id, attempt_id,
attempt_number)` to `ops.publication_attempt(run_id, attempt_id,
attempt_number) ON DELETE RESTRICT`;
composite FK `fk_ops_committed_publication_evidence_source(run_id, source_id)`
to `ops.pipeline_run(run_id, source_id) ON DELETE RESTRICT`;
composite FK `fk_ops_committed_publication_evidence_reconciliation(run_id,
reconciliation_id)` to `ops.reconciliation_result(run_id, reconciliation_id)
ON DELETE RESTRICT`;
check `ck_ops_committed_publication_evidence_counts` requires both counts to be
nonnegative.
Index `ix_ops_committed_publication_evidence_committed(run_id, committed_at)`.
Evidence is immutable successful-commit evidence. Application and publication
roles cannot update or delete it. Its row is committed atomically
with warehouse changes, success state, reconciliation publication state, and
watermark advancement. `committed_at` is supplied from
`clock_timestamp()` immediately before commit; PostgreSQL cannot stamp the
future commit instant from within the same transaction. Evidence existence,
not timestamp equality, is authoritative for uncertain-commit recovery.
The publication database role is limited to SELECT/INSERT on this table;
UPDATE/DELETE are not granted to application roles. Archiving must preserve the
immutable evidence and is not part of this milestone.
The evidence row is the authoritative publication-success marker. Recovery
queries it on the primary by `(run_id, attempt_id)` and verifies the attempt
number, source, reconciliation, cursor upper tuple, watermark tuple, and
published counts. A fully matching row means the atomic publication committed
and must not be repeated. A mismatch stops recovery and raises an integrity
alert. If no row exists, absence is actionable only after the prior session's
transaction outcome is resolved; retry then reacquires the source lock and
revalidates source revision and reconciliation. Neither `committed_at` nor a
`published` run status alone proves commit.

#### `ops.publication_failure`

Columns: `failure_id UUID`, `attempt_id UUID`, `run_id UUID`,
`failed_phase VARCHAR(50)`, `error_code VARCHAR(80)`,
`error_class VARCHAR(40)`, `sanitized_message VARCHAR(1000)`,
`sqlstate VARCHAR(5) NULL`, `lock_owner VARCHAR(255) NULL`,
`retryable BOOLEAN`, `occurred_at TIMESTAMPTZ`, `recorded_at TIMESTAMPTZ`.

PK `pk_ops_publication_failure(failure_id)`; unique
`uq_ops_publication_failure_attempt(attempt_id)`; composite FK
`fk_ops_publication_failure_attempt(run_id, attempt_id)` to
`ops.publication_attempt(run_id, attempt_id) ON DELETE RESTRICT`;
index `ix_ops_publication_failure_run_occurred(run_id, occurred_at)`.
This FK prevents an attempt/run mismatch; one failure record is allowed per
attempt.

### 11.2 Inferred Control-Table Details

The following are representation-level completions of already-approved
concepts:

- `reconciliation_scope VARCHAR(100)` is a bounded rule/metric label; source
  ID, optional source key, domain, and source/target revisions are separate
  trace fields. Amounts and tolerance use `NUMERIC(38,6)`. Count-only results
  have all amount/tolerance fields NULL and may omit currency; monetary results
  require one comparison currency, all four values, exact source-minus-target
  difference, and nonnegative tolerance. Aggregate and record-level partial
  unique indexes use PostgreSQL 16 `NULLS NOT DISTINCT` and disjoint
  `source_record_key` predicates.
- `target_key VARCHAR(255)` and `target_row_version VARCHAR(100)` in lineage
  can represent heterogeneous UUID, BIGINT, and Type 2 target identities
  without adding a polymorphic FK. `canonical_transaction_id` remains nullable
  audit evidence, not a reference to cleanable staging data. The unique target
  key includes row version; ledger target keys use stable `ledger_effect_id`.
- `backend_pid INTEGER` stores PostgreSQL's backend identifier. The partial
  unique active-source index implements the already-approved one-active-run
  policy; it does not claim that a persistent row owns a session advisory lock.
  Recovery acquires the session lock before releasing stale metadata, so a
  dead owner's row cannot permanently block a new lock holder.
- `trigger_reference VARCHAR(100)` carries the schedule/on-demand request
  identity without selecting a scheduler-specific ID format. Run count fields
  summarize the already-approved record accounting; detailed counts remain in
  reconciliation results.
- Watermark and publication evidence retain source revision separately from
  the timestamp/UUID extraction cursor. Publication evidence also captures
  the cursor upper tuple needed to explain the committed boundary. All
  nullable cursor pairs have pair-completeness and tuple-order checks; source
  ownership is enforced with composite run/source references.
- `clock_timestamp()` sampled immediately before commit is a near-commit
  timestamp, not an exact PostgreSQL commit timestamp. Only fully matching
  immutable committed evidence on the primary establishes success during
  uncertain-commit recovery.

## 12. Working-Data Retention

Working data is identified by `run_id`. Cleanup runs only against terminal
runs outside the configured retention period:

- abandoned: 7 days by default;
- successful/published: 24 hours after publication by default;
- active, retryable, `failed_recoverable`, `quarantined`, or `publishing`
  runs: never delete.

Retention values are configurable. Cleanup cannot delete independent audit,
lineage, reconciliation, quarantine, watermark or alert history.
Cleanup targets only `staging.working_*` rows for an eligible terminal
`run_id`, in a transaction respecting working-table FK order. It does not delete
the `ops.pipeline_run`, `raw.source_record`, committed evidence, published
facts, lineage, reconciliation, quarantine, watermark, or alert rows.
