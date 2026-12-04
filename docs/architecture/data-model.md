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

Working relations are fixed `staging.working_*` tables keyed by `run_id` and
excluded from published reporting. No per-run schema or dynamically named
relation is created. The complete physical contract is in section 11.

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

One row represents **one currently published accepted source Finance
transaction** identified by its source business key. `source_revision` records
the selected version; a newer accepted revision replaces the prior published
version. Deposits, withdrawals, transfers, and payments are distinct
transaction type rows.

A transfer shall not be represented as an extra revenue fact. It may use:
one transaction fact plus exactly two account-level ledger-effect rows when
its amount is nonzero. A zero-value transfer has one transaction fact and no
ledger effects. This is the approved Finance fact grain and shall not count
the transfer twice in transaction amount or revenue metrics.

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
- date: `(source_system, calendar_date)`; the shared calendar uses
  `source_system = 'COMMON'`.

Type 1 dimensions use one current row per scoped natural key. Type 2 dimensions
use effective-dated rows for attributes that require history.

Unknown members are excluded from ordinary natural-key and effective-interval
constraints. Each applicable dimension initializes row `-1` with
`is_unknown = TRUE`. Normal identity sequences start at 1. A row with
`surrogate_key = -1` requires `is_unknown = TRUE`; a row with
`is_unknown = FALSE` requires `surrogate_key > 0`.

### 4.2 SCD Rematch Rules

For Type 2 dimensions, a fact is matched by:

`effective_start_at <= transaction_event_timestamp`
and
`(effective_end_at IS NULL OR transaction_event_timestamp < effective_end_at)`.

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

## 8. Database, Source, and Published-Data Context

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

The fixed, run-scoped physical tables are `raw.source_record`,
`staging.working_source_record`, and
`staging.working_canonical_transaction`. Raw identity is a physical occurrence
identity, not a business transaction uniqueness rule. The complete columns,
constraints, indexes, and deletion behavior are specified in section 11.
`staging.canonical_transaction` is a conceptual canonical contract, not an
additional persistent table.

### 8.4 Published Dimensions

The physical natural-key types are those in section 11.4. Type 2 rows use
`effective_start_at` and `effective_end_at`. Unknown rows use key `-1` and have
no ordinary natural-key value. Natural-key uniqueness excludes unknown rows.
Type 2 interval non-overlap is checked in the publication/rematch transaction;
the initial physical design does not require `btree_gist` or another extension.

### 8.5 Published Transaction and Ledger Facts

The complete physical definitions, including dimension surrogate foreign keys,
are in section 11.4. The source transaction and ledger grains below remain
unchanged.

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

One row per account-level ledger effect. A nonzero transfer creates exactly two
balanced rows with the same `source_transaction_id` and opposing
`signed_amount`; a zero transfer creates none.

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
Transfer balance invariant: for each nonzero `transaction_key` with type
TRANSFER, `SUM(signed_amount) = 0` and exactly two published ledger rows exist.
Zero-value transactions remain in the transaction fact but have zero expected
ledger rows.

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
The detailed entries in sections 10.2-10.6 are retained as historical design
summaries. The complete, implementation-authoritative physical dictionary is
section 11; it resolves omissions and supersedes any conflicting earlier
conceptual definition. In particular, it standardizes `run_status`, raw
occurrence identity, fixed run-scoped staging, natural-key nullability for
unknown members, and the index/FK contracts.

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

### 10.2 Historical Summary (Superseded by Section 11)

#### `transaction_warehouse.raw.source_record`

Columns: `raw_record_id UUID PK`, `run_id UUID NOT NULL FK pipeline_run`,
`source_id VARCHAR(50) NOT NULL`, `source_system VARCHAR(50) NOT NULL`,
`source_entity_type VARCHAR(50) NOT NULL`,
`source_identifier_type VARCHAR(50) NOT NULL`,
`source_identifier_mapping_version VARCHAR(20) NOT NULL`,
`source_record_key UUID NULL`, `source_record_key_original TEXT NULL`,
`source_revision BIGINT NULL`,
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
There is one classification per physical raw occurrence. Occurrence-level
classification has no business-key/revision uniqueness constraint; canonical
revision uniqueness belongs to `working_canonical_transaction` as specified
in section 11.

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

### 10.3 Historical Summary (Superseded by Section 11)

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

### 10.4 Historical Summary (Superseded by Section 11)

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

### 10.5 Historical Summary (Superseded by Section 11)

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

### 10.6 Intermediate Model Summary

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

## 11. Approved Physical Dictionary Completion

This section completes the physical design for `ops`, `raw`, `staging`, and
`warehouse`. The exact `ops` column definitions are in
`control-table-design.md` section 11 and are summarized here by the dependency
order. PostgreSQL `TIMESTAMPTZ` values are UTC. `CURRENT_TIMESTAMP` means the
start time of the current transaction, not commit time. Unless a column is
explicitly marked NULL, it is NOT NULL; defaults are stated inline. No
extension is required by this dictionary.

