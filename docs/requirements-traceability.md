# Requirements Traceability Matrix

## 1. Purpose

This matrix maps approved Milestone 2 requirement identifiers to the Milestone
3 design documents and future verification artifacts.

## 2. Business and Functional Requirements

| Requirement | Design coverage | Verification target |
|---|---|---|
| BR-001, BR-006, FR-006, FR-034 | HLD component boundaries; configuration design | Connector onboarding test |
| BR-002, FR-008, REC-019, NFR-025 | Raw, canonical, ops lineage design | Lineage record test |
| BR-003, FR-023, FR-038 to FR-045 | Idempotency and target key design | Repeat-load integration test |
| BR-004, FR-064 to FR-071, FR-091 to FR-093 | State machine and retry/recovery design | Failure/recovery test |
| BR-005, REC-001 to REC-020 | Reconciliation and control table design | Reconciliation test |
| BR-007, DQ-FIN-001 to DQ-FIN-006 | Finance fact semantics and mapping | Finance domain test |
| FR-001, FR-019 | Full-load design | Full-load integration test |
| FR-002, FR-020 to FR-028 | Incremental boundary and tie-breaker design | Incremental overlap test |
| FR-003 to FR-005 | HLD source component boundaries | Connector tests |
| FR-010 to FR-011, DQ-009 | Quarantine and reprocessing design | Quarantine/reprocessing test |
| FR-012, FR-037 | Configuration/schema validation | Contract drift test |
| FR-017, DQ and data model SCD design | SCD 1/2 design | Dimension history test |
| FR-072 to FR-083 | Airflow, metadata scheduling, and backfill design | DAG dependency/concurrency test |
| FR-084 to FR-090 | Streamlit and alert design | Dashboard and alert test |
| FR-097 | UUIDv5 shared identifier contract; native Finance UUID preservation | Identifier normalization, retry consistency, and collision handling test |
| FR-098, FR-013, DQ-008 | Occurrence-level classification separate from canonical revision uniqueness | Raw occurrence classification test |

## 3. Data Quality and Reconciliation

| Requirement | Design coverage | Verification target |
|---|---|---|
| DQ-001 to DQ-012 | Canonical contract and validation | Unit validation suite |
| DQ-013 to DQ-015 | Decimal and currency design | Precision/currency test |
| DQ-FIN-001 to DQ-FIN-006 | Finance mapping and fact grain | Finance semantics test |
| DQ-FIN-007 | Zero-value Finance transaction and ledger semantics | Zero-value transaction/ledger reconciliation test |
| DQ-018 | UUIDv5 collision handling | Simulated identifier collision test |
| DQ-RTL-001 to DQ-RTL-007 | Retail fact preparation rules | Retail reversal test |
| DQ-TEL-001 to DQ-TEL-005 | Telecom canonical extension readiness | Telecom domain test |
| REC-001 to REC-003 | Extract/land/accept/load reconciliation | Pipeline reconciliation test |
| REC-004 | Count reconciliation | Count report test |
| REC-005, REC-015 to REC-016 | Decimal/currency reconciliation | Amount precision test |
| REC-013 | Insert/update/unchanged/rejected/duplicate accounting | Reconciliation accounting test |
| REC-017 to REC-018 | State machine and recovery-safe transaction design | Partial-failure test |
| REC-019 | Source-to-target lineage design | Lineage report test |
| REC-020 | Retail linked reversal design | Double-count test |
| REC-027, REC-006, REC-023 | Zero-value transaction fact count and zero expected ledger effects | Finance zero-value reconciliation test |

## 4. Non-Functional Requirements

| Requirement | Design coverage | Verification target |
|---|---|---|
| NFR-001 | Python 3.12 runtime | CI interpreter check |
| NFR-002 | Parameterized SQL | Static code test |
| NFR-003, NFR-018 to NFR-024 | Environment and secret design | Configuration/security review |
| NFR-004 | Synthetic-only source/baseline | Fixture review |
| NFR-005, FR-059 to FR-060 | Structured logging design | Log-format test |
| NFR-006, NFR-007 | Shared connector and configuration design | Reusable framework test |
| NFR-008 | Run/source log context | Log context test |
| NFR-028 | PostgreSQL target | Infrastructure review |
| NFR-029 | dbt Core architecture | dbt parse/test run |
| NFR-030 | Docker Compose topology | Compose startup check |
| NFR-031 | Streamlit architecture | Dashboard smoke test |
| NFR-032 to NFR-035 | GitHub Actions and alerts | CI and alert tests |
| NFR-036 to NFR-039 | Local benchmark design | 10K/100K/1M benchmark report |

## 5. Acceptance Criteria

