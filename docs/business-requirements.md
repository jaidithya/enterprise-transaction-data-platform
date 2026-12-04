# Business Requirements - Enterprise Transaction Data Platform

## Document Control

| Item | Description |
|---|---|
| Document status | Approved Baseline - Version 1.2 |
| Project | Enterprise Transaction Data Platform |
| Milestone | 2 - Business Requirements and Functional Design |
| Data classification | Synthetic data only |
| Implementation order | Finance, then Retail, then Telecom |
| Proposed document owner | Project team |

### Version History

| Version | Status | Summary |
|---|---|---|
| 1.0 | Approved Baseline | Original cross-domain requirements and acceptance baseline |
| 1.1 | Approved Baseline | Added explicit stale/superseded/conflicting reconciliation classes; published-state reporting isolation; Finance transaction and ledger fact separation; and initial same-source concurrency deferral |
| 1.2 | Approved Baseline | Defined zero-value Finance ledger behavior, shared deterministic UUIDv5 source-key mapping, occurrence-level classification, and immutable publication-evidence recovery |

## 1. Business Background and Problem Statement

Transaction data is received through multiple source systems and formats.
Without a reusable platform, each source would require separate extraction,
validation, loading, reconciliation, and operational recovery logic. This
creates inconsistent transaction rules, difficult error diagnosis, duplicate
records, and weak source-to-target traceability.

The Enterprise Transaction Data Platform will provide a production-style,
metadata-driven ETL/ELT demonstration using only synthetic data. It will
support:

- relational Finance data;
- daily CSV Retail partner files;
- REST API and JSON Telecom data.

The project is an engineering demonstration. Simulated throughput, failures,
and local infrastructure do not represent a validated production service-level
objective or an enterprise availability commitment.

### 1.1 Requirement Identifier Conventions

- **BR-**: business requirement;
- **FR-**: functional requirement;
- **NFR-**: non-functional requirement;
- **DQ-**: data-quality requirement;
- **REC-**: reconciliation requirement;
- **AC-**: business acceptance criterion.

Identifiers are stable and may be traced from source configuration and tests to
implementation and operational evidence.

## 2. Business Objectives and Expected Outcomes

| ID | Objective | Expected outcome |
|---|---|---|
| BR-001 | Ingest all supported domains consistently | Finance, Retail, and Telecom transactions follow a common ingestion lifecycle while retaining domain-specific rules |
| BR-002 | Improve data trust | Every accepted record is validated, traceable to source data, and eligible for reconciliation |
| BR-003 | Support repeatable processing | Re-running a load does not create duplicate business records |
| BR-004 | Recover from operational failures | A failed run can be restarted without manual database manipulation or duplicate records |
| BR-005 | Detect source and target discrepancies | Count and amount differences are reported with a clear run and source context |
| BR-006 | Demonstrate metadata-driven onboarding | Supported sources can be configured without changing the shared ingestion framework |
| BR-007 | Preserve transaction meaning | Deposits, withdrawals, purchases, refunds, recharges, and subscriptions are classified according to domain semantics |

Expected outcomes:

1. Accepted and rejected records are both observable.
2. Source data remains available in a raw or landing representation for audit and
   replay.
3. Pipeline execution provides timing, status, source counts, target counts,
   rejected counts, and reconciled totals.
4. Domain-specific reporting distinguishes cash flow, purchase activity,
   refunds, fees, usage, recharges, and subscription revenue where applicable.
5. Missing dimensions can be identified before and after late-arriving
   rematching.

## 3. Source Systems and Transaction Types

### 3.1 Finance - Relational Source

| Attribute | Requirement |
|---|---|
| Source type | Relational database |
| Planned source data | Deposit, withdrawal, transfer, and payment transactions |
| Primary integration pattern | Incremental watermark-based extraction, with full-load support |
| In-scope entities | Transactions and supporting synthetic customer/account dimensions |
| Initial implementation order | First |

Transaction semantics:

- A **deposit** increases an account balance and is not revenue.
- A **withdrawal** decreases an account balance and is not revenue.
- A **transfer** moves value between accounts and is not counted as two
  independent revenue events.
- A **payment** represents an outbound or inbound business payment according
  to the account and counterparty semantics defined in configuration.

Source data may include account identifiers and other dimension references.
These values must not be inferred or fabricated when missing.

### 3.2 Retail - CSV Partner Files

| Attribute | Requirement |
|---|---|
| Source type | Daily CSV partner file |
| Planned source data | Purchase, return, and refund transactions |
| Primary integration pattern | Batch file ingestion with file and row traceability |
| Initial implementation order | Second |

Transaction semantics:

- A **purchase** is a positive sales transaction.
- A **return** reverses or reduces eligible purchase value.
- A **refund** is a money-return event and must not be counted as the original
  purchase amount or as a separate gross sale.
- Net retail activity must be calculated by applying purchase, return, and
  refund signs and rules explicitly rather than summing all amounts as revenue.

### 3.3 Telecom - REST API and JSON

| Attribute | Requirement |
|---|---|
| Source type | REST API and JSON response or file data |
| Planned source data | Billing, recharge, and subscription payment transactions |
| Primary integration pattern | Incremental API extraction and JSON parsing |
| Initial implementation order | Third |

Transaction semantics:

- A **billing** record is an invoice, usage charge, or billing event and is not
  automatically equivalent to cash received.