### 11.1 Operational Tables

The 14 operational tables are:
`ops.pipeline_run`, `ops.pipeline_watermark`, `ops.source_file`,
`ops.reconciliation_result`, `ops.quarantine_record`, `ops.alert_record`,
`ops.lineage_record`, `ops.concurrency_lock`, `ops.batch_checkpoint`,
`ops.retry_attempt`, `ops.unresolved_dimension_references`,
`ops.publication_attempt`, `ops.committed_publication_evidence`, and
`ops.publication_failure`.

All columns, defaults, named keys/checks, indexes, and `ON DELETE` actions for
these relations are specified in `control-table-design.md` section 11. The
run-state column is `run_status`. All operational `created_at` columns default
to `CURRENT_TIMESTAMP` unless an entry specifies otherwise. The
`unresolved_dimension_references.transaction_key` FK is deferred until
`warehouse.fact_transactions` exists; its exact name and action are specified
in the control-table design.

### 11.2 Raw Occurrences

#### `raw.source_record`

Columns: `raw_record_id UUID NOT NULL`, `run_id UUID NOT NULL`,
`source_id VARCHAR(50) NOT NULL`, `source_system VARCHAR(50) NOT NULL`,
`source_entity_type VARCHAR(50) NOT NULL`,
`source_identifier_type VARCHAR(50) NOT NULL`,
`source_identifier_mapping_version VARCHAR(20) NOT NULL`,
`source_record_key UUID NULL`, `source_record_key_original TEXT NULL`,
`source_revision BIGINT NULL`,
`source_update_timestamp TIMESTAMPTZ NULL`,
`source_event_timestamp TIMESTAMPTZ NULL`, `schema_version VARCHAR(30) NOT NULL`,
`payload_hash CHAR(64) NOT NULL`, `raw_payload JSONB NULL`,
`landing_location VARCHAR(1000) NULL`, `source_location VARCHAR(1000) NULL`,
`source_row_number BIGINT NULL`,
`extracted_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`,
`created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`.

PK `pk_raw_source_record(raw_record_id)`;
unique `uq_raw_source_record_run_record(run_id, raw_record_id)` to support
run-qualified composite references;
unique occurrence keys `uq_raw_source_record_run_location_row(run_id,
source_location, source_row_number)` and
`uq_raw_source_record_occurrence(run_id, source_system, source_entity_type,
source_record_key, source_revision, source_location, source_row_number)`;
check `ck_raw_source_record_location_row_pair` requires source location and row
number to be both NULL or both non-NULL; check
`ck_raw_source_record_key_original` requires original identifier text whenever
the canonical source key is present; check
`ck_raw_source_record_identifier_mapping` permits `native-v1` only with
identifier type `uuid` and `uuid5-v1` only with a non-UUID identifier type;
composite FK
`fk_raw_source_record_run_source(run_id, source_id)` to
`ops.pipeline_run(run_id, source_id) ON DELETE RESTRICT`.

Indexes: `ix_raw_source_record_run(run_id)`;
`ix_raw_source_record_source_revision(source_system, source_record_key,
source_revision)`; `ix_raw_source_record_payload_hash(payload_hash)`;
`ix_raw_source_record_extracted_at(extracted_at)`.
There is deliberately no unique constraint on the source business key and
revision alone. Distinct file rows, repeated records, stale/superseded
revisions, and conflicting payloads remain separate raw occurrences. The
canonical UUID and revision may be NULL for an occurrence whose identifier or
revision is absent or invalid; `raw_record_id` still identifies that physical
occurrence, and the original identifier text is retained when present.

### 11.3 Fixed Run-Scoped Staging

All working tables have a composite key beginning with `run_id`. Their
run-qualified foreign keys use `ON DELETE CASCADE` only for terminal working
data cleanup. Raw, operational audit, lineage, reconciliation, and published
rows are not removed by these cascades.

#### `staging.working_source_record`

Columns: `run_id UUID NOT NULL`, `raw_record_id UUID NOT NULL`,
`source_system VARCHAR(50) NOT NULL`, `source_entity_type VARCHAR(50) NOT NULL`,
`source_identifier_type VARCHAR(50) NOT NULL`,
`source_identifier_mapping_version VARCHAR(20) NOT NULL`,
`source_record_key UUID NULL`,
`source_record_key_original TEXT NULL`, `source_revision BIGINT NULL`,
`payload_hash CHAR(64) NOT NULL`,
`classification VARCHAR(30) NOT NULL`,
`created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`.

