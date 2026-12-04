# Finance Source-to-Target Mapping

## 1. Scope

This mapping describes the initial synthetic relational Finance source.
Retail and Telecom mappings will be added in later milestones.

## 2. Source Entities

The proposed synthetic source tables are:

- `finance.transactions`;
- `finance.accounts`;
- `finance.customers`.

Names remain subject to configuration, but mappings should not hardcode them
outside source metadata.

Finance transaction, account, and customer identifiers are native UUID values
and remain unchanged. The shared non-UUID UUIDv5 contract for future Retail
and Telecom sources, including its fixed namespace and original-identifier
retention rules, is defined in
[the physical data model](../architecture/data-model.md#117-shared-source-identifier-contract).
It does not authorize Retail or Telecom ingestion in this milestone.

## 3. Transaction Mapping

| Source field | Canonical target field | Target type | Rule |
|---|---|---|---|
| `transaction_id` | `source_transaction_id` | UUID | Required business key |
| `account_id` | `account_natural_key` | UUID | Required; may remain unresolved |
| `counterparty_account_id` | `destination_account_natural_key` | UUID | Required for transfer |
| `transaction_type` | `transaction_type_code` | VARCHAR | Allowed Finance type only |
| `amount` | `amount` | NUMERIC | Decimal; required |
| `currency_code` | `currency_code` | CHAR(3) | Required ISO-style code |
| `transaction_timestamp` | `source_event_timestamp` | TIMESTAMPTZ | Source event time |
| `updated_at` | `source_update_timestamp` | TIMESTAMPTZ | Incremental watermark |
| `source_revision` | `source_revision` | BIGINT | Authoritative source revision precedence |
| `transaction_id` | tie-breaker key | UUID | Ordered extraction tie-breaker |

For Finance source records, `source_entity_type` is the stable configured token
`transaction`, `account`, or `customer`; `source_identifier_type` is `uuid`;
`source_identifier_mapping_version` is `native-v1`. The source UUID remains the
canonical `source_record_key`, and its original textual representation is
preserved in `source_record_key_original` on raw and lineage records.

## 4. Account Mapping

| Source field | Target dimension field | Rule |
|---|---|---|
| `account_id` | `account_natural_key` (`UUID`) | Required |
| `customer_id` | `customer_natural_key` (`UUID`) | Required if source record has it |
| `account_status` | `account_status` | SCD Type 1 or 2 per attribute |
| `account_type` | `account_type` | Dimension attribute |
| `updated_at` | `effective_start_at` | SCD Type 2 candidate |

## 5. Customer Mapping

| Source field | Target dimension field | Rule |
|---|---|---|
| `customer_id` | `customer_natural_key` (`UUID`) | Required |
| `full_name` | `customer_name` | Synthetic only |
| `customer_status` | `customer_status` | SCD Type 1 or 2 by policy |
| `updated_at` | `effective_start_at` | SCD Type 2 candidate |

## 6. Finance Fact

One row is mapped to `warehouse.fact_transactions` for one accepted
source transaction event.

Fact fields include:

- transaction surrogate key;
- source transaction business key;
- account surrogate key;
- destination account surrogate key for transfer;
- transaction type surrogate key;
- currency surrogate key;
- event date surrogate key;
- amount;
- source sign;
- source timestamps;
- run ID;
- source revision.

## 7. Domain Rules

| Transaction type | Warehouse sign/effect | Revenue treatment |
|---|---|---|
| Deposit | Account credit | Not revenue |
| Withdrawal | Account debit | Not revenue |
| Transfer | Source debit and destination credit | Not revenue |
| Payment | Incoming or outgoing per source semantics | Classified only by configured payment direction |

The fact stores semantic type and amount. Revenue recognition does not occur
unless a separate approved metric explicitly models payment or fee revenue.
Valid zero-value Finance transactions are retained in
`warehouse.fact_transactions` with amount zero and the source's semantic sign.
They produce no rows in `warehouse.fact_finance_ledger`; the strict nonzero
DEBIT/CREDIT sign checks are unchanged.

## 8. Incremental Query Contract

The connector uses a source update timestamp and source transaction key:

```text
WHERE (updated_at > lower_timestamp)
   OR (updated_at = lower_timestamp AND transaction_id > lower_tie_breaker)
AND (updated_at, transaction_id) <= (upper_timestamp, upper_tie_breaker)
ORDER BY updated_at ASC, transaction_id ASC
```

The exact SQL remains parameterized and configuration-derived.

The extraction cursor is `(updated_at, transaction_id)`. It is separate from
authoritative source revision precedence:

- `source_revision` BIGINT determines newer/stale/conflicting precedence;
- the cursor tuple determines only extraction boundaries.

An overlap is applied to the lower timestamp and reuses the persisted lower
tie-breaker according to the source tuple rules.

The standard incremental lower tuple is exclusive:

`(updated_at, transaction_id) > (lower_updated_at, lower_transaction_id)`

Overlap extraction uses an inclusive timestamp lower bound:

`updated_at >= lower_updated_at - overlap_interval`

The upper tuple is captured once and is applied consistently:

`(updated_at, transaction_id) <= (upper_updated_at, upper_transaction_id)`

## 9. Reconciliation

Source reconciliation includes:

- extracted and landed transaction count;
- accepted/rejected/duplicate count;
- inserted/updated/unchanged count;
- target count;
- amount and count by transaction type and currency;
- transfer debit/credit pairing.

Account and customer missing keys are identified before fact loading and
remain unresolved or quarantined according to configuration.

The physical reconciliation record stores `source_amount`, `target_amount`,
signed `difference_amount` (source minus target), and configured
`tolerance_amount` as `NUMERIC(38,6)`. Monetary results require one explicit
comparison `currency_code`, all four monetary fields, exact source-minus-target
difference, and nonnegative tolerance. Count-only results set all four
monetary fields to NULL; `currency_code` may be NULL for an all-currency count
scope or populated for a currency-specific count. Aggregate and
record-specific uniqueness are separate, and nullable scope/revision values
use PostgreSQL 16 `NULLS NOT DISTINCT` indexes. Reconciliation identity
retains run, source, scope, optional source key/revision, domain, and currency
context.

## 9.1 Canonical Payload Hash

The source payload hash is SHA-256 over canonical business fields only:

- fixed ordered field allowlist;
- canonical key ordering;
- fixed decimal scale and string representation;
- UTC normalized timestamps;
- canonical UUID strings;
- explicit null representation;
- no ingestion run, extraction timestamp, landing location or schema wrapper.

## 10. Published Fact Mapping

The business transaction fact mapping is:

| Source or derived field | Published column | PostgreSQL type |
|---|---|---|
| source system | `source_system` | VARCHAR(50) |
| transaction ID | `source_transaction_id` | UUID |
| source revision | `source_revision` | BIGINT |
| domain | `domain` | VARCHAR(30) |
| transaction type | `transaction_type` | VARCHAR(50) |
| transaction timestamp | `transaction_timestamp` | TIMESTAMPTZ |
| currency | `currency_code` | CHAR(3) |
| amount | `transaction_amount` | NUMERIC(38,6) |
| signed source effect | `source_sign` | SMALLINT |
| account dimension lookup | `account_key` | BIGINT |
| destination account lookup | `destination_account_key` | BIGINT |
| transaction type dimension lookup | `transaction_type_key` | BIGINT |
| currency dimension lookup | `currency_key` | BIGINT |
| event date dimension lookup | `date_key` | BIGINT |

The ledger mapping is:

| Transaction type | Account/key | Ledger effect | Signed amount |
|---|---|---|---|
| Deposit | source account | CREDIT | +amount |
| Withdrawal | source account | DEBIT | -amount |
| Transfer | source account | DEBIT | -amount |
| Transfer | destination account | CREDIT | +amount |
| Payment | source or counterparty account according to direction | DEBIT or CREDIT | signed according to documented direction |

For a transfer, the fact has one transaction row and the ledger fact has exactly
two rows with `SUM(signed_amount) = 0` when the transfer amount is nonzero.
Zero-value transfers retain one transaction fact and produce no ledger rows.
Transfer amount is counted once in
`fact_transactions` and is counted only in account debit/credit ledger
aggregation. A transfer is not a revenue fact.

The ledger effect ID is deterministic from source system, domain, source
transaction ID, source revision, ledger effect type, stable source account
natural key and currency. Rematching changes only the published account
surrogate key and unresolved-reference state. It does not change ledger
identity or immutable source transaction attributes.

Finance reconciliation counts every accepted transaction, including valid
zero-value transactions, in the transaction fact. Expected ledger effects are
derived from transaction type, direction, and amount: zero-value transactions
expect zero ledger effects; nonzero transfers expect exactly two balanced
effects. A zero-value transaction with no ledger rows is complete and must not
raise a missing-ledger alert.

The complete warehouse column, constraint, index, nullability, and foreign-key
contract is maintained in [the PostgreSQL data model](../architecture/data-model.md),
section 11. The source mapping does not assign revenue semantics to deposits,
withdrawals, or transfers.