- A **recharge** is a customer credit or wallet/top-up event and is not
  automatically recognized revenue.
- A **subscription payment** may represent recognized recurring revenue only
  when the source and account-period rules establish that meaning.
- Telecom amounts must not all be classified as revenue.

## 4. Functional Requirements

| ID | Requirement |
|---|---|
| FR-001 | The platform shall support full-load ingestion for each configured source |
| FR-002 | The platform shall support incremental-load ingestion for sources that provide a reliable watermark |
| FR-003 | The platform shall ingest Finance records from a relational source |
| FR-004 | The platform shall ingest Retail daily CSV partner files |
| FR-005 | The platform shall ingest Telecom REST API results and JSON payloads |
| FR-006 | The platform shall preserve source records in a raw or landing representation |
| FR-007 | The platform shall normalize source-specific fields into a shared transaction contract |
| FR-008 | The platform shall retain source system, source record identifier, and ingestion run metadata |
| FR-009 | The platform shall support configurable start and end boundaries for replay and recovery |
| FR-010 | The platform shall reject or quarantine invalid records while continuing to process valid records where configured |
| FR-011 | The platform shall support reprocessing of quarantined records after correction |
| FR-012 | The platform shall detect schema additions, removals, and incompatible type changes |
| FR-013 | The platform shall detect and preserve duplicate source records according to domain-specific duplicate keys |
| FR-014 | The platform shall apply domain-specific sign and semantic rules before analytical aggregation |
| FR-015 | The platform shall provide execution and record-count audit information |
| FR-016 | The platform shall support manually initiated retry and recovery for approved date or file ranges |
| FR-017 | The platform shall support SCD Type 1 and SCD Type 2 behavior where dimension history is required |
| FR-018 | The platform shall provide reconciliation results for source, accepted, rejected, and target record counts |

### 4.1 Shared Processing Lifecycle

Each supported source shall follow these logical stages:

1. read configuration metadata;
2. discover or extract source records;
3. preserve raw source or landing data;
4. validate the source contract;
5. apply mandatory and domain-specific validation;
6. quarantine rejected records with reason codes;
7. transform accepted records;
8. load target records idempotently;
9. reconcile source, landed, accepted, rejected, and target counts;
10. update the run and audit state;
11. publish operational status.

The stages may be implemented using dbt or database transformations in later
milestones, but the business lifecycle and traceability requirements remain
unchanged.

## 5. Non-Functional Requirements

| ID | Requirement |
|---|---|
| NFR-001 | The platform shall use Python 3.12-compatible implementation code |
| NFR-002 | The platform shall use parameterized database access and shall not interpolate user or source values into SQL |
| NFR-003 | The platform shall store credentials in environment variables or secret configuration and not in source control |
| NFR-004 | The platform shall use synthetic data only |
| NFR-005 | The platform shall provide structured operational logs |
| NFR-006 | Shared ingestion behavior shall be reusable across all three domains |
| NFR-007 | Source mappings and load behavior shall be metadata-configurable rather than embedded in domain-specific source code |
| NFR-008 | The platform shall identify the run and source context for any logged record rejection or reconciliation failure |
| NFR-009 | The platform shall support rerunning the same bounded source input without changing accepted target results |
| NFR-010 | The platform shall provide deterministic validation and reconciliation outputs for a fixed input and configuration |
| NFR-011 | The platform shall be portable within the documented local Docker or Python environment |
| NFR-012 | The platform shall avoid external or paid services without separate approval |
| NFR-013 | The platform shall expose enough execution metadata for troubleshooting, but shall not log secrets or sensitive synthetic credentials |
| NFR-014 | The platform shall enforce least-privilege database and API credentials in its deployment configuration |
| NFR-015 | The platform shall retain audit and rejected-record records according to the configured retention period |

## 6. Full and Incremental Ingestion Requirements

| ID | Requirement |
|---|---|
| FR-019 | A full load shall process the complete approved source input or approved date range |
| FR-020 | An incremental load shall process only records after the persisted high watermark unless overlap is configured |
| FR-021 | An incremental run shall use a bounded overlap window to account for source timestamp or event delay |
| FR-022 | A high watermark shall advance only after the target load and required reconciliation succeed |
| FR-023 | A full or incremental load shall be repeatable without duplicate target records |
| FR-024 | The platform shall expose a load mode and effective source boundaries in each run audit |
| FR-025 | For Finance, incremental extraction shall use a configured update or transaction timestamp |
| FR-026 | For Retail, incremental file processing shall use file identifier and processing state, not only file arrival time |
| FR-027 | For Telecom, incremental extraction shall use configured API paging and a source-supported timestamp or sequence cursor |
| FR-028 | The platform shall prevent a run from advancing a watermark across an incomplete or failed page, file, or extraction batch |

### 6.1 Scheduling, Backfill and Execution Control