PK `pk_staging_working_source_record(run_id, raw_record_id)`;
FK `fk_staging_working_source_run(run_id) -> ops.pipeline_run(run_id)
ON DELETE CASCADE`;
FK `fk_staging_working_source_raw(run_id, raw_record_id) ->
raw.source_record(run_id, raw_record_id) ON DELETE CASCADE`;
index `ix_staging_working_source_revision(run_id, source_system,
source_record_key, source_revision)`;
check `ck_staging_working_source_classification` uses `selected`, `new`,
`newer_revision`, `identical_revision`, `stale_revision`,
`superseded_revision`, `conflicting_payload`, `rejected`, or `duplicate`.
Check `ck_staging_working_source_identifier_mapping` permits `native-v1` only
with identifier type `uuid` and `uuid5-v1` only with a non-UUID identifier
type.
Check `ck_staging_working_source_original_identifier` requires original
identifier text whenever the canonical source key is present.
This is one classification row per raw occurrence; it does not enforce
canonical revision uniqueness. `selected` is the single occurrence admitted
for a non-conflicting source key/revision; additional occurrences with the
same canonical payload hash are `duplicate`. Older known revisions are
`stale_revision` or
`superseded_revision` according to whether they predate the run or are replaced
within it, conflicting payloads are not selected, and invalid rows are
`rejected`. A deterministic ordering by source location, source row number, and
raw occurrence UUID chooses among identical repeats. Canonical uniqueness
remains enforced only by
`uq_staging_working_canonical_revision`.
Copied source identity fields and `payload_hash` must equal the referenced raw
occurrence; the composite raw FK guarantees run ownership, and the loader
validates the copied fields before classification.

#### `staging.working_canonical_transaction`

Columns: `run_id UUID NOT NULL`, `canonical_transaction_id UUID NOT NULL`,
`raw_record_id UUID NOT NULL`, `source_system VARCHAR(50) NOT NULL`,
`source_transaction_id UUID NOT NULL`, `source_revision BIGINT NOT NULL`,
`source_update_timestamp TIMESTAMPTZ NULL`,
`source_event_timestamp TIMESTAMPTZ NOT NULL`, `domain VARCHAR(30) NOT NULL`,
`transaction_type VARCHAR(50) NOT NULL`, `amount NUMERIC(38,6) NOT NULL`,
`currency_code CHAR(3) NOT NULL`, `source_sign SMALLINT NOT NULL`,
`payload_hash CHAR(64) NOT NULL`, `classification VARCHAR(30) NOT NULL`,
`domain_extension JSONB NULL`,
`created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`.

PK `pk_staging_working_canonical_transaction(run_id,
canonical_transaction_id)`;
FK `fk_staging_working_canonical_run(run_id) -> ops.pipeline_run(run_id)
ON DELETE CASCADE`;
FK `fk_staging_working_canonical_source(run_id, raw_record_id) ->
staging.working_source_record(run_id, raw_record_id) ON DELETE CASCADE`;
index `ix_staging_working_canonical_raw(run_id, raw_record_id)`;
unique `uq_staging_working_canonical_revision(run_id, source_system,
source_transaction_id, source_revision)`; check
`ck_staging_working_canonical_sign` requires `source_sign IN (-1, 1)`; check
`ck_staging_working_canonical_classification` allows only `selected`, `new`,
`newer_revision`, and `identical_revision`. This table retains unique
`(run_id, source_system, source_transaction_id, source_revision)` canonical
revision keys; duplicate physical occurrences remain represented in
`working_source_record` and raw.

#### Other approved working tables

`staging.working_dimension_candidate` columns:
`run_id UUID NOT NULL`, `dimension_candidate_id UUID NOT NULL`,
`raw_record_id UUID NOT NULL`, `dimension_type VARCHAR(50) NOT NULL`,
`source_system VARCHAR(50) NOT NULL`,
`dimension_business_key VARCHAR(255) NOT NULL`,
`source_revision BIGINT NULL`, `source_update_timestamp TIMESTAMPTZ NULL`,
`effective_start_at TIMESTAMPTZ NULL`, `effective_end_at TIMESTAMPTZ NULL`,
`is_current BOOLEAN NULL`, `attribute_payload JSONB NOT NULL`,
`payload_hash CHAR(64) NOT NULL`,
`created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`.
PK `pk_staging_working_dimension_candidate(run_id, dimension_candidate_id)`;
FK `fk_staging_working_dimension_run(run_id) -> ops.pipeline_run(run_id)
ON DELETE CASCADE`;
FK `fk_staging_working_dimension_raw(run_id, raw_record_id)` to
`staging.working_source_record(run_id, raw_record_id) ON DELETE CASCADE`;
check `ck_staging_working_dimension_window` requires
`effective_end_at IS NULL OR (effective_start_at IS NOT NULL AND
effective_end_at > effective_start_at)`; index
`ix_staging_working_dimension_key(run_id, dimension_type, source_system,
dimension_business_key)`; index
`ix_staging_working_dimension_raw(run_id, raw_record_id)`.

