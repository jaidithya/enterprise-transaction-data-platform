# Low-Level Technical Design

## 1. Runtime Components

The ingestion package will use a small set of reusable abstractions:

```text
Runner
  -> Source configuration
  -> Connector
  -> Raw/contract loader
  -> Idempotent target loader
  -> Reconciliation
  -> Audit/watermark service
```

The design will keep infrastructure adapters separate from domain business
rules. Connectors return extracted records and source metadata; the runner owns
transaction boundaries and control state.

## 2. Connector Interface

All connectors implement a common contract conceptually:

- `discover(boundary, configuration)`;
- `extract(boundary, batch_size)`;
- iterator or page yielding a record envelope;
- `get_schema_version()` or schema fingerprint;
- `close()`.

Record envelopes contain:

- source identifier;
- source record key;
- source revision/update timestamp;
- currency;
- source payload;
- source location, file name/page, or query offset;
- schema version.

### 2.1 Relational Connector

The relational connector uses parameterized SQL and ordered extraction on:

`source_update_timestamp ASC, source_record_key ASC`

The initial boundary is a tuple of timestamp and tie-break key. The timestamp
boundary prevents timestamp-only duplicate or missed-row behavior.

### 2.2 CSV Connector

The CSV connector identifies files using partner, business date, and file
identifier. It validates headers before row processing and preserves raw file
and row number in lineage.

### 2.3 REST/JSON Connectors

REST extraction uses configured paging and a source-supported timestamp or
sequence cursor. JSON parsing is reusable and supports either a JSON array or
one of the configured record containers. A payload page is committed or replayed
as a unit according to the run state.

## 3. Canonical Transaction Contract

The canonical contract contains:

- `source_system`;
- `source_record_key`;
- `source_revision`;
- `source_update_timestamp`;
- `source_event_timestamp`;
- `domain`;
- `transaction_type`;
- `amount` as decimal;
- `currency_code`;
- `source_sign`;
- `source_payload_hash`;
- `run_id`;
- `schema_version`;
- `domain_extension` as structured, validated fields.

No canonical field shall infer revenue. Revenue or net metric classification is
a dbt/reporting rule with explicit finance semantics.

## 4. Full and Incremental Processing

### 4.1 Full Load

A full load requires an explicit approved range or complete-source confirmation.
It processes data in batches and does not advance the normal incremental
watermark unless configuration explicitly converts the run into a controlled
baseline load.

### 4.2 Incremental Load

The run boundary uses:

- lower timestamp/key;
- upper timestamp/key observed at extraction start;
- overlap window;
- source update timestamp;
- deterministic source key tie-breaker.

An overlap causes possible reprocessing but records are idempotent. A watermark
tuple advances only after target load, dbt transformation, reconciliation, and
audit completion succeed.

#### 4.2.1 Extraction Boundaries

The standard lower boundary uses an exclusive tuple comparison:

`(updated_at, transaction_id) > (lower_updated_at, lower_transaction_id)`

The consistent upper boundary is captured once at run start:

`(updated_at, transaction_id) <= (upper_updated_at, upper_transaction_id)`

For overlap extraction, the lower timestamp is inclusive:

`updated_at >= lower_watermark_timestamp - overlap_interval`

The lower UUID does not suppress exact-timestamp rows on overlap. It is not
applied unless the overlap boundary is represented as a tuple and the source
query explicitly uses tuple ordering. The normal incremental run continues to
use exclusive tuple boundaries; overlap mode deliberately reprocesses an earlier
time range and relies on revision/idempotency checks.

Boundary assumptions:

- `updated_at` is a source transaction consistency timestamp, not arrival time;
- `transaction_id` is immutable;
- source updates either advance `source_revision` or, for domains without revisions,
  advance `updated_at`;
- equal-timestamp equal-ID rows must not be emitted inconsistently;
- transaction and revision updates are committed together.

Load boundaries:

| Mode | Lower boundary | Upper boundary | Watermark behavior |
|---|---|---|---|
| Full | None or explicit approved range | Explicit approved range or source snapshot | No normal watermark advancement |
| Incremental | Exclusive persisted tuple | Captured start tuple | Advance only after publication |
| Overlap | Inclusive timestamp minus overlap | Captured start tuple | Reprocess overlap; advance only after publication |
| Backfill | Explicit inclusive start tuple | Explicit inclusive end tuple | Never advance normal watermark |

