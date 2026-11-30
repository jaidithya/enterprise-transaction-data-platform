# PostgreSQL Data and Dimensional Model

## 1. Warehouse Layout

The target PostgreSQL database is partitioned by schema:

| Schema | Purpose |
|---|---|
| `raw` | Source payload and landing metadata |
| `staging` | Standardized, canonical staging tables and rejected records |
| `intermediate` | Reusable joins, normalized events, and data-quality transformations |
| `warehouse` | Dimensions and fact tables |
| `ops` | Runs, watermarks, file tracking, reconciliation, alerts, quarantine, and lineage |

## 2. Canonical Tables

### 2.1 Raw Record Table

Conceptual `raw.source_record` fields:

- record ID;
- source ID;
- source record key;
- source revision;
- source timestamps;
- schema version;
- raw payload or file reference;
- payload hash;
- landing location;
- run ID;
- extracted timestamp.

### 2.2 Canonical Staging Record

Conceptual `staging.canonical_transaction` fields:

- canonical transaction ID;
- run and source record lineage;
- source key and revision;
- domain;
- transaction type;
- event timestamp;
- amount as `NUMERIC(p,s)`;
- currency code;
- source sign;
- processing classification;
- domain-specific JSON or narrow extension fields.

### 2.3 Working Relations

Working relations are created for a single `run_id` and are excluded from
published reporting. Initial relation prefixes:

- `working_<run_id>.raw_source_record`
- `working_<run_id>.canonical_transaction`
- `working_<run_id>.dimension_candidates`
- `working_<run_id>.fact_transaction`
- `working_<run_id>.fact_finance_ledger`
- `working_<run_id>.reconciliation`

A run-scoped relation shall not be referenced by a Streamlit business view.

Working tables shall be fixed tables with `run_id` columns, not dynamic
schemas. Working raw and canonical rows must have matching `run_id` foreign-key
relationships. Working data may not reference a raw record owned by another run.

Working-data retention is configurable:

- abandoned runs default to 7 days;
- successful runs default to 24 hours after publication;
- active and recoverable runs are never deleted;
- audit, lineage, reconciliation and quarantine history is retained separately.

Database JSON is used only for domain extensions that are not yet modeled or
that remain source-specific. Core reporting fields are explicit columns.

## 3. Finance Dimensional Model

Initial dimensions:

- `warehouse.dim_account`;
- `warehouse.dim_customer`;
- `warehouse.dim_transaction_type`;
- `warehouse.dim_currency`;
- `warehouse.dim_date`.

Initial facts:

- `warehouse.fact_transactions`;
- `warehouse.fact_finance_ledger`.

### 3.1 Finance Fact Grain

One row represents **one accepted source Finance transaction event** identified
by the source's natural key and revision. Deposits, withdrawals, transfers, and
payments are distinct transaction type rows.

A transfer shall not be represented as an extra revenue fact. It may use:
one transaction fact plus exactly two account-level ledger-effect rows. This is
the approved Finance fact grain and shall not count the transfer twice in
transaction amount or revenue metrics.

### 3.2 Business and Surrogate Keys

Every fact or dimension has:

- a source-natural or composite business key;
- a warehouse surrogate key;
- source system identification.

Dimension lookups use the surrogate key in facts. Dimension uniqueness is
enforced for current dimensions and effective-dated dimension versions.

## 4. SCD Patterns

SCD Type 1 is used for attributes that are current-state-only.

SCD Type 2 is used for attributes where history matters, including customer
classification or account status. Type 2 records include:

- surrogate key;
- natural key;
- effective start timestamp;
- effective end timestamp;
- current indicator;
- source revision;
- hash or changed-attribute marker.

Fact rows retain the effective dimension surrogate key appropriate to the
business event time.

### 4.1 SCD Key and Type Rules

Natural keys are scoped by source system and domain:

- account: `(source_system, account_natural_key)`;
- customer: `(source_system, customer_natural_key)`;
- transaction type: `(source_system, transaction_type_code)`;
- currency: `(source_system, currency_code)`;
- date: `(domain, calendar_date)`.

Type 1 dimensions use one current row per scoped natural key. Type 2 dimensions
use effective-dated rows for attributes that require history.

Unknown members are excluded from ordinary natural-key and effective-interval
constraints. Each applicable dimension initializes row `-1` with
`is_unknown = TRUE`. Normal identity sequences start at 1. A row with
`surrogate_key = -1` requires `is_unknown = TRUE`; a row with
`is_unknown = FALSE` requires `surrogate_key > 0`.