`staging.working_fact_transaction` columns:
`run_id UUID NOT NULL`, `working_transaction_id UUID NOT NULL`,
`canonical_transaction_id UUID NOT NULL`, `source_system VARCHAR(50) NOT NULL`,
`domain VARCHAR(30) NOT NULL`, `source_transaction_id UUID NOT NULL`,
`source_revision BIGINT NOT NULL`, `transaction_type VARCHAR(50) NOT NULL`,
`transaction_timestamp TIMESTAMPTZ NOT NULL`, `currency_code CHAR(3) NOT NULL`,
`transaction_amount NUMERIC(38,6) NOT NULL`, `source_sign SMALLINT NOT NULL`,
`account_natural_key UUID NULL`, `destination_account_natural_key UUID NULL`,
`created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`.
PK `pk_staging_working_fact_transaction(run_id, working_transaction_id)`;
FK `fk_staging_working_fact_run(run_id) -> ops.pipeline_run(run_id)
ON DELETE CASCADE`;
FK `fk_staging_working_fact_canonical(run_id, canonical_transaction_id)` to
`staging.working_canonical_transaction(run_id, canonical_transaction_id)
ON DELETE CASCADE`; unique `uq_staging_working_fact_candidate(run_id,
source_system, domain, source_transaction_id, source_revision)`; check
`ck_staging_working_fact_sign` requires `source_sign IN (-1, 1)`;
index `ix_staging_working_fact_canonical(run_id, canonical_transaction_id)`.

`staging.working_fact_finance_ledger` columns:
`run_id UUID NOT NULL`, `working_ledger_id UUID NOT NULL`,
`working_transaction_id UUID NOT NULL`, `ledger_effect_id UUID NOT NULL`,
`source_transaction_id UUID NOT NULL`, `source_revision BIGINT NOT NULL`,
`source_account_natural_key UUID NOT NULL`, `ledger_effect VARCHAR(20) NOT NULL`,
`signed_amount NUMERIC(38,6) NOT NULL`, `currency_code CHAR(3) NOT NULL`,
`effect_timestamp TIMESTAMPTZ NOT NULL`,
`created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`.
PK `pk_staging_working_fact_finance_ledger(run_id, working_ledger_id)`;
FK `fk_staging_working_ledger_run(run_id) -> ops.pipeline_run(run_id)
ON DELETE CASCADE`;
FK `fk_staging_working_ledger_transaction(run_id, working_transaction_id)` to
`staging.working_fact_transaction(run_id, working_transaction_id)
ON DELETE CASCADE`;
unique `uq_staging_working_ledger_effect(run_id, ledger_effect_id)`; check
`ck_staging_working_ledger_sign` requires DEBIT with a negative signed amount
or CREDIT with a positive signed amount; index
`ix_staging_working_ledger_transaction(run_id, working_transaction_id)`.

`staging.working_reconciliation` columns:
`working_reconciliation_id UUID NOT NULL`, `run_id UUID NOT NULL`,
`source_id VARCHAR(50) NOT NULL`, `reconciliation_scope VARCHAR(100) NOT NULL`,
`source_record_key UUID NULL`, `domain VARCHAR(30) NULL`,
`source_revision BIGINT NULL`, `target_revision BIGINT NULL`,
`currency_code CHAR(3) NULL`, `extracted_count BIGINT NOT NULL DEFAULT 0`,
`landed_count BIGINT NOT NULL DEFAULT 0`, `accepted_count BIGINT NOT NULL DEFAULT 0`,
`rejected_count BIGINT NOT NULL DEFAULT 0`, `duplicate_count BIGINT NOT NULL DEFAULT 0`,
`stale_count BIGINT NOT NULL DEFAULT 0`, `superseded_count BIGINT NOT NULL DEFAULT 0`,
`conflicting_payload_count BIGINT NOT NULL DEFAULT 0`,
`inserted_count BIGINT NOT NULL DEFAULT 0`, `updated_count BIGINT NOT NULL DEFAULT 0`,
`unchanged_count BIGINT NOT NULL DEFAULT 0`,
`target_transaction_count BIGINT NOT NULL DEFAULT 0`,
`target_ledger_effect_count BIGINT NOT NULL DEFAULT 0`,
`source_amount NUMERIC(38,6) NULL`, `target_amount NUMERIC(38,6) NULL`,
`difference_amount NUMERIC(38,6) NULL`,
`tolerance_amount NUMERIC(38,6) NULL`, `status VARCHAR(20) NOT NULL`,
`reason VARCHAR(1000) NULL`,
`created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`.
It omits only the `published` column from `ops.reconciliation_result`.
PK `pk_staging_working_reconciliation(run_id,
working_reconciliation_id)`; partial unique index
`uq_staging_working_reconciliation_aggregate(run_id, source_id,
reconciliation_scope, domain, currency_code, source_revision, target_revision)
NULLS NOT DISTINCT WHERE source_record_key IS NULL`; partial unique index
`uq_staging_working_reconciliation_record(run_id, source_id,
reconciliation_scope, domain, source_record_key, source_revision,
target_revision, currency_code) NULLS NOT DISTINCT WHERE source_record_key IS
NOT NULL`; composite FK
`fk_staging_working_reconciliation_run_source(run_id, source_id)` to
`ops.pipeline_run(run_id, source_id) ON DELETE CASCADE`;
check `ck_staging_working_reconciliation_amounts` requires either all four
amount/tolerance fields to be NULL, or all four to be NOT NULL with a non-NULL
currency, `difference_amount = source_amount - target_amount`, and
`tolerance_amount >= 0`; check `ck_staging_working_reconciliation_status`
allows `warning`, `failed`,
`passed`; check `ck_staging_working_reconciliation_counts_nonnegative`
requires all count columns to be nonnegative; index
`ix_staging_working_reconciliation_status(run_id, status)`.

