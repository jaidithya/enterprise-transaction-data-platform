# High-Level Technical Architecture

## 1. Purpose

This document defines the Milestone 3 technical architecture for the Enterprise
Transaction Data Platform. It implements the approved baseline in
[business-requirements.md](../business-requirements.md) as a local, synthetic,
production-style platform.

## 2. Architecture Goals

- Finance-first, domain-agnostic ingestion.
- Metadata-driven onboarding for database, CSV, REST, and JSON sources.
- Preserved domain semantics rather than treating every amount as revenue.
- Idempotent full and incremental loads.
- Recovery-safe audit, reconciliation, and watermark behavior.
- PostgreSQL as the target warehouse.
- dbt Core for SQL transformations and dimensional modeling.
- Apache Airflow for orchestration and scheduling.
- Docker Compose for local infrastructure.
- Streamlit for operations and business dashboards.

## 3. Logical Architecture

```mermaid
flowchart LR
    subgraph Sources
        F[Finance PostgreSQL]
        R[Retail CSV Partners]
        T[Telecom REST and JSON]
    end

    subgraph Ingestion["Python + Airflow"]
        C[Reusable Connectors]
        V[Contract and Validation]
        L[Raw Landing]
        Q[Quarantine]
        X[Canonical Transaction Contract]
        A[Run and Lineage Auditing]
    end

    subgraph Warehouse["PostgreSQL Data Warehouse"]
        RAW[raw schema]
        STG[staging schema]
        INT[intermediate schema]
        WH[warehouse schema]
        OPS[ops schema]
    end

    subgraph Transform
        DBT[dbt Core]
    end

    subgraph Experience
        UI[Streamlit]
    end

    F --> C
    R --> C
    T --> C
    C --> V
    V -->|accepted| L
    V -->|rejected| Q
    L --> RAW
    Q --> OPS
    RAW --> DBT
    DBT --> STG
    STG --> INT
    INT --> WH
    X --> STG
    A --> OPS
    WH --> UI
    OPS --> UI
```

## 4. Component Responsibilities

| Component | Responsibility |
|---|---|
| Apache Airflow | Schedule, dependency management, retries, backfill, concurrency, and task orchestration |
| Python ingestion framework | Source discovery, extraction, batching, contract validation, duplicate handling, and landing |
| Connector implementations | Relational SQL, CSV, REST, and JSON-specific extraction |
| YAML configuration | Source, mappings, schedules, dependencies, validation, load mode, and reconciliation metadata |
| PostgreSQL source database | Separate synthetic Finance source only |
| PostgreSQL warehouse | All target data and operational control state |
| dbt Core | Raw/staging transformations, intermediate models, dimensions, facts, and dbt tests |
| Streamlit | Read-only operational and domain-specific dashboards |
| GitHub Actions | Formatting, linting, unit tests, integration tests, and dbt validation |

## 5. End-to-End Data Flow

1. Airflow resolves source configuration and checks upstream dependencies.
2. Airflow checks for overlapping source/range executions.
3. The Python runner creates or resumes a run in `ops`.
4. The connector extracts a bounded batch and records extracted counts.
5. Raw physical occurrences are persisted with source, run, canonical key,
   original identifier, and occurrence lineage.
6. Contract validation classifies each occurrence independently of canonical
   source-key/revision uniqueness.
7. Accepted records are normalized into the canonical transaction contract.
8. A PostgreSQL load applies insert/update/unchanged decisions idempotently.
9. dbt validates and transforms staging/intermediate records into warehouse models.
10. Reconciliation compares extracted, landed, accepted, rejected, target, and
    dbt model counts and amounts; zero-value Finance events remain transaction
    facts and expect no ledger effects.
11. Successful reconciliation completes the run; failed reconciliation leaves
    the run recoverable and prevents watermark advancement.
12. Streamlit reads run, alert, lineage, reconciliation, and warehouse views.

## 5.1 Published and Working Data Boundary

Python and dbt use run-scoped working data. They shall not update published
warehouse dimensions or facts directly.

The target publication model is:

1. Python creates raw and canonical staging working records.
2. dbt reads staging and writes only run-scoped working warehouse models.
3. Reconciliation validates working counts and amounts.
4. A final PostgreSQL publication transaction:
   - validates the run state;
   - verifies the dedicated source advisory lock remains owned;
   - rechecks reconciliation and dbt tests;
   - rechecks source revision precedence;
   - applies dimensions and facts;
   - records the successful reconciliation and audit state;
   - advances the incremental watermark only for normal incremental runs;
   - writes immutable committed publication evidence;
   - marks the run `published`.
5. Business reporting switches to the newly published data in the same
   publication transaction or through a versioned view.
6. A failed publication rolls back target publication, audit completion, and
   watermark advancement. Failure audit is written by a separate transaction
   after rollback.

   After an uncertain commit, recovery checks matching committed evidence on the
   primary and validates its run, attempt, reconciliation, cursor, watermark, and
   count fields. Near-commit timestamps and run status alone do not establish
   success.

Streamlit business dashboards read only explicitly published views in
`warehouse` or later `marts`. Operational pages may read `ops` for failed run,
quarantine, alert, and lineage information.

## 6. Deployment Boundaries

The local environment will use Docker Compose for repeatable infrastructure.
Application dependencies are separated from the Airflow environment where
required. PostgreSQL source and target services are separate. The target
database is not exposed outside the local Compose network.

No cloud or paid service is part of this design. External scheduling, secrets,
observability, or production infrastructure remains out of scope.

## 7. Milestone Implementation Order

1. Shared interfaces and Finance relational ingestion.
2. Canonical contract and Finance warehouse models.
3. Audit, reconciliation, quarantine, lineage, retry, and incremental control.
4. Airflow Finance scheduling and Docker Compose baseline.
5. Streamlit operational and Finance dashboards.
6. CSV and JSON/REST connectors for Retail and Telecom.
7. Domain transformations and dashboards, followed by dbt test expansion.

## 8. Requirements Alignment

Key alignment:

- BR-001 through BR-007: common lifecycle with preserved semantics.
- FR-001 through FR-018: full/incremental loads and shared processing.
- FR-072 through FR-093: orchestration, scheduling, recovery, consistency, and
  operational behavior.
- NFR-028 through NFR-039: required platform components and benchmark reporting.
- REC-001 through REC-020: reconciliation and record accounting.