### 4.2 SCD Rematch Rules

For Type 2 dimensions, a fact is matched by:

`effective_start_timestamp <= transaction_event_timestamp`
and
`(effective_end_timestamp IS NULL OR transaction_event_timestamp < effective_end_timestamp)`.

If no row matches, the fact uses reserved unknown surrogate key `-1` and
creates `ops.unresolved_dimension_references`. Late-arriving dimension changes
shall not alter the fact timestamp or source attributes. Rematching:

1. finds the dimension row valid at the fact event timestamp;
2. updates only the fact's dimension foreign key;
3. creates rematch lineage/audit state;
4. increments or clears unresolved status;
5. publishes the rematch only in a successful publication transaction.

## 5. Retails and Telecom Readiness

Retail fact grain:

- one row per accepted purchase, return, or refund event;
- original transaction references retained separately;
- gross sales and net sales rules remain explicit;
- return/refund links prevent applying the same reversal twice.

Telecom fact grain:

- one row per billing, recharge, or subscription payment event;
- invoice/payment types remain distinct;
- recognized revenue is modeled only with explicit dbt recognition logic.

The common fact pattern may be an abstract canonical transaction table, while
domain marts provide specific fact tables.

## 6. Decimal and Currency

Monetary columns use PostgreSQL `NUMERIC` with precision and scale from
configuration. Python uses `decimal.Decimal`; binary floating-point is forbidden
for source or reconciliation totals.

Currency conversion requires explicit currency and exchange-rate metadata.
Same-currency reconciliation is preferred. Cross-currency totals preserve source
and target currencies rather than silently converting.

### 6.1 Canonical SHA-256 Payload Contract

The Finance source payload hash is calculated over canonical business fields
only. It uses UTF-8 JSON serialization with:

- lexicographically ordered object keys;
- fixed field allowlist;
- null represented by a defined `null` JSON value;
- decimal values serialized as fixed-scale strings without exponent notation;
- all timestamps normalized to UTC ISO-8601 with seconds or microseconds fixed
  by the source contract;
- UUIDs serialized in canonical lowercase string form;
- string values preserved without trimming except where the contract explicitly
  declares normalized whitespace.

Ingestion metadata, run ID, extraction timestamp, landing location, payload
hash itself, and schema-version wrapper metadata are excluded.

## 7. dbt Architecture

```mermaid
flowchart LR
    RAW[raw.source_record] --> STAGING[staging dbt models]
    STAGING --> INT[intermediate domain models]
    INT --> DIM[warehouse dimensions]
    INT --> FACT[warehouse facts]
    DIM --> FACT
    FACT --> MART[domain marts]
```

Recommended dbt layers:

- `models/staging`: source contract and field standardization;
- `models/intermediate`: joins, duplicate handling, event normalization;
- `models/marts/finance`: Finance dimensions, facts, and tests;
- `models/marts/retail`: later purchase/return/refund semantic marts;
- `models/marts/telecom`: later billing/recharge/subscription marts.

dbt tests cover uniqueness, required fields, accepted relationships, duplicate
keys, semantic type values, and singular reconciliation tests.

## 8. Exact Database and Table Specification

### 8.1 Database and Schema Names

| Database | Schema | Purpose |
|---|---|---|
| `finance_source` | `finance` | Synthetic source entities |
| `transaction_warehouse` | `raw` | Preserved source landing |
| `transaction_warehouse` | `staging` | Canonical accepted, rejected and working staging |
| `transaction_warehouse` | `intermediate` | Shared normalization and dbt intermediate models |
| `transaction_warehouse` | `warehouse` | Published dimensions, transaction facts and ledger facts |
| `transaction_warehouse` | `ops` | Audit and recovery control |

UTC convention: all timestamp columns use `TIMESTAMPTZ` and store UTC.
Monetary columns use `NUMERIC(38, 2)` unless the source contract defines another
fixed scale from 2 to 6. Currency and scale must be explicit.

### 8.2 Finance Source Tables

#### `finance.accounts`