### 11.4 Dimensions and Published Facts

Surrogate keys are `BIGINT GENERATED BY DEFAULT AS IDENTITY (START WITH 1)`.
The unknown row uses explicit key `-1`; normal identity generation starts at
1. For all dimensions, `is_unknown BOOLEAN NOT NULL`, `created_at TIMESTAMPTZ
NOT NULL DEFAULT CURRENT_TIMESTAMP`, and a named check requires key `-1` iff
`is_unknown = TRUE`. Natural-key columns are nullable only to represent the
unknown row, which has no ordinary natural-key value. Normal rows require their
scoped source and natural keys. Natural-key unique indexes exclude unknown rows.

`warehouse.dim_customer`:
`customer_key BIGINT PK`, `source_system VARCHAR(50) NULL`,
`customer_natural_key UUID NULL`, `customer_status VARCHAR(30) NULL`,
`customer_segment VARCHAR(50) NULL`, `effective_start_at TIMESTAMPTZ NULL`,
`effective_end_at TIMESTAMPTZ NULL`, `is_current BOOLEAN NOT NULL`,
`source_revision BIGINT NULL`, `source_update_timestamp TIMESTAMPTZ NULL`,
`payload_hash CHAR(64) NULL`, `is_unknown BOOLEAN NOT NULL`, `created_at`.
PK `pk_warehouse_dim_customer(customer_key)`; check
`ck_warehouse_dim_customer_surrogate` requires `(customer_key = -1 AND
is_unknown)` or `(customer_key > 0 AND NOT is_unknown)`; check
`ck_warehouse_dim_customer_identity` requires source, natural, effective-start,
source-update, and hash values for ordinary rows and NULL source, natural,
effective, and hash values plus `is_current = FALSE` for the unknown row; check
`ck_warehouse_dim_customer_effective_window` requires an absent end or
`effective_end_at > effective_start_at`. Unique partial indexes:
`uq_warehouse_dim_customer_version(source_system, customer_natural_key,
effective_start_at) WHERE NOT is_unknown`;
`uq_warehouse_dim_customer_current(source_system, customer_natural_key)
WHERE NOT is_unknown AND is_current`. Lookup index:
`ix_warehouse_dim_customer_natural(source_system, customer_natural_key)`.

`warehouse.dim_account`:
`account_key BIGINT PK`, `source_system VARCHAR(50) NULL`,
`account_natural_key UUID NULL`, `customer_key BIGINT NOT NULL DEFAULT -1`,
`account_type VARCHAR(50) NULL`, `account_status VARCHAR(30) NULL`,
`effective_start_at TIMESTAMPTZ NULL`, `effective_end_at TIMESTAMPTZ NULL`,
`is_current BOOLEAN NOT NULL`, `source_revision BIGINT NULL`,
`source_update_timestamp TIMESTAMPTZ NULL`, `payload_hash CHAR(64) NULL`,
`is_unknown BOOLEAN NOT NULL`, `created_at`.
PK `pk_warehouse_dim_account(account_key)`; FK
`fk_warehouse_dim_account_customer(customer_key) ->
warehouse.dim_customer(customer_key) ON DELETE RESTRICT`; checks
`ck_warehouse_dim_account_surrogate`,
`ck_warehouse_dim_account_identity`, and
`ck_warehouse_dim_account_effective_window` match the customer checks.
Unique partial indexes:
`uq_warehouse_dim_account_version(source_system, account_natural_key,
effective_start_at) WHERE NOT is_unknown`;
`uq_warehouse_dim_account_current(source_system, account_natural_key)
WHERE NOT is_unknown AND is_current`. Index
`ix_warehouse_dim_account_customer(customer_key)`.