| ID | Requirement |
|---|---|
| FR-072 | Apache Airflow shall be the required orchestration platform for completed project workflows |
| FR-073 | Each source pipeline shall support daily, weekly, explicitly scheduled, and on-demand batch execution |
| FR-074 | Batch schedules shall be metadata-configurable and shall not require source-specific DAG logic for routine scheduling changes |
| FR-075 | Upstream dependencies shall be declared before source extraction and shall include source availability, configuration validation, and prerequisite ingestion success |
| FR-076 | Downstream dependencies shall not start until required ingestion, validation, dbt transformation, reconciliation, and audit steps complete successfully |
| FR-077 | Concurrent execution shall be prevented for the same source and overlapping effective date or file range |
| FR-078 | Two separate sources or independent ranges may execute concurrently only when source configuration and target database capacity permit it |
| FR-079 | Historical backfill shall require an explicit date or file-range boundary and shall not reuse or advance the normal incremental watermark implicitly |
| FR-080 | Controlled date-range reprocessing shall permit replay while preserving audit, lineage, quarantine, and reconciliation history |
| FR-081 | Backfill or reprocessing shall detect already-present target keys and shall apply the configured insert, update, unchanged, or duplicate classification |
| FR-082 | The platform shall support configurable batch or chunk sizes for extraction and target loading |
| FR-083 | Default and configured batch sizes shall be recorded in the run audit |

For expected source files:

- partner file schedules shall be metadata-configurable;
- missing-file detection shall compare the expected file identifier or date with
  discovered files;
- a missing file shall create an operational alert record and shall be
  distinguishable from an intentionally absent or weekend-closed period;
- delayed files shall be accepted when they arrive within configured grace
  periods;
- a file arriving outside the grace period shall require replay or backfill
  approval and shall remain visible in audit history.

### 6.2 Ingestion Readiness

A source is ready for incremental processing only when it provides:

- a unique or composite business key;
- a monotonic and reliable update watermark or file cursor;
- deterministic pagination or file discovery;
- documented late-arrival behavior;
- a source record contract;
- reconciliation expectations.

If these values are unavailable, the source shall remain eligible for full or
file-based loads but shall not be marked incremental-ready.

## 7. Metadata-Driven Source Onboarding

| ID | Requirement |
|---|---|
| FR-029 | Source onboarding shall be driven by configuration that identifies source type, domain, connection or location, contract, and load mode |
| FR-030 | Source configuration shall contain field mappings, required fields, data types, keys, and record selection rules |
| FR-031 | Source configuration shall define source-to-target reconciliation rules and expected amount totals where supported |
| FR-032 | Source configuration shall declare duplicate behavior and quarantine behavior |
| FR-033 | Source configuration shall define a source schema version |
| FR-034 | Adding a source instance shall not require changes to shared extraction, landing, audit, or reconciliation orchestration |
| FR-035 | Domain-specific transformations shall be isolated in reusable domain configuration or transformation modules |
| FR-036 | Source onboarding shall support configuration validation before extraction begins |
| FR-037 | The platform shall report configuration and contract drift as a failed or quarantined ingestion state |

### 7.1 Minimum Source Metadata

Source metadata shall include:

- source identifier and display name;
- business domain;
- source system type;
- environment and location or connection reference;
- source format;
- schema version;
- load mode;
- file, API, or database extraction configuration;
- primary and duplicate keys;
- watermark or cursor;
- field mappings;
- validation rules;
- quarantine policy;
- reconciliation policy;
- retry policy;
- owner and run schedule where applicable.
- expected partner-file schedule and grace period;
- upstream and downstream job dependencies;
- batch and chunk size;
- concurrency and overlapping-range policy;
- backfill and date-range reprocessing policy.

Secret values shall be references to environment variables, not secret values
inside configuration files.

## 8. Data Validation and Business Rules

| ID | Requirement |
|---|---|
| DQ-001 | Every record shall contain a configured source key or deterministic composite key |
| DQ-002 | Mandatory fields shall not be null, blank, or composed only of whitespace |
| DQ-003 | Numeric fields shall parse as the configured decimal or integer type |
| DQ-004 | Dates and timestamps shall conform to the configured format and timezone |
| DQ-005 | Transaction currency and amount shall be valid and non-negative unless a domain rule explicitly permits a sign |
| DQ-006 | Every target record shall have a unique business key within the accepted dataset |
| DQ-007 | Referential identifiers shall be checked against available dimensions |
| DQ-008 | Duplicate records shall be identified using the source key and source record revision where available |
| DQ-009 | Rejected records shall include a stable rule identifier and human-readable reason |
| DQ-010 | Domain transaction types shall be members of the configured domain-specific allowed set |
| DQ-011 | Source schema changes shall trigger contract validation before target loading |
| DQ-012 | Every accepted transaction shall retain source sign and semantic type information |
| DQ-013 | Amount reconciliation shall normalize currency and decimal precision before comparison |
| DQ-014 | Source and target amount comparisons shall use decimal arithmetic and shall not use binary floating-point arithmetic |
| DQ-015 | Currency conversion shall not occur unless the source, target currency, and configured conversion rule are explicit |
| DQ-016 | Canonical source payload hashes shall use SHA-256 after canonical business-field serialization |
| DQ-017 | Payload hashing shall exclude ingestion metadata and non-business source attributes |

### 8.1 Finance Rules

| ID | Rule |
|---|---|
| DQ-FIN-001 | Deposit, withdrawal, transfer, and payment are distinct transaction types |
| DQ-FIN-002 | Transfers shall require source and destination account identifiers |
| DQ-FIN-003 | Nonzero transfer amount shall reconcile across both related ledger effects |
| DQ-FIN-004 | Withdrawal amount shall not be represented as revenue |
| DQ-FIN-005 | Transfer amount shall not be represented as revenue |
| DQ-FIN-006 | Payment classification shall follow whether the business is receiving or making the payment |
| DQ-FIN-007 | A valid zero-value Finance transaction shall remain in the transaction fact and shall not produce a zero-value ledger effect |