| Column | PostgreSQL type | Null | Default | Key |
|---|---|---|---|---|
| `account_id` | `UUID` | NOT NULL | none | Primary |
| `customer_id` | `UUID` | NOT NULL | none | Foreign key to customers |
| `account_type` | `VARCHAR(50)` | NOT NULL | none | Check allowed values |
| `account_status` | `VARCHAR(30)` | NOT NULL | `'ACTIVE'` | Check allowed values |
| `created_at` | `TIMESTAMPTZ` | NOT NULL | none | none |
| `updated_at` | `TIMESTAMPTZ` | NOT NULL | none | incremental tie-break source |

#### `finance.customers`

| Column | PostgreSQL type | Null | Default | Key |
|---|---|---|---|---|
| `customer_id` | `UUID` | NOT NULL | none | Primary |
| `customer_status` | `VARCHAR(30)` | NOT NULL | `'ACTIVE'` | Check allowed values |
| `customer_segment` | `VARCHAR(50)` | NOT NULL | none | none |
| `created_at` | `TIMESTAMPTZ` | NOT NULL | none | none |
| `updated_at` | `TIMESTAMPTZ` | NOT NULL | none | incremental candidate |

#### `finance.transactions`

| Column | PostgreSQL type | Null | Default | Key |
|---|---|---|---|---|
| `transaction_id` | `UUID` | NOT NULL | none | Primary |
| `source_system` | `VARCHAR(50)` | NOT NULL | `'FINANCE_SOURCE'` | Composite business identity |
| `account_id` | `UUID` | NOT NULL | none | Foreign key to accounts |
| `destination_account_id` | `UUID` | NULL | none | Foreign key for transfer |
| `transaction_type` | `VARCHAR(30)` | NOT NULL | none | Check DEPOSIT/WITHDRAWAL/TRANSFER/PAYMENT |
| `amount` | `NUMERIC(38, 2)` | NOT NULL | none | Check greater than or equal to zero |
| `currency_code` | `CHAR(3)` | NOT NULL | none | none |
| `transaction_status` | `VARCHAR(30)` | NOT NULL | `'COMPLETED'` | Check allowed values |
| `transaction_timestamp` | `TIMESTAMPTZ` | NOT NULL | none | event time |
| `updated_at` | `TIMESTAMPTZ` | NOT NULL | none | incremental lower/upper cursor |
| `source_revision` | `BIGINT` | NOT NULL | none | authoritative source revision |

Unique constraint: `(source_system, transaction_id)`. Recommended indexes:
`(updated_at, transaction_id)`, `(account_id, updated_at)`,
`(destination_account_id, updated_at)`.

### 8.3 Raw and Staging Tables

#### `raw.source_record`

Columns: `raw_record_id UUID primary key`, `run_id UUID not null`,
`source_id VARCHAR(50) not null`, `source_system VARCHAR(50) not null`,
`source_record_key UUID not null`, `source_revision BIGINT not null`,
`source_update_timestamp TIMESTAMPTZ`, `source_event_timestamp TIMESTAMPTZ`,
`schema_version VARCHAR(30)`, `payload_hash CHAR(64) not null`,
`raw_payload JSONB` nullable, `landing_location VARCHAR(1000)`,
`extracted_timestamp TIMESTAMPTZ not null`, `is_working BOOLEAN not null default true`.

Unique: `(run_id, source_system, source_record_key, source_revision)`.
Index: `(source_system, source_record_key, source_update_timestamp)`.

#### `staging.canonical_transaction`

Columns: `canonical_transaction_id UUID primary key`, `raw_record_id UUID foreign
key`, `run_id UUID not null`, `source_system VARCHAR(50) not null`,
`source_record_key UUID not null`, `source_revision BIGINT not null`,
`source_update_timestamp TIMESTAMPTZ not null`,
`source_event_timestamp TIMESTAMPTZ not null`, `domain VARCHAR(30) not null`,
`transaction_type VARCHAR(50) not null`, `amount NUMERIC(38,6) not null`,
`currency_code CHAR(3) not null`, `source_sign SMALLINT not null`,
`payload_hash CHAR(64) not null`, `processing_classification VARCHAR(30)`,
`domain_extension JSONB`, `is_working BOOLEAN not null default true`.

Checks: `domain = 'FINANCE'` initially or configured domain; `source_sign in (-1,1)`;
`processing_classification` in `new, newer_revision, identical_revision,
stale_revision, superseded_revision, conflicting_payload, rejected, duplicate`.

### 8.4 Published Dimensions

Recommended table: `warehouse.dim_account`.

