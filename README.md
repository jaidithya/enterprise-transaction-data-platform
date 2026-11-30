# Enterprise Transaction Data Platform

> **Project status: Under development.** This repository currently contains the
> initial project skeleton. ETL pipelines, database objects, dbt models, Airflow
> DAGs, and dashboard functionality have not yet been implemented.

## Objective

Build a production-style, metadata-driven ETL/ELT platform that can ingest,
validate, transform, reconcile, and report on synthetic transaction data across
multiple business domains. The platform is designed to demonstrate practical
enterprise data-engineering patterns while reusing core ingestion capabilities
and preserving each domain's distinct business rules.

## Planned Architecture

The planned data flow is:

1. **Source systems:** CSV files, JSON files, REST APIs, and relational
   databases.
2. **Raw landing:** Preserve incoming source records for traceability.
3. **Staging:** Standardize and validate source data.
4. **Transformation:** Apply reusable and domain-specific business rules.
5. **Enterprise data warehouse:** Organize curated data for analytical use.
6. **Data quality and reconciliation:** Check keys, types, business rules,
   record counts, and transaction amounts; quarantine rejected records for
   review and reprocessing.
7. **Analytics and reporting:** Provide downstream models and a planned
   Streamlit dashboard.
8. **Audit and monitoring:** Track pipeline runs, record counts, outcomes, and
   recovery activity.

The design will support full and incremental loads, watermark-based processing,
idempotent execution, late-arriving data, schema-change detection, retries,
recovery, and slowly changing dimensions where appropriate.

## Technology Stack

- Python 3.12
- PostgreSQL and SQLAlchemy
- SQL and dbt Core
- Apache Airflow
- Docker and Docker Compose
- YAML configuration
- pytest
- GitHub Actions
- Streamlit
- Git and GitHub

Dependency versions and installation instructions will be added after the
compatible package set has been selected and verified.

## Supported Business Domains

- **Finance:** Deposits, withdrawals, transfers, and payments
- **Retail:** Purchases, returns, and refunds
- **Telecom:** Billing, recharges, and subscription payments

Finance is planned first, followed by Retail and Telecom. Shared ingestion
infrastructure will be reused, but transaction semantics remain domain-specific:
transaction amounts must not be treated as revenue by default.

## Repository Structure

```text
.
├── .github/
│   ├── copilot-instructions.md
│   └── workflows/            # CI workflows
├── airflow/dags/             # Planned Airflow orchestration
├── config/domains/            # Domain and source configuration
├── dashboard/                 # Planned Streamlit application
├── data/
│   ├── synthetic/             # Synthetic development data only
│   ├── raw/                   # Local raw landing data
│   └── rejected/              # Quarantined records
├── dbt/
│   ├── models/
│   │   ├── staging/
│   │   ├── intermediate/
│   │   └── marts/
│   ├── snapshots/
│   └── tests/
├── docs/
│   ├── architecture/
│   ├── mappings/
│   └── runbooks/
├── sql/
│   ├── ddl/
│   └── dml/
├── src/
│   ├── audit/
│   ├── database/
│   ├── ingestion/
│   ├── transformation/
│   ├── utils/
│   └── validation/
├── tests/
│   ├── integration/
│   └── unit/
├── .env.example
├── pyproject.toml
└── requirements.txt
```

The listed implementation areas are placeholders at this milestone; their
presence does not imply that pipeline logic or infrastructure is available.

## Local PostgreSQL Infrastructure

Milestone 4 provides two independent PostgreSQL 16 containers:

| Service | Database | Host port | Container hostname and port |
|---|---|---|---|
| `finance-source` | `finance_source` | `127.0.0.1:15433` | `finance-source:5432` |
| `warehouse-db` | `transaction_warehouse` | `127.0.0.1:15434` | `warehouse-db:5432` |

Copy `.env.example` to `.env`, replace placeholder passwords, and follow
[Local Infrastructure Setup](docs/runbooks/local-infrastructure-setup.md).
Never commit `.env`; the repository already excludes `.env` and `.env.*`
except `.env.example`.

The database ports are loopback-only. The containers communicate over a
dedicated Compose network. Named volumes persist both databases, and no
database tables or executable SQL are created by this infrastructure milestone.

### Milestone 4 Runtime Validation

The Docker infrastructure implementation and runtime validation are complete.
Git commit and push remain pending.

Verified results:

- Docker Compose: v2.31.0-desktop.2
- WSL2: running
- Host: 8 logical CPUs and 15.74 GB physical RAM
- Docker: 8 CPUs and approximately 7.63 GiB RAM
- Initial free disk: 32.75 GB
- Latest free disk: 54.42 GB
- Image: `postgres:16-bookworm`
- Resolved PostgreSQL: 16.16
- Debian package: `16.16-1.pgdg12+1`
- Image ID: `cd0e9518bda5`
- Repository digest: `postgres@sha256:cd0e9518bda5f2ea667ff84d22795d089720c883f288e215d97ce57437e8ef37`
- Image size: 642 MB

Both containers are healthy and passed in-container database authentication
after startup and restart. Windows TCP connectivity passed on ports 15433 and
15434. This verifies network reachability, not authenticated SQL connectivity
directly from Windows.

The container CPU limit is 1 CPU and the memory limit is 768 MiB for each
PostgreSQL service. Point-in-time idle measurements were 30.69 MiB/0.03% CPU
for Finance and 29.88 MiB/0.08% CPU for Warehouse, totaling 60.57 MiB. These
are idle observations, not workload benchmark results.

Application-record persistence, least-privilege application roles, authenticated
SQL connectivity directly from Windows and executable schema SQL remain
outside Milestone 4.

## Development Roadmap

1. **Project initialization and repository skeleton** — establish project
   metadata, configuration examples, documentation, and directory structure.
2. **Finance foundation** — define synthetic source data and configuration-driven
   ingestion contracts.
3. **Core ingestion and persistence** — implement raw landing, incremental
   processing, idempotency, and database access.
4. **Transformation and warehouse models** — add staging and curated
   transformations, including appropriate history handling.
5. **Validation, reconciliation, and recovery** — implement quality checks,
   quarantine, audit, retry, and recovery behavior.
6. **Orchestration and observability** — add Airflow workflows and operational
   monitoring.
7. **Retail and Telecom expansion** — reuse the core framework while adding
   domain-specific semantics and rules.
8. **Analytics, CI, and operational documentation** — deliver reporting,
   automated checks, and runbooks.

Milestones will be implemented and validated incrementally. This project uses
synthetic data only; confidential production data and unapproved paid services
are out of scope.

## Development Standards

Contributions should use modular, maintainable Python with type hints and
meaningful docstrings, follow PEP 8, use structured logging and parameterized
SQL, keep business logic separate from infrastructure, and prefer
configuration-driven mappings over hardcoded source and target definitions.
Tests and documentation should describe actual behavior and results.