### 8.2 Retail Rules

| ID | Rule |
|---|---|
| DQ-RTL-001 | Purchase, return, and refund are distinct transaction types |
| DQ-RTL-002 | A return or refund shall reference or match an eligible original transaction where required by source policy |
| DQ-RTL-003 | Gross sales shall include eligible purchases but exclude refunds and returns unless the reporting metric explicitly documents otherwise |
| DQ-RTL-004 | A refund shall not double-count the original purchase amount as revenue |
| DQ-RTL-005 | Return and refund events shall maintain their own source identifiers and amounts |
| DQ-RTL-006 | A return and its corresponding refund shall be reconciled as distinct events and shall not both be treated as a second purchase reversal |
| DQ-RTL-007 | The platform shall prevent a refund-only event and a separately linked return event from applying the same reversal amount twice to net sales |

### 8.3 Telecom Rules

| ID | Rule |
|---|---|
| DQ-TEL-001 | Billing, recharge, and subscription payment are distinct transaction types |
| DQ-TEL-002 | Recharge shall not be classified as revenue solely by transaction amount |
| DQ-TEL-003 | Billing amount shall not be classified as cash received solely by invoice value |
| DQ-TEL-004 | Subscription revenue shall require a configured recognition rule and an applicable subscription period |
| DQ-TEL-005 | Duplicate API pages or repeated JSON records shall not create duplicate target transactions |
| DQ-018 | A UUIDv5 key collision between different canonical identifier inputs shall be detected, quarantined, and alerted without overwriting or merging source records |

## 9. Source-to-Target Reconciliation

| ID | Requirement |
|---|---|
| REC-001 | Reconciliation shall compare source-extracted records against raw-landed records |
| REC-002 | Reconciliation shall compare raw-landed records against accepted and rejected records |
| REC-003 | Reconciliation shall compare accepted records against target loaded records |
| REC-004 | Count reconciliation shall include extracted, landed, accepted, rejected, duplicate, and target counts |
| REC-005 | Amount reconciliation shall compare configured source amount fields with the accepted and target amount representations |
| REC-006 | Finance reconciliation shall preserve nonzero ledger balance and transfer pairing expectations; valid zero-value transactions expect no ledger effects |
| REC-007 | Retail reconciliation shall reconcile purchase, return, and refund counts and amounts by type |
| REC-008 | Telecom reconciliation shall reconcile billing, recharge, and subscription payment counts and amounts by type |
| REC-009 | Reconciliation shall report differences by rule, key, source, and run |
| REC-010 | A reconciliation failure shall prevent watermark advancement |
| REC-011 | A reconciliation result shall be warning, failed, or passed, with run status and reason |
| REC-012 | Reconciliation thresholds shall be explicit; differences shall not be silently ignored |
| REC-013 | Reconciliation shall separately classify inserted, updated, unchanged, rejected, duplicate, and target records |
| REC-014 | Reconciliation identity shall include the source key, domain, currency, source or target effective revision, and run identifier |
| REC-015 | Currency-aware amount reconciliation shall compare same-currency amounts at the configured decimal scale |
| REC-016 | Cross-currency reconciliation shall require an explicit source or configured exchange-rate policy and shall report conversion assumptions |
| REC-017 | Target loading, audit completion, and watermark advancement shall participate in one controlled transaction or equivalent recovery-safe state machine |
| REC-018 | A failure after target loading begins shall roll back or otherwise make in-flight loading non-visible before audit and watermark advancement complete |
| REC-019 | Record-level lineage shall preserve source record identifier, raw or landing location, run identifier, validation outcome, and target key or surrogate key |
| REC-020 | Retail reconciliation shall explicitly show linked return and refund amounts and shall prevent the same reversal amount from being counted twice |
| REC-021 | Reconciliation shall classify stale, superseded, and conflicting_payload source revisions separately from duplicate records |
| REC-022 | Only successfully published warehouse state shall be consumed for business reporting |
| REC-023 | Finance reconciliation shall account for one transaction fact and the associated account-level ledger effects separately |
| REC-024 | Initial same-source concurrency shall use one active processing run per source; same-source range-level concurrency is deferred |
| REC-025 | Publication attempts shall create immutable committed evidence with a near-commit timestamp and at most one sanitized failure audit record per failed attempt; evidence validation, not timestamp presence, establishes success during recovery |
| REC-026 | Incremental extraction shall use `(updated_at, transaction_id)` with inclusive overlap lower timestamps and a consistent captured upper boundary |
| REC-027 | Finance reconciliation shall count valid zero-value transactions in the transaction fact, expect zero ledger effects for them, and not raise a missing-ledger alert |

The reconciliation formula shall use the following base identity:

`extracted count = landed count`

For landing and source validation:

`landed count = accepted count + rejected count + duplicate count
+ stale count + superseded count + conflicting_payload count`

For target application:

`accepted count = inserted count + updated count + unchanged count`

Rejected, duplicate, stale, superseded, and conflicting_payload records are
mutually exclusive source outcomes and shall not be counted as inserted,
updated, or unchanged target records.