Natural key `account_natural_key VARCHAR(255)`; surrogate
`account_key BIGINT`; customer key `BIGINT`; attributes, effective timestamps,
current flag and source revision.

All dimensions reserve surrogate key `-1` as unknown. Each dimension table
uses surrogate primary key and natural/effective unique constraints.

Type 2 recommended columns:

- `*_key BIGINT primary key`;
- `*_natural_key VARCHAR(255) not null`;
- `effective_start_timestamp TIMESTAMPTZ not null`;
- `effective_end_timestamp TIMESTAMPTZ null`;
- `is_current BOOLEAN not null`;
- `source_revision BIGINT`;
- `source_update_timestamp TIMESTAMPTZ not null`;
- `payload_hash CHAR(64) not null`.

Unique validity interval: `(natural_key, effective_start_timestamp)`.
No overlapping same-natural-key intervals.

PostgreSQL may enforce non-overlap with `btree_gist` and an exclusion
constraint scoped by source system and natural key. The extension is approved
as a proposed implementation, subject to runtime validation. If unavailable,
publication and rematch application transactions must enforce no overlap.

### 8.5 Published Transaction and Ledger Facts

#### `warehouse.fact_transactions`

One row per business transaction.

| Column | PostgreSQL type | Null | Default | Key |
|---|---|---|---|---|
| `transaction_key` | `BIGINT` | NOT NULL | none | Surrogate primary key |
| `source_system` | `VARCHAR(50)` | NOT NULL | none | Composite business key |
| `source_transaction_id` | `UUID` | NOT NULL | none | Composite business key |
| `source_revision` | `BIGINT` | NOT NULL | none | precedence |
| `domain` | `VARCHAR(30)` | NOT NULL | none | check FINANCE/RETAIL/TELECOM |
| `transaction_type` | `VARCHAR(50)` | NOT NULL | none | transaction semantic |
| `transaction_timestamp` | `TIMESTAMPTZ` | NOT NULL | none | event time |
| `currency_code` | `CHAR(3)` | NOT NULL | none | currency |
| `transaction_amount` | `NUMERIC(38,6)` | NOT NULL | none | business amount |
| `source_sign` | `SMALLINT` | NOT NULL | none | check -1 or 1 |
| `account_key` | `BIGINT` | NOT NULL | `-1` | Foreign key to dim_account |
| `destination_account_key` | `BIGINT` | NULL | `-1` | Transfer destination |
| `run_id` | `UUID` | NOT NULL | none | ops run foreign key |
| `raw_record_id` | `UUID` | NOT NULL | none | raw lineage foreign key |
| `published_at` | `TIMESTAMPTZ` | NOT NULL | `CURRENT_TIMESTAMP` | publication timestamp |

Unique: `(source_system, domain, source_transaction_id)`.

#### `warehouse.fact_finance_ledger`

One row per account-level ledger effect. A transfer creates exactly two balanced
rows with the same `source_transaction_id` and opposing `signed_amount`.

| Column | PostgreSQL type | Null | Default | Key |
|---|---|---|---|---|
| `ledger_key` | `BIGINT` | NOT NULL | none | Surrogate primary key |
| `ledger_effect_id` | `UUID` | NOT NULL | none | Deterministic source-business effect identity |
| `transaction_key` | `BIGINT` | NOT NULL | none | Foreign key to fact_transactions |
| `source_transaction_id` | `UUID` | NOT NULL | none | Lineage business key |
| `source_account_natural_key` | `UUID` | NOT NULL | none | Stable source account identity |
| `account_key` | `BIGINT` | NOT NULL | `-1` | Rematchable surrogate foreign key |
| `ledger_effect` | `VARCHAR(20)` | NOT NULL | none | DEBIT or CREDIT |
| `signed_amount` | `NUMERIC(38,6)` | NOT NULL | none | Debit negative/Credit positive |
| `currency_code` | `CHAR(3)` | NOT NULL | none | currency |
| `effect_timestamp` | `TIMESTAMPTZ` | NOT NULL | none | ledger event time |
| `source_revision` | `BIGINT` | NOT NULL | none | precedence |
| `run_id` | `UUID` | NOT NULL | none | ops run foreign key |
| `published_at` | `TIMESTAMPTZ` | NOT NULL | `CURRENT_TIMESTAMP` | publication timestamp |