`warehouse.dim_transaction_type`:
`transaction_type_key BIGINT PK`, `source_system VARCHAR(50) NULL`,
`transaction_type_code VARCHAR(30) NULL`,
`is_revenue_candidate BOOLEAN NOT NULL DEFAULT FALSE`,
`is_unknown BOOLEAN NOT NULL`, `created_at`.
PK `pk_warehouse_dim_transaction_type(transaction_type_key)`; check
`ck_warehouse_dim_transaction_type_surrogate` requires key `-1` iff unknown;
check `ck_warehouse_dim_transaction_type_identity` requires NULL source/code
for unknown and non-NULL source/code for ordinary rows. Unique partial index
`uq_warehouse_dim_transaction_type_natural(source_system,
transaction_type_code) WHERE NOT is_unknown`.

`warehouse.dim_currency`:
`currency_key BIGINT PK`, `source_system VARCHAR(50) NULL`,
`currency_code CHAR(3) NULL`, `decimal_places SMALLINT NULL`,
`is_unknown BOOLEAN NOT NULL`, `created_at`.
PK `pk_warehouse_dim_currency(currency_key)`; check
`ck_warehouse_dim_currency_surrogate` requires key `-1` iff unknown; check
`ck_warehouse_dim_currency_identity` requires NULL source/code/decimal places
for unknown and non-NULL values for ordinary rows. Unique partial index
`uq_warehouse_dim_currency_natural(source_system, currency_code)
WHERE NOT is_unknown`.

`warehouse.dim_date`:
`date_key BIGINT PK`, `calendar_date DATE NULL`,
`source_system VARCHAR(50) NOT NULL DEFAULT 'COMMON'`,
`year SMALLINT NULL`, `month SMALLINT NULL`, `day SMALLINT NULL`,
`is_unknown BOOLEAN NOT NULL`, `created_at`.
PK `pk_warehouse_dim_date(date_key)`; check
`ck_warehouse_dim_date_surrogate` requires key `-1` iff unknown; check
`ck_warehouse_dim_date_identity` requires date/year/month/day for ordinary rows
and no calendar date or date parts for unknown. Unique partial index
`uq_warehouse_dim_date_natural(source_system, calendar_date)
WHERE NOT is_unknown`.

For Type 2 dimensions, the `*_version` index prevents duplicate effective
start rows and `*_current` prevents more than one current row per natural key.
Non-overlapping historical intervals are enforced within publication and
rematch transactions; no exclusion extension is introduced.

`warehouse.fact_transactions` columns:
`transaction_key BIGINT GENERATED BY DEFAULT AS IDENTITY (START WITH 1)`,
`source_system VARCHAR(50) NOT NULL`, `source_transaction_id UUID NOT NULL`,
`source_revision BIGINT NOT NULL`, `domain VARCHAR(30) NOT NULL`,
`transaction_type VARCHAR(50) NOT NULL`,
`transaction_timestamp TIMESTAMPTZ NOT NULL`, `currency_code CHAR(3) NOT NULL`,
`transaction_amount NUMERIC(38,6) NOT NULL`, `source_sign SMALLINT NOT NULL`,
`account_key BIGINT NOT NULL DEFAULT -1`,
`destination_account_key BIGINT NULL DEFAULT -1`,
`transaction_type_key BIGINT NOT NULL DEFAULT -1`,
`currency_key BIGINT NOT NULL DEFAULT -1`, `date_key BIGINT NOT NULL DEFAULT -1`,
`run_id UUID NOT NULL`, `raw_record_id UUID NOT NULL`,
`published_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`.
PK `pk_warehouse_fact_transactions(transaction_key)`; unique
`uq_warehouse_fact_transactions_business(source_system, domain,
source_transaction_id)` and `uq_warehouse_fact_transactions_run_key(run_id,
transaction_key)` for run-qualified foreign keys; check
`ck_warehouse_fact_transactions_domain` allows `FINANCE`, `RETAIL`, or
`TELECOM`; check `ck_warehouse_fact_transactions_source_sign` requires
`source_sign IN (-1, 1)`. FKs
`fk_warehouse_fact_transactions_account(account_key) ->
warehouse.dim_account(account_key)`,
`fk_warehouse_fact_transactions_destination(destination_account_key) ->
warehouse.dim_account(account_key)`,
`fk_warehouse_fact_transactions_type(transaction_type_key) ->
warehouse.dim_transaction_type(transaction_type_key)`,
`fk_warehouse_fact_transactions_currency(currency_key) ->
warehouse.dim_currency(currency_key)`,
`fk_warehouse_fact_transactions_date(date_key) ->
warehouse.dim_date(date_key)` all use `ON DELETE RESTRICT`;
`fk_warehouse_fact_transactions_run(run_id) -> ops.pipeline_run(run_id)
ON DELETE RESTRICT`; composite FK
`fk_warehouse_fact_transactions_raw(run_id, raw_record_id)` references
`raw.source_record(run_id, raw_record_id) ON DELETE RESTRICT`.
Indexes: `ix_warehouse_fact_transactions_event(transaction_timestamp)`;
`ix_warehouse_fact_transactions_account_event(account_key,
transaction_timestamp)`;
`ix_warehouse_fact_transactions_destination_event(destination_account_key,
transaction_timestamp)`;
`ix_warehouse_fact_transactions_type(transaction_type_key)`;
`ix_warehouse_fact_transactions_currency(currency_key)`;
`ix_warehouse_fact_transactions_date(date_key)`;
`ix_warehouse_fact_transactions_run(run_id)`;
`ix_warehouse_fact_transactions_raw(raw_record_id)`.
Zero-value source transactions remain in `fact_transactions` with
`transaction_amount = 0`; `source_sign` still records semantic direction.
The loader explicitly writes NULL to `destination_account_key` for a
non-transfer. `-1` is the unknown-member key when a transfer destination is
present but unresolved; it does not change transfer or revenue semantics.