The reconciliation report shall identify extracted, landed, accepted,
rejected, duplicate, stale, superseded, conflicting_payload, inserted,
updated, unchanged, and target totals separately. Retry and replay runs shall
retain a clear distinction between unchanged records and duplicate source
attempts.

## 10. Duplicate Prevention and Idempotency

| ID | Requirement |
|---|---|
| FR-038 | Duplicate prevention shall use a domain-specific source key and a source revision or effective timestamp where available |
| FR-039 | Reprocessing the same source key and revision shall not create a second target record |
| FR-040 | A newer source revision of the same key shall be processed as an update or revision according to configuration |
| FR-041 | Files shall be processed once per file identifier and processing state |
| FR-042 | API pagination shall deduplicate repeated records across pages |
| FR-043 | Target loads shall use keys or constraints that prevent accepted duplicate business records |
| FR-044 | Retry after partial success shall preserve prior target records and finish remaining work without net duplicate additions |
| FR-045 | Duplicate records shall be reported separately from rejected records |

Idempotency shall be verified against fixed input and fixed configuration by
comparing target key counts and reconciled totals after a repeated run. The
same input shall not change the final target state after the first successful
application.

## 11. Late-Arriving Data and Missing Dimension Records

| ID | Requirement |
|---|---|
| FR-046 | Incremental processing shall support an overlap window for late-arriving source records |
| FR-047 | Late-arriving records older than the persisted watermark shall be accepted when explicitly replayed |
| FR-048 | Missing or unknown dimension values shall be represented as an unresolved reference or quarantined according to configuration |
| FR-049 | Missing dimension records shall not be replaced with an incorrect inferred key |
| FR-050 | A subsequent dimension update shall trigger a rematching process for eligible unresolved records |
| FR-051 | Rematching shall be auditable and shall not alter immutable source facts |
| FR-052 | SCD Type 1 dimensions shall overwrite the current dimension value |
| FR-053 | SCD Type 2 dimensions shall retain effective-dated history and shall not overwrite prior history |

Late-arriving behavior shall include:

- source timestamp;
- arrival timestamp;
- replay or overlap period;
- unresolved dimension status;
- rematched status;
- original source fact key.

## 12. Audit Logging and Operational Monitoring

| ID | Requirement |
|---|---|
| FR-054 | Each run shall have a unique run identifier |
| FR-055 | Audit data shall record source, domain, load mode, start time, end time, status, and effective boundaries |
| FR-056 | Audit data shall record extracted, landed, accepted, rejected, duplicate, updated, target, and reconciled counts |
| FR-057 | Audit data shall record reconciliation status and material difference values |
| FR-058 | Audit data shall record retry, replay, or rematch actions |
| FR-059 | Operational logs shall use structured key-value fields or structured JSON |
| FR-060 | Errors shall retain exception type and safe diagnostic context without exposing secrets |
| FR-061 | The platform shall support an operational view or export of latest run status |
| FR-062 | Critical reconciliation, contract, or extraction failures shall be visibly identifiable |
| FR-084 | Streamlit shall provide an operational view of latest runs, failures, retries, missing files, reconciliation differences, quarantined records, and watermark state |
| FR-085 | Streamlit shall provide domain-specific views for Finance, Retail, and Telecom |
| FR-086 | Finance dashboards shall distinguish deposits, withdrawals, transfers, and payments |
| FR-087 | Retail dashboards shall report purchases, returns, refunds, and net activity without double-counting linked reversal events |
| FR-088 | Telecom dashboards shall distinguish billing, recharge, and subscription payment activity |
| FR-089 | The platform shall generate operational alert records with severity, category, source, run, timestamp, and safe diagnostic summary |
| FR-090 | Alert categories shall include pipeline failure, missing or delayed file, data integrity, contract drift, and reconciliation failure |

The initial local implementation will provide observable run records and
structured logs. External alerting, enterprise dashboards, PagerDuty, and
production on-call integrations are not claimed capabilities unless explicitly
implemented in a later milestone.

## 13. Failure Handling, Restart and Recovery

| ID | Requirement |
|---|---|
| FR-063 | Extraction, validation, load, reconciliation, and audit failures shall be explicitly classified |
| FR-064 | A retry shall reuse run configuration and bounded source input |
| FR-065 | A retry shall not reprocess already committed unchanged target records unless overlap or replay is required |
| FR-066 | The platform shall support restarting from the latest safe checkpoint or persisted run state |
| FR-067 | A run shall not mark work complete until required reconciliation passes or is explicitly accepted through an approved recovery process |
| FR-068 | Retry limits and backoff shall be configurable |
| FR-069 | Transient API or database failures shall be distinguishable from permanent contract or validation failures |
| FR-070 | Quarantine and rejected-record records shall remain available for correction and reprocessing |
| FR-071 | Recovery actions shall be recorded in audit history |
| FR-091 | Target loading shall commit accepted records only according to the configured run transaction and recovery policy |
| FR-092 | Audit state and watermark updates shall occur only after the target load and reconciliation reach their approved outcome |
| FR-093 | If the platform cannot preserve transactional consistency, the state machine shall prevent downstream execution and watermark advancement until recovery |
| FR-094 | The Finance source shall use UUID transaction IDs and BIGINT source revisions |
| FR-095 | Ledger effects shall use deterministic source-business identities and shall be replaceable atomically for revised transactions |
| FR-096 | SCD Type 2 versions shall use scoped natural keys and shall prohibit overlapping validity intervals |
| FR-097 | Finance UUID identifiers shall remain native; non-UUID Retail and Telecom identifiers shall use UUIDv5 under the documented fixed namespace with versioned, unambiguous canonical input comprising domain, source system, entity type, and source identifier; the original identifier shall remain traceable |
| FR-098 | Every raw physical occurrence shall receive its own run-scoped classification independently of canonical source-key/revision uniqueness |

