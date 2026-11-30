# Docker Compose and Local Infrastructure Design

## 1. Local Topology

```mermaid
flowchart LR
    subgraph Compose["Docker Compose Local Network"]
        FS[finance-source]
        TW[warehouse-db]
        AF[airflow-webserver-scheduler]
        ST[streamlit]
    end

        AF -->|ingestion virtualenv| FS
        AF -->|ingestion virtualenv| TW
        AF -->|dbt virtualenv| TW
    AF --> TW
    ST --> TW
```

The source and target services use separate containers and separate credentials.
No database port is published outside the Docker network unless explicitly
needed for local administration. Streamlit may expose only a loopback-bound
local port.

## 2. Required Services

| Service | Proposed role |
|---|---|
| `finance-source` | Synthetic Finance source database, published on loopback port 15433 |
| `warehouse-db` | Warehouse and `ops` control state, published on loopback port 15434 |
| `airflow` | Scheduler and DAG execution |
| `airflow-postgres` | Local Airflow metadata database |
| `airflow` ingestion virtualenv | Reusable Python runner/connectors |
| `airflow` dbt virtualenv | SQL transformations and dbt test execution |
| `streamlit` | Operational and business interface |

Airflow and application dependencies remain isolated where their package
versions differ. Docker Compose health checks and named volumes are recommended.

## 3. Configuration and Secrets

Local environment variables are documented in `.env.example`, for example:

- target, source, and Airflow database references;
- database users/passwords;
- timezone;
- Airflow executor and data path;
- synthetic API base URL;
- local Streamlit settings.

The source and warehouse variables distinguish host connectivity from
container connectivity:

- host: `127.0.0.1:15433` and `127.0.0.1:15434`;
- container: `finance-source:5432` and `warehouse-db:5432`.

Host ports are configurable through `FINANCE_DB_HOST_PORT` and
`WAREHOUSE_DB_HOST_PORT` and default to 15433 and 15434.

Actual `.env` files remain excluded. Credentials are synthetic and least
privilege.

## 4. Airflow Design

The completed project should use a configurable DAG factory or metadata-driven
task generation rather than separate Finance, Retail, and Telecom ingestion
DAG logic for routine changes.

Task phases:

1. resolve configuration;
2. validate dependencies and source availability;
3. acquire range/source lock;
4. start or resume run;
5. extract and land data;
6. validate/quarantine;
7. canonical load;
8. run dbt;
9. reconcile;
10. complete audit/watermark or enter recovery state;
11. publish alert/status.

Schedules, retry limits, backoff, upstream dependencies, and downstream
dependencies come from metadata.

### 4.1 Concrete Local Execution Mechanism

The initial lightweight mechanism is Apache Airflow with `LocalExecutor` in
one Compose Airflow container. The container provides separate virtual
environments:

- `/opt/platform/.venv-ingestion` for Python 3.12 and SQLAlchemy;
- `/opt/platform/.venv-dbt` for dbt Core and PostgreSQL adapter;
- `/opt/platform/src` for shared connector and control code.

Airflow executes one protected run task using
`/opt/platform/.venv-ingestion/bin/python -m src.ingestion.runner`. That task:

1. opens a dedicated PostgreSQL session;
2. acquires the source session-level advisory lock;
3. runs ingestion and dbt through isolated virtual environments;
4. invokes dbt at `/opt/platform/.venv-dbt/bin/dbt` with a run-scoped target;
5. reconciles and opens publication on the lock-owning connection;
6. publishes and releases the lock.

Both virtual environments use a shared read-only configuration volume and direct
PostgreSQL network connections. No Docker socket or Docker daemon API is mounted.
Publication is prevented if the dedicated lock-owning connection is lost.

Application code is mounted read-only for local development. Configuration is
read from a dedicated volume or `/opt/platform/config`; credentials come from
Compose environment variables. The target/source PostgreSQL services are
reachable only through named Docker Compose networks. This mechanism is suitable
for one laptop. A later distributed executor may be selected separately.

## 5. Security

- separate Docker network;
- no public database binding;
- synthetic only;
- parameterized database access;
- read/write roles separated where practical;
- no payload containing secrets in logs;
- safe alert summaries;
- named volumes for local replay data.

## 6. Testing and CI

GitHub Actions performs:

- dependency and syntax validation;
- Python formatting/linting;
- pytest unit tests;
- integration tests with local PostgreSQL or controlled fixtures;
- dbt parse and test checks when infrastructure is available;
- YAML configuration validation.

CI does not deploy infrastructure or paid services.

## 7. Benchmarks

Proposed local synthetic workloads:

