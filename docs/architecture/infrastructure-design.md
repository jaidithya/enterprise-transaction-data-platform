# Docker Compose and Local Infrastructure Design

## 1. Local Topology

```mermaid
flowchart LR
    subgraph Compose["Docker Compose Local Network"]
        FS[finance-source-postgres]
        TW[target-warehouse-postgres]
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
| `finance-source-postgres` | Synthetic Finance source database |
| `target-warehouse-postgres` | Warehouse and `ops` control state |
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

This is an estimate pending local measurement, not a performance guarantee:

| Resource | Initial baseline |
|---|---|
| Windows laptop RAM | 16 GB total, with 8 GB allocated to Docker Desktop |
| CPU | 4 logical CPUs allocated to Docker Desktop |
| Disk | 30 GB available SSD initially, more for 1 million-row benchmark and replay |
| Swap | 2-4 GB WSL2 swap |
| PostgreSQL memory | 512 MB to 1 GB per database, shared only for development |
| Airflow | LocalExecutor with 2-4 parallel tasks |
| Streamlit | 256-512 MB |

The 1 million-record benchmark shall not run concurrently with full Airflow,
source/target databases and repeated dbt builds by default. Docker Compose
resource limits shall be conservative and shall be tunable. Windows/WSL memory
is constrained by Docker Desktop settings, not by application claims.