Failure and recovery states shall include at minimum: `created`, `running`,
`load_committed`, `dbt_running`, `dbt_failed`, `reconciliation_running`,
`reconciliation_passed`, `reconciliation_failed`, `publishing`, `published`,
`publication_failed`, `failed_recoverable`, `failed_permanent`,
`retry_requested`, `quarantined`, and `abandoned`. `published` and `abandoned`
are terminal successful or operator termination states; `failed_permanent`
requires no automatic retry; `failed_recoverable` and `publishing` preserve
working data and require recovery validation; `quarantined` requires source or
operator intervention.

## 14. Security and Data Governance

| ID | Requirement |
|---|---|
| NFR-016 | All source data, expected files, API payloads, database fixtures, and reports shall be synthetic |
| NFR-017 | No employer, customer, production, or confidential data shall be accepted into the repository |
| NFR-018 | Secret values shall not be committed to source control |
| NFR-019 | A safe `.env.example` shall document required variable names without secret values |
| NFR-020 | Source systems shall not be exposed publicly |
| NFR-021 | Database and API access shall use least-privilege credentials |
| NFR-022 | Repository configuration shall exclude real `.env` files |
| NFR-023 | Raw or quarantined synthetic data shall be access-controlled when the environment supports access control |
| NFR-024 | Audit records shall not contain passwords, API keys, tokens, or credential material |
| NFR-025 | Data lineage shall identify source system, file or API request, source key, run, and target representation |
| NFR-026 | Retention periods shall be configurable for raw, rejected, and audit data |
| NFR-027 | Approved paid external services are out of scope without separate authorization |
| NFR-028 | PostgreSQL shall be the required target data warehouse |
| NFR-029 | dbt Core shall be the required SQL transformation and dimensional modeling framework |
| NFR-030 | Docker Compose shall be the required local infrastructure platform |
| NFR-031 | Streamlit shall be the required analytics and operational monitoring interface |
| NFR-032 | GitHub Actions shall run automated code-quality checks and tests for the completed project |
| NFR-033 | CI shall execute at least dependency or syntax checks, unit tests, and applicable integration tests on supported pull requests and the default branch |
| NFR-034 | CI/CD shall not deploy infrastructure or application services without separate approval |
| NFR-035 | Operational alert records shall be generated for pipeline failures, data-integrity failures, missing-file conditions, and reconciliation failures |
| NFR-036 | Local synthetic benchmark workloads shall cover 10,000, 100,000, and 1,000,000 records |
| NFR-037 | Each benchmark shall record dataset size, batch size, elapsed time, records processed, rejected records, and environment description |
| NFR-038 | Benchmark results shall be reported as observed local measurements, not production capacity or service-level guarantees |
| NFR-039 | Benchmark configuration shall be reproducible using synthetic data and a documented local Docker Compose or Python environment |
| NFR-040 | Abandoned run working data shall be retained for 7 days by default |
| NFR-041 | Successful run working data shall be retained for 24 hours after publication by default |
| NFR-042 | Working-data retention periods shall be configurable and shall never remove active or recoverable run data |
| NFR-043 | Audit, lineage, reconciliation, and quarantine history shall be retained independently of working-data cleanup |

## 15. Business Acceptance Criteria