Unique: `(ledger_effect_id)` and `(transaction_key, ledger_effect, source_account_natural_key)`.
Check: `ledger_effect='DEBIT'` requires negative `signed_amount`;
`ledger_effect='CREDIT'` requires positive `signed_amount`.
Transfer balance invariant: for each `transaction_key` with type TRANSFER,
`SUM(signed_amount) = 0` and exactly two published ledger rows exist.

Reporting aggregation:

- Count and transaction amount use `fact_transactions`.
- Account balance and debit/credit totals use `fact_finance_ledger`.
- Revenue metrics use no transfer and no withdrawal/deposit fact unless an
  approved domain metric explicitly defines and documents a payment/fee rule.
- One transfer contributes once to business transaction count and once to debit
  and credit ledger totals, never once per ledger row in transaction amount.

Revised Finance transactions replace their complete published ledger effect set
in the same publication transaction. The previous row set is deleted only after
the newer revision, currency, transfer balance and transaction grain are
validated; replacement and fact update commit atomically.

## 9. Entity Relationships

```mermaid
erDiagram
    raw_source_record ||--|| staging_canonical_transaction : originates
    staging_canonical_transaction ||--o| warehouse_fact_transactions : publishes
    warehouse_fact_transactions ||--o{ warehouse_fact_finance_ledger : creates
    warehouse_fact_transactions }o--|| warehouse_dim_transaction_type : uses
    warehouse_fact_transactions }o--|| warehouse_dim_currency : uses
    warehouse_fact_transactions }o--|| warehouse_dim_account : source_account
    warehouse_fact_transactions }o--o| warehouse_dim_account : destination_account
    warehouse_fact_transactions }o--|| warehouse_dim_date : occurs_on
    warehouse_fact_finance_ledger }o--|| warehouse_dim_account : affects
    ops_pipeline_run ||--o{ raw_source_record : extracts
    ops_pipeline_run ||--o{ staging_canonical_transaction : validates
    ops_pipeline_run ||--o{ warehouse_fact_transactions : publishes
    ops_pipeline_run ||--o{ ops_reconciliation_result : reconciles
    ops_unresolved_dimension_references }o--|| ops_pipeline_run : created_by
    ops_unresolved_dimension_references }o--o| warehouse_fact_transactions : relates_to
```

## 10. Complete Physical Table Inventory

Surrogate keys use `BIGINT GENERATED BY DEFAULT AS IDENTITY (START WITH 1)`.
Unknown dimension surrogate key `-1` is inserted manually. The reserved key is
excluded from identity sequences and cannot be assigned normal identity values.

### 10.1 Source Tables

#### `finance_source.finance.customers`

| Column | Type | Null | Default | Constraint |
|---|---|---|---|---|
| `customer_id` | `UUID` | NO | none | Primary key |
| `customer_status` | `VARCHAR(30)` | NO | `ACTIVE` | Allowed-status check |
| `customer_segment` | `VARCHAR(50)` | NO | none | Not empty check |
| `created_at` | `TIMESTAMPTZ` | NO | `CURRENT_TIMESTAMP` | none |
| `updated_at` | `TIMESTAMPTZ` | NO | none | none |

#### `finance_source.finance.accounts`

| Column | Type | Null | Default | Constraint |
|---|---|---|---|---|
| `account_id` | `UUID` | NO | none | Primary key |
| `customer_id` | `UUID` | NO | none | FK `customers.customer_id`, `ON DELETE RESTRICT` |
| `account_type` | `VARCHAR(50)` | NO | none | Allowed-type check |
| `account_status` | `VARCHAR(30)` | NO | `ACTIVE` | Allowed-status check |
| `created_at` | `TIMESTAMPTZ` | NO | `CURRENT_TIMESTAMP` | none |
| `updated_at` | `TIMESTAMPTZ` | NO | none | none |

Indexes: `(updated_at, account_id)`, `(customer_id, updated_at)`.

#### `finance_source.finance.transactions`

| Column | Type | Null | Default | Constraint |
|---|---|---|---|---|
| `transaction_id` | `UUID` | NO | none | Primary key |
| `source_system` | `VARCHAR(50)` | NO | `FINANCE_SOURCE` | Composite key component |
| `account_id` | `UUID` | NO | none | FK `accounts.account_id`, `ON DELETE RESTRICT` |
| `destination_account_id` | `UUID` | YES | none | Transfer-only FK, `ON DELETE RESTRICT` |
| `transaction_type` | `VARCHAR(30)` | NO | none | Allowed-type check |
| `amount` | `NUMERIC(38,2)` | NO | none | `amount >= 0` |
| `currency_code` | `CHAR(3)` | NO | none | Uppercase ISO-style check |
| `transaction_status` | `VARCHAR(30)` | NO | `COMPLETED` | Allowed-status check |
| `transaction_timestamp` | `TIMESTAMPTZ` | NO | none | UTC event timestamp |
| `updated_at` | `TIMESTAMPTZ` | NO | none | Cursor timestamp |
| `source_revision` | `BIGINT` | NO | none | `source_revision > 0` |