| Dataset | Purpose |
|---|---|
| 10,000 records | Fast functional/performance baseline |
| 100,000 records | Batch, validation, and dbt behavior |
| 1,000,000 records | Largest proposed local stress sample |

For each benchmark, record:

- dataset size;
- batch size;
- extraction and load elapsed time;
- dbt elapsed time;
- records extracted and target loaded;
- rejected and duplicate counts;
- hardware/container resources;
- software versions.

These measurements demonstrate local behavior only and do not establish
throughput, availability, or production capacity.

## 8. Estimated WSL2/Docker Desktop Baseline

Two baselines are documented below. The original estimate is retained for
historical planning; the measured values describe the validated laptop.

### Original Estimate

This was the pre-measurement planning estimate, not a performance guarantee:

| Resource | Initial baseline |
|---|---|
| Windows laptop RAM | 16 GB total, with 8 GB allocated to Docker Desktop |
| CPU | 4 logical CPUs allocated to Docker Desktop |
| Disk | 30 GB available SSD initially, more for 1 million-row benchmark and replay |
| Swap | 2-4 GB WSL2 swap |
| PostgreSQL memory | 512 MB to 1 GB per database, shared only for development |
| Airflow | LocalExecutor with 2-4 parallel tasks |
| Streamlit | 256-512 MB |

### Measured Environment

| Resource | Validated value |
|---|---|
| Windows host OS | WSL2 with Docker Desktop |
| Host logical CPUs | 8 |
| Host physical RAM | 15.74 GB |
| Docker Desktop CPUs | 8 |
| Docker Desktop memory | approximately 7.63 GiB |
| Available Windows disk | 32.75 GB at validation time |
| Docker Compose | v2.31.0 |
| Existing PostgreSQL listeners | Windows ports 5433 and 5434 |

Milestone 4 PostgreSQL containers use 15433 and 15434 for loopback host
bindings. Each container has a 1 CPU limit and 768 MiB memory limit, with
0.25 CPU and 256 MiB reservations. The two containers are limited to
approximately 1.5 GiB combined memory at their configured limits.

### Verified Runtime Results

The following are measured runtime results, not estimates or workload
benchmarks:

| Item | Verified result |
|---|---|
| Docker Compose | v2.31.0-desktop.2 |
| WSL2 | Running |
| Host | 8 logical CPUs, 15.74 GB physical RAM |
| Docker | 8 CPUs, approximately 7.63 GiB RAM |
| Initial free disk | 32.75 GB |
| Latest free disk | 54.42 GB |
| PostgreSQL image | `postgres:16-bookworm` |
| PostgreSQL | 16.16 |
| Debian package | `16.16-1.pgdg12+1` |
| Image ID | `cd0e9518bda5` |
| Repository digest | `postgres@sha256:cd0e9518bda5f2ea667ff84d22795d089720c883f288e215d97ce57437e8ef37` |
| Image size | 642 MB |

Both containers reached healthy status and passed in-container database
authentication. Windows TCP connectivity passed on 127.0.0.1:15433 and
127.0.0.1:15434. Authenticated SQL connectivity directly from Windows remains
pending.

The Finance and Warehouse containers each have verified 1 CPU and 768 MiB
memory limits. Point-in-time idle measurements were:

| Container | Idle memory | Idle CPU |
|---|---:|---:|
| finance-source | 30.69 MiB | 0.03% |
| warehouse-db | 29.88 MiB | 0.08% |
| Combined | 60.57 MiB | Not additive |

These measurements are not performance benchmarks.

The Finance and Warehouse named volumes retained their mounts and both
containers returned healthy after restart. Restart completion was 6.7 seconds;
volume mounts and in-container authentication passed after restart. Application
record persistence was not tested in this milestone. The Finance container exit
code was not independently captured.

The 1 million-record benchmark shall not run concurrently with full Airflow,
source/target databases and repeated dbt builds by default. Docker Compose
resource limits shall be conservative and shall be tunable. Windows/WSL memory
is constrained by Docker Desktop settings, not by application claims.

## 9. Milestone 4 Completion Status

Milestone 4 infrastructure implementation and runtime validation are complete.
Git commit and push remain pending.

Verified runtime and persistence items are summarized in the measured environment
table and runbook. Future database schema SQL is explicitly blocked by unresolved
items M-1 and M-2:

- M-1: publication failure audit design;
- M-2: exact database constraints and indexes.

Least-privilege application roles remain pending. Authenticated SQL connectivity
directly from Windows remains pending. Application-record persistence testing
was deferred until the database schema milestone.

The Finance container exit code was not independently captured. No application
records, database schemas or tables were created in Milestone 4.