`warehouse.fact_finance_ledger` columns:
`ledger_key BIGINT GENERATED BY DEFAULT AS IDENTITY (START WITH 1)`,
`ledger_effect_id UUID NOT NULL`, `transaction_key BIGINT NOT NULL`,
`source_transaction_id UUID NOT NULL`, `source_account_natural_key UUID NOT NULL`,
`account_key BIGINT NOT NULL DEFAULT -1`, `ledger_effect VARCHAR(20) NOT NULL`,
`signed_amount NUMERIC(38,6) NOT NULL`, `currency_code CHAR(3) NOT NULL`,
`effect_timestamp TIMESTAMPTZ NOT NULL`, `source_revision BIGINT NOT NULL`,
`run_id UUID NOT NULL`,
`published_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP`.
PK `pk_warehouse_fact_finance_ledger(ledger_key)`; unique
`uq_warehouse_fact_finance_ledger_effect_id(ledger_effect_id)` and
`uq_warehouse_fact_finance_ledger_transaction_effect(transaction_key,
ledger_effect, source_account_natural_key)`; check
`ck_warehouse_fact_finance_ledger_sign` requires DEBIT with a negative signed
amount or CREDIT with a positive signed amount. Composite FK
`fk_warehouse_fact_finance_ledger_transaction_run(run_id, transaction_key) ->
warehouse.fact_transactions(run_id, transaction_key) ON DELETE RESTRICT`;
FK `fk_warehouse_fact_finance_ledger_account(account_key) ->
warehouse.dim_account(account_key) ON DELETE RESTRICT`.
Indexes: `ix_warehouse_fact_finance_ledger_account_effect(account_key,
effect_timestamp)` and `ix_warehouse_fact_finance_ledger_run(run_id)`.

Only nonzero Finance transactions produce ledger effects. A zero-value
transaction has zero expected ledger rows and cannot generate a missing-ledger
alert. For a nonzero transfer, balance and exactly-two-ledger-row invariants
are checked in the publication transaction; they are not row-local CHECK
constraints. Stable `ledger_effect_id` identity excludes rematchable
surrogate keys.

### 11.5 Dependency Order and Deferred Foreign Keys

Creation order is: `ops.pipeline_run`; remaining run-only operational tables;
`raw.source_record`; raw-dependent quarantine/lineage and staging tables;
dimensions in customer, account, transaction type, currency, date order;
`warehouse.fact_transactions`; then `warehouse.fact_finance_ledger`.
`ops.publication_attempt` follows reconciliation results, and committed
evidence/failure follow attempts.

The only deferred FK in this baseline is
`fk_ops_unresolved_dimension_references_run_transaction`:
`ops.unresolved_dimension_references(run_id, transaction_key) ->
warehouse.fact_transactions(run_id, transaction_key) ON DELETE RESTRICT`,
added after the fact table exists. Dimension references in the published fact
and the ledger-to-fact/account references are created after their target
tables; no placeholder relations or untracked FK omissions are part of the
design.

### 11.6 Inferred Physical Decisions and Justification