| Acceptance | Design evidence |
|---|---|
| AC-001 to AC-002 | HLD and domain mapping |
| AC-003 to AC-005 | Full/incremental state and idempotency design |
| AC-006 to AC-007 | Duplicate and quarantine design |
| AC-008 to AC-009 | Reconciliation and watermark design |
| AC-010 to AC-014 | Recovery, late data, dimensions, and contract design |
| AC-015 to AC-018 | Audit, logs, configuration, and security design |
| AC-019 to AC-020 | Finance-first implementation and domain semantics |
| AC-021 to AC-024 | Airflow dependencies, schedules, locking, backfill |
| AC-025 | CSV file tracking and missing/delayed alerts |
| AC-026 | Benchmark architecture and report fields |
| AC-027 | Alert control design |
| AC-028 | Streamlit architecture |
| AC-029 | GitHub Actions design |
| AC-030 | Lineage design |
| AC-031 | Decimal/currency design |
| AC-032 | Target/audit/watermark state machine |
| AC-033 | Reconciliation result accounting |
| AC-034 | Retail return/refund fact rules |
| AC-035 | Approved platform baseline |
| AC-036 | Publication rollback and separate failure audit |
| AC-037 | Published-only Streamlit business reporting |
| AC-038 | Mutually exclusive revision classifications |
| AC-039 | Finance transaction/ledger grain |
| AC-040 to AC-045 | Publication, cursor, unknown dimension, ledger revision and SCD integrity |
| AC-040 | Publication attempt failure audit |
| AC-041 | Committed evidence recovery |
| AC-042 | Incremental overlap boundaries |
| AC-043 | Unknown dimension initialization |
| AC-044 | Revised ledger replacement |
| AC-045 | SCD Type 2 constraints |
| AC-046 | Zero-value Finance transaction fact with no ledger row or false missing-ledger alert |
| AC-047 | Stable UUIDv5 mapping, original identifier retention, and collision rejection |
| AC-048 | Per-occurrence classification and preserved canonical revision uniqueness |
| AC-049 | Immutable evidence-based uncertain-commit recovery |
| AC-050 | Aggregate/record reconciliation uniqueness and amount constraints |
| AC-051 | Lineage uniqueness across ledger effects and target versions |
| AC-052 | Advisory-lock-first recovery from stale persistent lock metadata |
| AC-053 | Cursor pair, ordering, and run/source ownership constraints |
| AC-054 | Working-data cleanup preserves raw, audit, lineage, and published rows |

## 6. Traceability Maintenance

When a future milestone adds implementation:

1. link code, dbt model, DAG, test, or dashboard artifact to its requirement IDs;
2. record actual verification evidence;
3. mark only executed tests as passed;
4. preserve baseline IDs rather than renaming approved requirements.

## 7. Revised Design Additions

| Design topic | Requirement mapping | Additional verification |
|---|---|---|
| Fact and ledger grain | DQ-FIN-002 to DQ-FIN-006, REC-006 | Transfer fact and ledger balance test |
| Publication barrier | REC-017, REC-018, FR-091 to FR-093 | dbt-failure visibility test |
| Revision precedence | FR-038 to FR-045, DQ-008 | stale/conflict revision test |
| Reconciliation split | REC-001 to REC-020 | numeric reconciliation test cases |
| SCD/rematching | FR-046 to FR-053, FR-050 | effective-time rematch test |
| Airflow/local execution | FR-072 to FR-083 | DAG dependency and retry test |
| Source advisory lock | FR-077 to FR-078 | overlapping-run lock test |
| Publication attempt evidence | REC-017, REC-018, REC-025 | commit/rollback/recovery test |
| Incremental overlap cursor | FR-020 to FR-028, REC-026 | timestamp/UUID boundary test |
| Unknown dimensions and rematch | FR-048 to FR-051 | unknown-key/rematch test |
| Deterministic ledger effects | FR-095, DQ-FIN-002 to DQ-FIN-006 | revised ledger replacement test |
| SCD Type 2 integrity | FR-096, FR-052 to FR-053 | overlap/current-row test |
| Complete physical warehouse dictionary | FR-008, FR-020 to FR-028, FR-038 to FR-053, FR-097 to FR-098, REC-001 to REC-027, NFR-028, AC-040 to AC-054 | PostgreSQL schema inventory and constraint tests |
| Zero-value Finance events | DQ-FIN-007, REC-006, REC-023, REC-027 | Zero-value fact/ledger reconciliation case |
| Shared UUIDv5 source identifier contract | FR-097, DQ-018, NFR-025 | Stable namespace, normalization, retry, and simulated-collision cases |
| Raw occurrence classification | FR-013, FR-098, DQ-008, REC-021 | Multiple physical occurrences with one canonical revision key |
| Scope-specific reconciliation uniqueness | REC-009, REC-014, REC-015, AC-050 | Aggregate and record-level rows with NULL currency/key contexts |
| Evidence-based uncertain publication recovery | REC-017, REC-025, FR-093, AC-049 | Matching, missing, and mismatched committed evidence cases |
| Stale lock metadata recovery | REC-024, FR-077 to FR-078, AC-052 | Session-lock ownership and stale metadata recovery |
| Cursor pair and source ownership integrity | FR-020 to FR-028, REC-026, AC-053 | Pair-nullability, tuple-order, and composite-FK checks |
| Safe run-scoped cleanup | NFR-040 to NFR-043, AC-054 | Terminal working cleanup with audit and publication retention |

## 8. BRD 1.2 Amendment Summary

The approved BRD is now **Version 1.2**. The requested amendments are recorded
in the BRD Document Control, Reconciliation, Acceptance Criteria, and
Scope/Assumptions sections:

1. `stale`, `superseded`, and `conflicting_payload` are separate mutually
   exclusive reconciliation classes.
2. Business reporting is restricted to successfully published warehouse state.
3. Finance transaction facts and account-level ledger facts are separate.
4. Same-source range-level concurrency is deferred; initial concurrency is one
   active processing run per source.
5. Valid zero-value Finance events remain transaction facts and produce no
   ledger effects.
6. Non-UUID Retail and Telecom identifiers use the documented fixed UUIDv5
   namespace while preserving original identifiers; Finance UUIDs remain native.
7. Raw occurrence classifications are separate from canonical revision
   uniqueness, and uncertain publication recovery relies on immutable evidence.

No existing identifier was removed or silently renumbered.