Unique: `(source_system, transaction_id)`.
Transfer check: transfer requires destination account and different account UUID;
non-transfer requires destination account to be null.
Indexes: `(updated_at, transaction_id)`, `(account_id, updated_at)`,
`(destination_account_id, updated_at)`, `(source_revision)`.

### 10.2 Raw and Working Tables

#### `transaction_warehouse.raw.source_record`

Columns: `raw_record_id UUID PK`, `run_id UUID NOT NULL FK pipeline_run`,
`source_id VARCHAR(50) NOT NULL`, `source_system VARCHAR(50) NOT NULL`,
`source_record_key UUID NOT NULL`, `source_revision BIGINT NOT NULL`,
`source_update_timestamp TIMESTAMPTZ`, `source_event_timestamp TIMESTAMPTZ`,
`schema_version VARCHAR(30) NOT NULL`, `payload_hash CHAR(64) NOT NULL`,
`raw_payload JSONB`, `landing_location VARCHAR(1000)`,
`source_location VARCHAR(1000)`, `source_row_number BIGINT`,
`extracted_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`,
`created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`.

Unique raw occurrences: `(run_id, source_location, source_row_number)` and
`(run_id, source_system, source_record_key, source_revision, source_location,
source_row_number)`. This preserves duplicate and conflicting source occurrences.
The run FK uses `ON DELETE RESTRICT`.
Indexes: `(run_id)`, `(source_system, source_record_key, source_revision)`,
`(payload_hash)`, `(extracted_at)`.

#### `transaction_warehouse.staging.working_source_record`

Columns: `run_id UUID`, `raw_record_id UUID`, `source_system VARCHAR(50)`,
`source_record_key UUID`, `source_revision BIGINT`, `payload_hash CHAR(64)`,
`classification VARCHAR(30)`, `created_at TIMESTAMPTZ`.

Primary key: `(run_id, raw_record_id)`.
Foreign key: composite `(run_id, raw_record_id)` to a matching raw record/run
pair; `ON DELETE CASCADE` is permitted only with terminal working-data cleanup.
Unique accepted working occurrence: `(run_id, source_system, source_record_key,
source_revision)`.

#### `transaction_warehouse.staging.working_canonical_transaction`

Columns: `run_id UUID`, `canonical_transaction_id UUID`,
`raw_record_id UUID`, `source_system VARCHAR(50)`,
`source_transaction_id UUID`, `source_revision BIGINT`,
`source_update_timestamp TIMESTAMPTZ`, `source_event_timestamp TIMESTAMPTZ`,
`domain VARCHAR(30)`, `transaction_type VARCHAR(50)`,
`amount NUMERIC(38,6)`, `currency_code CHAR(3)`, `source_sign SMALLINT`,
`payload_hash CHAR(64)`, `classification VARCHAR(30)`,
`domain_extension JSONB`, `created_at TIMESTAMPTZ`.

Primary key: `(run_id, canonical_transaction_id)`.
Composite FK: `(run_id, raw_record_id)` to `working_source_record`.
Unique accepted candidate: `(run_id, source_system, source_transaction_id,
source_revision)`.

#### `transaction_warehouse.staging.working_dimension_candidate`,
`working_fact_transaction`, `working_fact_finance_ledger`, and
`working_reconciliation`

Each table includes `run_id UUID NOT NULL` and its own primary key or composite
key. Every row references no raw or canonical record outside the same run.
Working tables use `ON DELETE CASCADE` only under terminal run cleanup; audit
and published tables use `ON DELETE RESTRICT`.

### 10.3 Published Tables

Published dimensions are fully described in section 8 and use identity starting
at 1, key `-1` for unknown, scoped natural keys and effective-dated Type 2 rules.

#### `warehouse.fact_transactions`

