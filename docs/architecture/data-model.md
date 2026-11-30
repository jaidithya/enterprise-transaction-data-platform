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

- source/destination account fields in a narrow extension;
- or two ledger-effect rows if the source contract establishes a one-source-key,
  two-ledger-effect fact grain.

That grain must be fixed before Finance implementation and must not count the
same transfer twice in amount and revenue metrics.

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

### 4.1 SCD Rematch Rules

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
| `is_published` | `BOOLEAN` | NOT NULL | `FALSE` | publication gate |
| `published_at` | `TIMESTAMPTZ` | NULL | none | publication timestamp |

Unique: `(source_system, domain, source_transaction_id)`.

#### `warehouse.fact_finance_ledger`

One row per account-level ledger effect. A transfer creates exactly two balanced
rows with the same `source_transaction_id` and opposing `signed_amount`.

| Column | PostgreSQL type | Null | Default | Key |
|---|---|---|---|---|
| `ledger_key` | `BIGINT` | NOT NULL | none | Surrogate primary key |
| `transaction_key` | `BIGINT` | NOT NULL | none | Foreign key to fact_transactions |
| `source_transaction_id` | `UUID` | NOT NULL | none | Lineage business key |
| `account_key` | `BIGINT` | NOT NULL | `-1` | Foreign key to dim_account |
| `ledger_effect` | `VARCHAR(20)` | NOT NULL | none | DEBIT or CREDIT |
| `signed_amount` | `NUMERIC(38,6)` | NOT NULL | none | Debit negative/Credit positive |
| `currency_code` | `CHAR(3)` | NOT NULL | none | currency |
| `effect_timestamp` | `TIMESTAMPTZ` | NOT NULL | none | ledger event time |
| `source_revision` | `BIGINT` | NOT NULL | none | precedence |
| `run_id` | `UUID` | NOT NULL | none | ops run foreign key |
| `is_published` | `BOOLEAN` | NOT NULL | `FALSE` | publication gate |
| `published_at` | `TIMESTAMPTZ` | NULL | none | publication timestamp |

Unique: `(transaction_key, account_key, ledger_effect, signed_amount)`.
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