## 5. Idempotency and Target State

The unique application key is domain plus source natural/composite key. A
revision key is used where source revisions exist.

Target classification:

| Classification | Meaning |
|---|---|
| inserted | New target business key |
| updated | Matching key, changed accepted revision |
| unchanged | Matching key and revision with no target change |
| rejected | Fails contract or business validation |
| duplicate | Repeated source key/revision or repeated file/page record |

Updates use explicit field mappings rather than broad payload replacement.

### 5.1 Revision Precedence

The authoritative business revision is the incrementing BIGINT
`source_revision`. `source_update_timestamp` is only the extraction cursor
and is never used as a business revision.

The revision timestamp and source key determine target precedence. The
extraction cursor's `(timestamp, tie_breaker)` tuple controls only which source
records are fetched and is never used as a business revision precedence value.

Revision classification is deterministic:

| Classification | Rule |
|---|---|
| new | Business key absent from target |
| newer_revision | Key exists and source revision is newer |
| identical_revision | Key exists and revision and canonical payload hash are identical |
| stale_revision | Key exists and source revision is older |
| superseded_revision | Key exists and a newer source revision was already applied, but the incoming payload is expected from a replay range |
| conflicting_payload | Revision identifier is identical but payload hash differs |

Identical revisions are `unchanged` or `duplicate`, by separate duplicate
identification policy, and do not update target state. Stale and superseded
revisions are audit classifications and are never inserted or updated.
Conflicting payloads are quarantined or failed by a data-integrity rule; they
are never resolved by last-arrival order.

If `source_revision` is missing or cannot be parsed as BIGINT, the source
contract is invalid and the record is rejected or quarantined. Timestamp and
payload hash do not substitute for an authoritative Finance revision.

Source revision precedence and extraction ordering are independent:

| Input comparison | Classification |
|---|---|
| key absent | `new` |
| key present and revision greater | `newer_revision` |
| key present and revision equal plus identical payload hash | `identical_duplicate` |
| key present and revision lower | `stale_revision` |
| key present and revision lower than the latest replayed revision | `superseded_revision` |
| key present and revision equal plus different payload hash | `conflicting_payload` |

Conflicting payload records remain in raw, working and quarantine history.
They are never eligible for a canonical publication candidate or target fact.

## 6. PostgreSQL/dbt Transaction Interaction

The following state sequence is required:

1. Airflow starts or resumes a run.
2. A run lock and run range are persisted in `ops`.
3. Python creates an explicit target transaction for each batch.
4. Raw and staging writes participate in the recovery-safe target transaction
   where possible.
5. dbt runs after the Python canonical load has committed.
6. dbt creates or updates warehouse tables through its own execution.
7. Reconciliation records the dbt result and target counts.
8. Audit completion and watermark advancement occur only after reconciliation.

This design cannot atomically include dbt and Python in one PostgreSQL
transaction without coupling external execution. Instead, it uses a state
machine and operational checkpoint:

- `created`
- `running`
- `load_committed`
- `dbt_running`
- `dbt_failed`
- `reconciliation_running`
- `reconciliation_passed`
- `reconciliation_failed`
- `publishing`
- `published`
- `publication_failed`
- `retry_requested`
- `failed_recoverable`
- `failed_permanent`
- `quarantined`
- `abandoned`

`failed_recoverable` retains working data and permits retry or operator
recovery. `failed_permanent` is terminal and does not permit automatic retry.
`quarantined` requires source correction or operator intervention.

No downstream task or watermark change starts until the run is in an approved
state.

### 6.1 Run-Scoped Working Data

All Python and dbt intermediate results use fixed working tables keyed by
`run_id`, rather than dynamic schemas or persistent unnamed scratch relations.
Working raw and canonical candidates shall require the same `run_id` in every
foreign-key relationship.

dbt shall not modify `warehouse.fact_transactions`,
`warehouse.fact_finance_ledger`, or published dimensions directly. dbt may
populate fixed `staging.working_*` relations and validation results.

### 6.2 Publication Transaction

Publication is a separate PostgreSQL transaction after dbt and reconciliation
success. The transaction shall:

1. verify the run state is `reconciliation_passed`;
2. verify the run still owns its session-level source advisory lock;
3. recheck dbt test success and required reconciliation status;
4. recheck source revision precedence against published target revisions;
5. apply validated SCD Type 1/Type 2 dimension insert/update changes;
6. insert or update transaction facts and balanced ledger effects;
7. update applicable lineage and unresolved dimension references;
8. update the reconciliation published status;
9. insert the successful audit completion;
10. advance the normal incremental watermark for incremental runs;
11. mark the run `published`.

The transaction shall also insert immutable `ops.committed_publication_evidence`
for the successful attempt. The evidence row shall include run ID, attempt ID,
attempt number, source ID, source revision upper boundary, cursor upper tuple,
watermark tuple, reconciliation ID, dbt invocation ID, `committed_at` sampled
immediately before commit as a near-commit timestamp,
warehouse transaction count and ledger effect count.

For recovery, committed evidence is authoritative for publication status.
Recovery shall not require the current watermark to equal the historical
attempt watermark. Timestamp existence alone is not proof of commit; recovery
validates immutable evidence and its run, attempt, reconciliation, cursor,
watermark, and count relationships.

The initial implementation uses direct transactional insert/update statements
from run-scoped working tables. It does not use table swaps or versioned
reporting views. Shared dimensions are serialized with a dedicated PostgreSQL
advisory lock held by the publication connection. Independent sources may
publish concurrently only after the shared-dimension lock section is available.

A failure at any step rolls back warehouse changes, evidence, lineage,
successful audit state and watermark advancement. A separate audit transaction
creates or confirms the attempt, inserts exactly one sanitized
`ops.publication_failure` row and moves the run to `publication_failed`.
If process termination prevents this audit transaction, the attempt remains
`unknown`; no duplicate warehouse publication or watermark advancement is
performed until committed publication evidence is verified.

### 6.3 Run-State Transition Diagram

```mermaid
stateDiagram-v2
    [*] --> created
    created --> running
    running --> load_committed
    running --> failed_recoverable
    running --> failed_permanent
    load_committed --> dbt_running: dbt starts
    dbt_running --> reconciliation_running
    dbt_running --> dbt_failed
    dbt_failed --> retry_requested
    dbt_failed --> abandoned
    reconciliation_running --> reconciliation_failed
    reconciliation_running --> reconciliation_passed: required checks pass
    reconciliation_passed --> publishing: begin publication lock
    publishing --> published: PostgreSQL publication transaction commits
    publishing --> publication_failed: rollback and failure audit succeeds
    publishing --> failed_recoverable: uncertain or recovery-required outcome
    reconciliation_failed --> retry_requested: approved retry
    failed_recoverable --> retry_requested
    failed_recoverable --> abandoned
    failed_permanent --> abandoned
    retry_requested --> created
    retry_requested --> running
    reconciliation_passed --> abandoned: operator abandons unreconciled run
    publication_failed --> retry_requested
    publication_failed --> abandoned
    failed_permanent --> [*]
    published --> [*]
    abandoned --> [*]
    quarantined --> retry_requested
    quarantined --> abandoned
```

Required states add `reconciliation_passed`, `publishing`, `published`, and
`abandoned`; they replace the earlier conceptual list as the baseline.

## 7. Concurrency and Recovery

Concurrency is enforced with one session-level PostgreSQL advisory lock per
source. A dedicated connection acquires the lock and holds it for extraction,
dbt reconciliation and publication. The lock is connection-bound and cannot
be retained after that connection closes or loses its session.

A retry:

- reuses source configuration and exact boundaries;
- resumes from the latest safe checkpoint;
- reprocesses overlap batches deliberately;
- does not advance a watermark for a failed reconciliation;
- retains inserted updates and classifies repeats as unchanged or duplicate.

Publication recovery shall require the source session advisory lock or an
operator-approved recovery lock. It shall verify immutable committed evidence
before changing any warehouse or watermark state. The historical attempt
watermark is retained in evidence but is not required to equal the current
watermark. Recovery shall confirm source, run, attempt, reconciliation,
lineage, warehouse fact/ledger and watermark consistency before creating a new
attempt.

## 8. Missing Dimensions

During fact preparation, unresolved dimension references remain in an
unresolved state or quarantine. The strict recommended behavior is:

- `unknown_dimension_key = -1`;
- fact record is quarantined or withheld;
- unresolved reference table stores source fact key and missing dimension value;
- rematch task applies exact matching only;
- no inferred key is written.

Rematching updates fact dimension keys and writes lineage/rematch audit records.

## 9. Reconciliation

Reconciliation is a separate runner phase and dbt test phase. It compares:

- extracted versus landed;
- landed versus accepted/rejected/duplicate;
- accepted versus loaded;
- target versus dbt model;
- amount totals grouped by domain, transaction type, and currency.

Differences create a reconciliation failed state unless a configured tolerance
and approval policy explicitly records an exception.

### 9.1 Reconciliation Classification and Formula

Landing reconciliation:

`landed = accepted + rejected + duplicate + stale + superseded + conflicting`

Extraction reconciliation:

`extracted = landed`

Target application reconciliation:

`accepted = inserted + updated + unchanged`

`source_records = accepted + rejected + duplicate + stale + superseded + conflicting`

where:

- `accepted` is eligible for target application;
- `duplicate` is a repeated source key/revision with no target mutation;
- `stale` is an older revision than the published target;
- `superseded` is a replayed revision already superseded in target history;
- `conflicting` is identical revision identifier with a different payload.

Target:

`target_transaction_mutations = inserted + updated`

`published_target_transaction_mutations = inserted + updated`

For an initial/replay run, `unchanged` means no data mutation is required.
Rejected, stale, superseded and conflicting records are excluded from inserted,
updated, unchanged and ledger-effect application counts.

Ledger reconciliation is separate:

`accepted_transaction_count` is one count per `fact_transactions` candidate.
`ledger_effect_count` is one count per `fact_finance_ledger` candidate.

Every valid Finance source transaction, including a zero-value transaction,
is retained in `fact_transactions`. A zero-value transaction produces no
ledger effect; reconciliation expects zero ledger effects for that transaction
and must not report a missing-ledger alert. Nonzero ledger effects retain the
strict signed-amount and account-balance checks.

For each accepted nonzero transfer:
`ledger_effect_count = 2`; `SUM(signed_amount) = 0`.

#### 9.2 Finance Ledger Identity and Revision Replacement

A ledger effect identity shall use stable source business attributes, not a
mutable account surrogate:

`ledger_effect_id = SHA-256(source_system | domain | source_transaction_id
| source_revision | effect_type | source_account_natural_key | currency_code)`

The published ledger stores stable source account natural keys as lineage
attributes even though account surrogate keys are used for rematchable reporting.
Rematching updates only the account surrogate key and leaves
`ledger_effect_id`, source transaction ID, revision and source account natural
key unchanged.

For a revised source transaction, publication first verifies the newer revision.
It then atomically deletes ledger effects for the same
`(source_system, source_transaction_id)` and inserts the complete replacement
effect set for the new revision. Obsolete effects are never retained. The
transaction fact is updated in the same publication transaction.

Worked examples:

| Scenario | Extracted | Landed | Accepted | Rejected | Duplicate | Stale | Superseded | Conflicting | Inserted | Updated | Unchanged |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Initial load: 10 new | 10 | 10 | 10 | 0 | 0 | 0 | 0 | 0 | 10 | 0 | 0 |
| Incremental: 8 new, 2 updates | 10 | 10 | 10 | 0 | 0 | 0 | 0 | 0 | 8 | 2 | 0 |
| Duplicate input | 10 | 10 | 0 | 0 | 10 | 0 | 0 | 0 | 0 | 0 | 0 |
| Stale revisions | 10 | 10 | 0 | 0 | 0 | 6 | 4 | 0 | 0 | 0 | 0 |
| Retry after 6 committed | 10 | 10 | 10 | 0 | 0 | 0 | 0 | 0 | 4 | 0 | 6 |
| Failed publication | 10 | 10 | 10 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |

In the failed-publication row, inserted/updated counts are working-candidate
counts only. No published warehouse mutation or watermark advancement is
recorded until publication succeeds.

A 10-record duplicate input is valid because extraction and landing remain
10; duplicate is reported separately and target count is 0.

## 10. Security and Logging

- SQLAlchemy parameter binding.
- Environment references for credentials.
- Structured logs include run, source, domain, batch, stage, and safe diagnostic
  fields.
- Logs and alerts exclude secrets and payload values not needed for diagnosis.