Primary key: `transaction_key BIGINT`.
Unique: `(source_system, domain, source_transaction_id)`.
Foreign keys: account, destination account, date, transaction type, currency,
run and raw record. Unknown account references use key `-1`.
No `is_published` field is required because these tables contain published rows
only; `published_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP` is retained.

#### `warehouse.fact_finance_ledger`

Primary key: `ledger_key BIGINT`.
Unique: `(ledger_effect_id)` and
`(transaction_key, ledger_effect, source_account_natural_key)`.
Ledger effect ID is immutable across rematching.
Foreign keys use `ON DELETE RESTRICT`.

### 10.4 Operational Tables

All operational tables use UTC `TIMESTAMPTZ` and default `created_at` to
`CURRENT_TIMESTAMP` unless separately specified.

#### `ops.pipeline_run`

Columns: `run_id UUID PK`, `source_id VARCHAR(50) NOT NULL`,
`domain VARCHAR(30) NOT NULL`, `load_mode VARCHAR(20) NOT NULL`,
`trigger_type VARCHAR(20) NOT NULL`, `run_status VARCHAR(30) NOT NULL`,
`lower_timestamp TIMESTAMPTZ`, `lower_tie_breaker UUID`,
`upper_timestamp TIMESTAMPTZ`, `upper_tie_breaker UUID`,
`overlap_interval INTERVAL`, `batch_size INTEGER NOT NULL`,
`started_at TIMESTAMPTZ NOT NULL`, `finished_at TIMESTAMPTZ`,
`dbt_invocation_id VARCHAR(100)`, `error_code VARCHAR(80)`,
`error_summary VARCHAR(1000)`, `is_backfill BOOLEAN NOT NULL`,
`created_at TIMESTAMPTZ NOT NULL`, `updated_at TIMESTAMPTZ NOT NULL`.

Indexes: `(source_id, run_status)`, `(started_at)`, `(source_id, upper_timestamp)`.

#### `ops.publication_attempt`

Columns: `attempt_id UUID PK`, `run_id UUID NOT NULL`,
`attempt_number BIGINT NOT NULL`, `attempt_status VARCHAR(20) NOT NULL`,
`lock_owner VARCHAR(255)`, `started_at TIMESTAMPTZ NOT NULL`,
`finished_at TIMESTAMPTZ`, `proposed_watermark_timestamp TIMESTAMPTZ`,
`proposed_watermark_tie_breaker UUID`, `dbt_invocation_id VARCHAR(100)`,
`reconciliation_id UUID`.

Unique: `(run_id, attempt_number)`.
Foreign keys use `ON DELETE RESTRICT`.

#### `ops.committed_publication_evidence`

Columns: `evidence_id UUID PK`, `attempt_id UUID NOT NULL`,
`run_id UUID NOT NULL`, `source_id VARCHAR(50) NOT NULL`,
`committed_at TIMESTAMPTZ NOT NULL`, `watermark_timestamp TIMESTAMPTZ NOT NULL`,
`watermark_tie_breaker UUID NOT NULL`, `reconciliation_id UUID NOT NULL`,
`dbt_invocation_id VARCHAR(100)`, `published_transaction_count BIGINT`,
`published_ledger_effect_count BIGINT`, `payload_hash CHAR(64)`.

Unique: `(attempt_id)`, `(run_id, attempt_id)`.
The evidence row, warehouse changes, lineage, successful status and watermark
are committed by the same publication transaction.

#### `ops.publication_failure`

Columns: `failure_id UUID PK`, `attempt_id UUID NOT NULL`,
`run_id UUID NOT NULL`, `failed_phase VARCHAR(50) NOT NULL`,
`error_code VARCHAR(80) NOT NULL`, `error_class VARCHAR(40) NOT NULL`,
`sanitized_message VARCHAR(1000) NOT NULL`, `sqlstate VARCHAR(5)`,
`lock_owner VARCHAR(255)`, `retryable BOOLEAN NOT NULL`,
`occurred_at TIMESTAMPTZ NOT NULL`, `recorded_at TIMESTAMPTZ NOT NULL`.

Unique: `(attempt_id)`.
Cross-table mismatch of run and attempt is prohibited by a matching composite
foreign key or publication service invariant.

#### Remaining control tables

`ops.pipeline_watermark`, `ops.batch_checkpoint`, `ops.source_file`,
`ops.reconciliation_result`, `ops.quarantine_record`, `ops.alert_record`,
`ops.lineage_record`, `ops.concurrency_lock`, `ops.retry_attempt`,
and `ops.unresolved_dimension_references` retain the exact columns already
specified in the control-table design, with UTC timestamps, named constraints
and indexes listed there.