| ID | Acceptance criterion | Verification evidence |
|---|---|---|
| AC-001 | The requirements document defines the three source types and all requested domain transaction types | Document review |
| AC-002 | Finance, Retail, and Telecom semantics remain distinct and no amount is automatically classified as revenue | Rule review and representative test cases |
| AC-003 | Full load mode can load a fixed synthetic source successfully and produce a run audit | Executed test, run record, and reconciliation output |
| AC-004 | Incremental load mode processes a bounded new dataset and persists an advancing watermark | Before/after run and audit evidence |
| AC-005 | Re-running the same bounded input produces no net duplicate target records and yields the same reconciled result | Repeat-run test |
| AC-006 | A source with a valid new record and a duplicate record correctly adds or updates the record and classifies the duplicate separately | Unit or integration test |
| AC-007 | Invalid mandatory, type, key, or domain rule values are rejected and written to quarantine with rule identifiers | Rejection report |
| AC-008 | A source-to-target count discrepancy of at least one record is detected and run status becomes reconciliation_failed | Negative reconciliation test |
| AC-009 | An amount discrepancy produces a reconciliation difference; the run does not advance the high watermark | Negative reconciliation test |
| AC-010 | A file or API extraction interruption can be retried without a net duplicate load | Retry test |
| AC-011 | A late-arriving record older than the current watermark is accepted during replay or overlap processing | Replay test |
| AC-012 | A missing dimension reference remains unresolved and is not assigned an incorrect key | Unresolved-reference test |
| AC-013 | When an unresolved dimension is restored and rematched, source facts retain their original values and the audit records the rematch | Rematch test |
| AC-014 | A source schema addition, removal, or incompatible type change is detected before incompatible target loading | Contract test |
| AC-015 | Audit records include run identifier, source, mode, status, boundaries, counts, and reconciliation outcome | Audit record inspection |
| AC-016 | A successful, failed, and retry run can be distinguished through audit and structured log evidence | Run-log test |
| AC-017 | All synthetic data and fixtures contain no real credentials or confidential values | Repository and configuration inspection |
| AC-018 | Source onboarding metadata can be validated and can define mappings and reconciliation without hardcoded source behavior | Configuration validation test |
| AC-019 | Finance is implemented and accepted before Retail and Telecom acceptance work begins | Milestone evidence |
| AC-020 | Retail and Telecom preserve domain-specific transaction meaning in accepted and reconciled outputs | Domain test suites |
| AC-021 | Upstream prerequisites block downstream dbt or reporting jobs until ingestion and reconciliation complete successfully | Airflow dependency and run evidence |
| AC-022 | Daily and weekly schedules, explicit schedules, and on-demand runs can execute from metadata or approved operator actions | Scheduler and on-demand test |
| AC-023 | A second run overlapping the same source and effective range is rejected or queued, while independent ranges remain eligible | Concurrency control test |
| AC-024 | Controlled backfill and date-range replay retain run history and do not implicitly advance the normal incremental watermark | Backfill audit evidence |
| AC-025 | Missing and delayed partner files generate the configured missing or delayed state and operational alert record | Partner-file arrival test |
| AC-026 | Synthetic benchmark runs complete reproducibly at 10,000, 100,000, and 1,000,000 records and publish batch size and elapsed-time evidence | Benchmark report |
| AC-027 | Alerts exist for pipeline failures, missing files, data-integrity issues, and reconciliation failures with run context | Alert-record tests |
| AC-028 | Streamlit displays operational run status and Finance, Retail, and Telecom domain views | Interface inspection and data test |
| AC-029 | GitHub Actions runs code-quality checks and unit and applicable integration tests for pull requests and the default branch | CI workflow run |
| AC-030 | A target record can be traced to its source key, source location or request, run, validation result, and target key | Lineage report or test |
| AC-031 | Amount reconciliation uses decimal arithmetic and does not report a difference or match incorrectly for configured currency precision | Precision test |
| AC-032 | A target load, audit state, and watermark update either complete as one recovery-safe outcome or leave no visible partial success that advances downstream state | Transaction-recovery test |
| AC-033 | Reconciliation reports inserted, updated, unchanged, rejected, duplicate, stale, superseded, conflicting_payload, and target counts without losing source or accepted totals | Reconciliation report test |
| AC-034 | A linked retail return and refund cannot apply the same reversal amount twice to net sales or gross activity | Retail test cases |
| AC-035 | Apache Airflow, dbt Core, PostgreSQL, Docker Compose, Streamlit, and GitHub Actions are identified as the required platform components | Architecture and configuration review |
| AC-036 | A publication rollback leaves published warehouse and watermark state unchanged and records failure audit information separately | Publication failure test |
| AC-037 | Streamlit business dashboards expose only successfully published warehouse state | Dashboard source review |
| AC-038 | Stale, superseded, duplicate and conflicting_payload records remain separate and cannot be counted as inserted or updated | Revision classification test |
| AC-039 | A nonzero Finance transfer produces one transaction fact and two balanced ledger effects | Finance ledger test |
| AC-040 | One failed publication attempt produces exactly one failure audit record and cannot create mismatched run/attempt evidence | Publication failure test |
| AC-041 | Matching committed publication evidence confirms the prior atomic outcome and prevents duplicate retry publication or a second watermark advancement | Recovery test |
| AC-042 | Incremental extraction uses deterministic `(updated_at, transaction_id)` ordering and inclusive overlap timestamps | Cursor test |
| AC-043 | Key -1 is present for every applicable unknown dimension and normal identity values remain positive | Dimension DDL/test |
| AC-044 | Revised transactions replace obsolete ledger effects atomically and preserve deterministic ledger effect identity | Revision ledger test |
| AC-045 | SCD Type 2 rows prohibit overlapping validity intervals and allow exactly one current row per scoped natural key | SCD constraint test |
| AC-046 | A valid zero-value Finance transaction, including a zero transfer, is stored once in `fact_transactions`, produces no ledger rows, reconciles with an expected ledger count of zero, and produces no missing-ledger alert | Finance zero-value integration test |
| AC-047 | Repeated mapping of the same non-UUID identifier tuple and mapping version yields the same UUIDv5; representative tuples differing by domain, source system, entity type, or identifier yield distinct UUIDs; original identifiers remain queryable; a simulated different-input collision is quarantined and alerted without overwrite | Identifier mapping and simulated-collision test |
| AC-048 | Every raw occurrence is retained and classified once as `selected`, `new`, `newer_revision`, `identical_revision`, `duplicate`, `stale_revision`, `superseded_revision`, `conflicting_payload`, or `rejected`; canonical `(run, source system, transaction key, revision)` uniqueness remains enforced | Occurrence classification integration test |
| AC-049 | After an uncertain publication outcome, only fully matching immutable committed evidence on the primary establishes success; timestamps or run status alone do not trigger recovery success | Publication recovery test |
| AC-050 | Aggregate and record-level reconciliation rows coexist for nullable currency/key/revision scopes; duplicate scope identities are rejected; monetary rows require one currency, exact signed difference, and nonnegative tolerance | Reconciliation constraint test |
| AC-051 | Lineage distinguishes multiple ledger effects and target row versions while preventing duplicate lineage for the same target version, including NULL versions | Lineage constraint test |
| AC-052 | A stale acquired-lock metadata row does not block a new owner that first acquires the session advisory lock; an active holder cannot have its metadata released by timeout or PID inference | Concurrency recovery test |
| AC-053 | Partial or reversed timestamp/UUID cursor pairs and source/run ownership mismatches are rejected; complete bounds are ordered | Cursor and FK integration test |
| AC-054 | Terminal working-data cleanup removes only run-scoped staging rows and leaves raw occurrences, published facts, lineage, reconciliation, and publication evidence intact | Cleanup integration test |