| Inference | Justification and behavior boundary |
|---|---|
| `run_status` is canonical; `dbt_failed` is included in its check. | The later physical inventory names `run_status`; the approved run transition table includes `dbt_failed`. No transition behavior is changed. |
| Run counters are BIGINT with zero defaults; `trigger_reference` is VARCHAR(100). | Counts and schedule/on-demand request identity are explicit minimum run metadata; the request ID format remains unconstrained. |
| Watermark and publication evidence retain `source_revision` separately from cursor tuples. | The design explicitly separates revision precedence from `(timestamp, UUID)` extraction boundaries; evidence also captures the revision and cursor upper boundary. |
| Reconciliation uses nullable currency and amount fields with paired scope-specific unique indexes. | Count-only results may omit currency and all amount/tolerance fields. Monetary results require one currency, all four amount/tolerance values, exact source-minus-target difference, and nonnegative tolerance. `NULLS NOT DISTINCT` indexes distinguish aggregate rows from record rows and include source/target revisions without null uniqueness gaps. |
| Lineage polymorphic target identifiers use VARCHAR(255) and target row versions VARCHAR(100). | One audit relation traces UUID, BIGINT, and effective-dated target identities without a polymorphic FK. Uniqueness includes target version; ledger lineage uses the stable `ledger_effect_id` as target key. |
| `backend_pid INTEGER` records the PostgreSQL backend; active uniqueness is one row per source. | The session advisory lock is authoritative. After acquiring it, a recovery owner releases stale `acquired` metadata rows before inserting a new active row; PID or timeout alone never proves lock loss. |
| Working candidates use a typed business key plus JSONB dimension attributes. | The approved model allows domain-specific extension payloads while keeping run identity, source identity, revisions, and effective dates explicit. |
| Unknown dimension natural/source keys may be NULL; their surrogate key is `-1`. | This directly implements the approved unknown-member rule that the row has no ordinary natural-key value. Checks keep unknown and ordinary rows distinct. |
| Account/customer natural keys are UUID and the date natural key is `(source_system, calendar_date)`. | The later physical inventory explicitly defines UUID account/customer keys and a common date source; this supersedes earlier generic VARCHAR/domain-scope summaries. |
| Finance source UUIDs remain native; non-UUID domain identifiers use the shared UUIDv5 mapping contract in section 11.7. | The approved shared physical schema uses UUID keys. A stable namespace, versioned unambiguous canonical input, original source identifier, and collision handling preserve cross-domain determinism without changing Finance IDs. |
| SCD Type 2 non-overlap is transaction-enforced; no extension is installed. | The approved design allows publication/rematch validation when exclusion support is unavailable; the initial project does not need `btree_gist`. |
| `committed_at` is sampled with `clock_timestamp()` immediately before commit. | This is a near-commit time only. Recovery establishes success by validating immutable committed evidence and its matching run, attempt, reconciliation, and watermark; timestamp presence alone is not proof. |

Zero-value source transactions remain in `warehouse.fact_transactions` and
produce no ledger rows; strict nonzero ledger sign checks remain unchanged.
`staging.working_source_record` stores one classification per raw occurrence.
Canonical revision uniqueness remains on
`staging.working_canonical_transaction`; no new relation is required.

### 11.7 Shared Source Identifier Contract

Finance UUID identifiers remain native and are not re-hashed. For non-UUID
Retail and Telecom identifiers, derive the shared UUID key with UUID version 5
using this fixed namespace:
`21f21fc4-4e16-5eea-b98a-12f5e716e811`.

The UUIDv5 name is UTF-8 encoded using this exact format:

`uuid5-v1|<byte-length>:<domain>|<byte-length>:<source_system>|<byte-length>:<entity_type>|<byte-length>:<identifier_type>|<byte-length>:<canonical_identifier>`

Lengths count UTF-8 bytes after type-specific normalization; literal separators
are not included in component lengths. Domain is the canonical uppercase
domain code. Source-system and entity-type values are stable configured
identifiers, not display names, normalized to NFC while preserving case.
Identifier type is a stable lowercase ASCII token. UUID identifiers use
lowercase hyphenated form; integer identifiers use invariant base-10 form;
string identifiers preserve exact Unicode code points, case, and whitespace
without Unicode normalization. Composite identifiers serialize declared
fields in fixed order, normalizing each by its declared type and applying the
same length-prefix rule. Other identifier types require an explicit serializer
before onboarding.

Persist `source_entity_type VARCHAR(50)`, `source_identifier_type VARCHAR(50)`,
`source_identifier_mapping_version VARCHAR(20)`, and the original source
identifier as `TEXT` alongside the canonical UUID in raw and lineage records.
Finance uses `native-v1`; future non-UUID mappings use `uuid5-v1`. The source
identifier's original text is not normalized or overwritten.
`source_record_key` is the UUID key; `source_record_key_original` is the
troubleshooting value. An absent or invalid source key may have a NULL
canonical key in raw occurrence data and is classified/rejected there;
accepted canonical transactions still require a valid UUID key.

Retries with the same components and mapping version must reproduce the same
UUID. Before
canonical acceptance, compare the full canonical input for an existing UUID.
If the UUID exists with different input components, quarantine the occurrence
with rule ID `DQ-018` and emit an `ops.alert_record` `DATA_INTEGRITY` alert;
never overwrite or merge it. Raw occurrences remain distinct regardless of
mapped UUID equality.