### 10.5 Dimension Tables

Every dimension table has a surrogate primary key `*_key BIGINT`. Natural
identity is scoped by source system and domain. Unknown member row `-1` is
initialized once and has `is_unknown = TRUE`.

#### `warehouse.dim_account`

- `account_key BIGINT PK`;
- `source_system VARCHAR(50) NOT NULL`;
- `account_natural_key UUID NOT NULL`;
- `customer_key BIGINT NOT NULL DEFAULT -1`;
- `account_type VARCHAR(50)`;
- `account_status VARCHAR(30)`;
- `effective_start_at TIMESTAMPTZ`;
- `effective_end_at TIMESTAMPTZ`;
- `is_current BOOLEAN`;
- `source_revision BIGINT`;
- `is_unknown BOOLEAN NOT NULL`;
- `created_at TIMESTAMPTZ NOT NULL`;

Type 2 effective columns are required for historical account states.

#### `warehouse.dim_customer`

- `customer_key BIGINT PK`;
- `source_system VARCHAR(50) NOT NULL`;
- `customer_natural_key UUID NOT NULL`;
- `customer_status VARCHAR(30)`;
- `customer_segment VARCHAR(50)`;
- `effective_start_at TIMESTAMPTZ`;
- `effective_end_at TIMESTAMPTZ`;
- `is_current BOOLEAN`;
- `source_revision BIGINT`;
- `is_unknown BOOLEAN NOT NULL`;
- `created_at TIMESTAMPTZ NOT NULL`.

#### `warehouse.dim_transaction_type`

- `transaction_type_key BIGINT PK`;
- `source_system VARCHAR(50) NOT NULL`;
- `transaction_type_code VARCHAR(30) NOT NULL`;
- `is_revenue_candidate BOOLEAN NOT NULL DEFAULT FALSE`;
- `is_unknown BOOLEAN NOT NULL`;
- `created_at TIMESTAMPTZ NOT NULL`.

This is a Type 1 dimension for transaction semantics.

#### `warehouse.dim_currency`

- `currency_key BIGINT PK`;
- `source_system VARCHAR(50) NOT NULL`;
- `currency_code CHAR(3) NOT NULL`;
- `decimal_places SMALLINT NOT NULL`;
- `is_unknown BOOLEAN NOT NULL`;
- `created_at TIMESTAMPTZ NOT NULL`.

This is a Type 1 dimension.

#### `warehouse.dim_date`

- `date_key BIGINT PK`;
- `calendar_date DATE NOT NULL`;
- `source_system VARCHAR(50) NOT NULL DEFAULT 'COMMON'`;
- `year SMALLINT`, `month SMALLINT`, `day SMALLINT`;
- `is_unknown BOOLEAN NOT NULL`;
- `created_at TIMESTAMPTZ NOT NULL`.

This is a Type 1 calendar dimension.

The unknown member in each dimension uses key `-1`, `is_unknown = TRUE`,
and no ordinary natural-key value. Normal rows use positive keys,
`is_unknown = FALSE`, and appropriate scoped natural keys.

### 10.6 Intermediate Tables

`intermediate.normalized_transaction`:

- `normalized_transaction_id UUID PK`;
- `run_id UUID NOT NULL`;
- `raw_record_id UUID NOT NULL`;
- `source_system VARCHAR(50)`;
- `source_transaction_id UUID`;
- `source_revision BIGINT`;
- `domain VARCHAR(30)`;
- `transaction_type VARCHAR(50)`;
- `amount NUMERIC(38,6)`;
- `currency_code CHAR(3)`;
- `event_timestamp TIMESTAMPTZ`;
- `payload_hash CHAR(64)`;
- `created_at TIMESTAMPTZ`.

`intermediate.finance_ledger_effect`:

- `ledger_effect_id UUID PK`;
- `run_id UUID NOT NULL`;
- `source_transaction_id UUID`;
- `source_revision BIGINT`;
- `source_account_natural_key UUID`;
- `ledger_effect VARCHAR(6)`;
- `signed_amount NUMERIC(38,6)`;
- `currency_code CHAR(3)`;
- `effect_timestamp TIMESTAMPTZ`;
- `created_at TIMESTAMPTZ`.