Acceptance criteria shall be implemented in pytest or integration test evidence
as the corresponding milestones provide executable functionality. A document
review or configuration inspection alone shall not be treated as a passing
runtime or data-quality test.

## 16. Project Scope and Out-of-Scope Functionality

### 16.1 In Scope

- synthetic source data for Finance, Retail, and Telecom;
- Finance-first implementation;
- full and incremental ingestion;
- metadata-driven source configuration;
- raw landing and transformation staging;
- validation, quarantine, and reprocessing;
- duplicate prevention and idempotency;
- reconciliation and audit;
- late arrivals and missing-dimension handling;
- retry and recovery;
- SCD Type 1 and Type 2 patterns where applicable;
- pytest unit and integration coverage;
- Apache Airflow orchestration and dependency management;
- dbt Core SQL transformations and dimensional modeling;
- PostgreSQL target warehouse and reconciliation;
- Docker Compose local infrastructure;
- Streamlit operational and domain dashboards;
- GitHub Actions code-quality and test automation;
- partner-file schedule and missing/delayed-file handling;
- backfill, replay, concurrency control, and batch processing;
- currency-aware reconciliation and record-level lineage;
- measurable local synthetic benchmark workloads;
- operational run records and structured logging;
- professional repository documentation.

### 16.2 Out of Scope

- real production data or employer/confidential data;
- real bank, card, retail partner, or telecom integrations;
- paid cloud hosting or external paid APIs;
- public database exposure;
- guaranteed production throughput or uptime;
- guaranteed regulatory compliance certification;
- real-money financial processing;
- real tax, accounting, or revenue recognition decisions;
- enterprise identity and access management;
- enterprise service-level monitoring or alerting;
- production disaster recovery;
- real-time event streaming;
- machine learning or predictive analytics;
- autonomous correction of quarantined records;
- production-grade Kubernetes infrastructure;
- unsupported general-purpose data connectors.

Simulated workloads may demonstrate software behavior, record throughput,
retries, and failure handling on local infrastructure. They do not establish
real-world scale, latency, availability, or cost.

## 17. Assumptions and Constraints

1. PostgreSQL is the target warehouse database, and SQLAlchemy is used for
   Python database access unless an approved milestone changes the design.
2. Source-specific synthetic datasets will have documented schemas and stable
   identifiers.
3. Finance is implemented before Retail and Telecom.
4. Shared framework behavior is reused across domains; domain rules remain
   explicit and separate.
5. Local Docker or Python services are sufficient for development and test
   demonstration.
6. External dependencies and package versions will be selected and pinned in
   later implementation milestones.
7. Apache Airflow is the required orchestration platform, and dbt Core is the
   required SQL transformation and dimensional modeling framework.
8. The initial Finance source uses UUID transaction IDs and BIGINT revisions.
9. Incremental Finance extraction uses `(updated_at, transaction_id)`.
10. Initial concurrency is one active run per source; range-level concurrency is deferred.
11. Abandoned and successful working data use 7-day and 24-hour defaults respectively.
8. Reconciliation tolerances and overlap windows will be configured per source
   after source contracts are finalized.
9. Data retention is configurable and may initially be represented as a
   documented local policy rather than a production governance service.
10. PostgreSQL is the target warehouse, Docker Compose provides local
    infrastructure, Streamlit provides operations and analytics interfaces,
    and GitHub Actions provides automated code-quality and test workflows.

The shared identifier contract preserves Finance UUIDs and defines UUIDv5
mapping for future non-UUID Retail and Telecom identifiers. It is a design
baseline only; Retail and Telecom ingestion remains out of scope until their
later milestones.

## 18. Approved Platform Baseline

The completed project shall use the following required platform components:

| Component | Requirement role |
|---|---|
| Apache Airflow | Daily, weekly, scheduled, and on-demand orchestration; dependencies, retries, backfill, and concurrency control |
| dbt Core | SQL staging, intermediate transformations, dimensional models, and data-quality tests |
| PostgreSQL | Target data warehouse and reconciliation state |
| Docker Compose | Local infrastructure for repeatable development and benchmark environments |
| Streamlit | Operational monitoring and Finance, Retail, and Telecom business dashboards |
| GitHub Actions | Automated code-quality checks and pytest/dbt validation |

This platform baseline applies to the completed project. No external paid
service is required. Docker Compose is the local infrastructure standard,
while any future production deployment requires a separate approved
architecture milestone.
