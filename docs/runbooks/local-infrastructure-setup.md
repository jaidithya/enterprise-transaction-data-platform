# Local Infrastructure Setup

## Scope

This runbook starts the two local PostgreSQL containers for Milestone 4:

- Finance source: `finance-source`
- Target warehouse: `warehouse-db`

This milestone creates no database schemas, tables, application code, dbt
models, Airflow DAGs or synthetic data.

Milestone 4 infrastructure implementation and runtime validation are complete.
Git commit and push remain pending.

## Measured Local Environment

- Windows host: WSL2 with Docker Desktop
- Host logical CPUs: 8
- Host physical RAM: 15.74 GB
- Docker Desktop CPUs: 8
- Docker Desktop memory: approximately 7.63 GiB
- Available Windows disk: 32.75 GB at validation time
- Docker Compose: v2.31.0
- Existing Windows PostgreSQL installations occupy ports 5433 and 5434

### Validated Runtime Summary

The following runtime results have been measured and are not estimates:

- Docker Compose: v2.31.0-desktop.2
- WSL2: running
- Host: 8 logical CPUs and 15.74 GB physical RAM
- Docker: 8 CPUs and approximately 7.63 GiB RAM
- Initial free disk: 32.75 GB
- Latest free disk: 54.42 GB
- PostgreSQL image: `postgres:16-bookworm`
- Resolved PostgreSQL: 16.16
- Debian package: `16.16-1.pgdg12+1`
- Image ID: `cd0e9518bda5`
- Repository digest: `postgres@sha256:cd0e9518bda5f2ea667ff84d22795d089720c883f288e215d97ce57437e8ef37`
- Image size: 642 MB

Ports 15433 and 15434 were selected because they are separate from the existing
Windows PostgreSQL listeners and the user-validated 15433/15434 TCP ranges had
no active listeners.

## Original Resource Estimate

The earlier design estimate used 16 GB host RAM, 8 GB Docker allocation,
4 logical Docker CPUs and 30 GB disk. It remains a planning estimate, while
the measured environment above is the current laptop baseline.

## Prerequisites

- WSL2 enabled and Docker Desktop running
- Docker Compose v2
- Port availability for 127.0.0.1:15433 and 127.0.0.1:15434
- Approximately 1.5 GB memory available for the two PostgreSQL containers
- Free disk space for the PostgreSQL named volumes

## Configuration

1. Copy `.env.example` to `.env`.
2. Replace every placeholder password in `.env`.
3. Keep `.env` private and uncommitted.
4. Confirm the database names, users and host ports.

Host-side connectivity:

| Database | Host | Host port | Database |
|---|---|---|---|
| Finance source | `127.0.0.1` | `15433` | `finance_source` |
| Target warehouse | `127.0.0.1` | `15434` | `transaction_warehouse` |

Container-to-container connectivity:

| Database | Container hostname | Internal port |
|---|---|---|
| Finance source | `finance-source` | `5432` |
| Target warehouse | `warehouse-db` | `5432` |

Docker Compose never publishes database ports outside loopback. Use service
names and port `5432` for containers on the Compose network.

## Static Validation

Validate the Compose file without starting containers:

```powershell
docker compose --env-file .env config --quiet
```

This command should not be used with credential logging or output capture if
resolved secret values would be exposed.

## Startup

After credentials are replaced:

```powershell
docker compose --env-file .env up -d
```

Milestone 4 runtime startup validation has been completed. Future restarts,
service starts and image pulls should use the commands below only after local
credentials are available.

## Health and Connectivity

Check container health:

```powershell
docker compose ps
```

Check PostgreSQL readiness inside each container:

```powershell
docker compose exec finance-source pg_isready -h 127.0.0.1 -p 5432 -U "<finance user>" -d finance_source
docker compose exec warehouse-db pg_isready -h 127.0.0.1 -p 5432 -U "<warehouse user>" -d transaction_warehouse
```

Test loopback host connectivity using a local PostgreSQL client:

```text
finance_source: 127.0.0.1:15433
transaction_warehouse: 127.0.0.1:15434
```

### Verified Database Results

Both containers are healthy:

| Service | Database | Bootstrap user | Windows endpoint | Internal endpoint |
|---|---|---|---|---|
| `finance-source` | `finance_source` | `finance_admin` | `127.0.0.1:15433` | `finance-source:5432` |
| `warehouse-db` | `transaction_warehouse` | `warehouse_admin` | `127.0.0.1:15434` | `warehouse-db:5432` |

The following tests passed:

- in-container database authentication for both databases;
- Windows TCP connectivity to 127.0.0.1:15433;
- Windows TCP connectivity to 127.0.0.1:15434.

Windows TCP connectivity confirms that the loopback listeners are reachable.
It does not establish authenticated SQL connectivity directly from Windows;
that validation remains pending.

Do not expose database ports through firewall rules or bind them to `0.0.0.0`.

## Persistent Storage

List volumes:

```powershell
docker volume ls
```

Confirm the project volumes without deleting existing volumes:

```text
finance_source_pgdata
warehouse_pgdata
```

Docker Compose prefixes the names with the project name. Verify volume contents
and mount points through Docker Desktop or `docker volume inspect`; do not use
destructive commands.

Verified persistence and restart results:

- network: `enterprise_transaction_platform_network`, bridge driver;
- Finance volume: `enterprise_transaction_platform_finance_source_pgdata`;
- Warehouse volume: `enterprise_transaction_platform_warehouse_pgdata`;
- both volumes remain mounted at `/var/lib/postgresql/data`;
- both containers returned healthy after restart;
- both authentication tests passed after restart;
- both original volume mounts were verified after restart;
- restart completion was 6.7 seconds;
- the Finance container exit code was not independently captured.

These results confirm container, network and volume retention. They do not
confirm application-record persistence because application-record testing is
deferred until the database schema milestone.

## Resource Monitoring

Monitor containers and resource use:

```powershell
docker stats
docker compose ps
```

Each PostgreSQL container is configured for:

- 1 logical CPU limit
- 768 MiB memory limit
- 0.25 CPU reservation
- 256 MiB memory reservation

Verified point-in-time idle measurements:

| Container | Idle memory | Idle CPU |
|---|---:|---:|
| finance-source | 30.69 MiB | 0.03% |
| warehouse-db | 29.88 MiB | 0.08% |
| Combined | 60.57 MiB | Not a benchmark |

Idle CPU and memory measurements are point-in-time observations, not workload
benchmarks or sustained capacity claims. Resource reservations and limits are
the infrastructure configuration for local development and may be reconsidered
after application workload testing.

## Safe Shutdown

Stop the project services without deleting data:

```powershell
docker compose stop
```

Start stopped services again:

```powershell
docker compose start
```

Do not use `down -v`, volume pruning or container removal unless data deletion
is explicitly approved.

## Troubleshooting

### Port already in use

Confirm that 15433 or 15434 is already used:

```powershell
Get-NetTCPConnection -LocalPort 15433,15434 -State Listen
```

Existing Windows PostgreSQL services on 5433 and 5434 should not be changed.
Only the separate 15433 and 15434 mappings are owned by this Compose project.

### Password rejected

- Confirm `.env` contains real local placeholder replacements.
- Recreate only if explicitly required; do not delete an existing volume.
- Never commit actual passwords.

### Container unhealthy

Inspect status and logs without executing database modifications:

```powershell
docker compose ps
docker compose logs finance-source
docker compose logs warehouse-db
```

### Low disk or memory

- Stop unused containers through Docker Desktop or Compose.
- Do not prune Docker resources automatically.
- Avoid running the 1 million-record benchmark concurrently with other services.
- Preserve at least 32.75 GB of initial free Windows disk guidance until actual
  volume and benchmark use is measured.

## Bootstrap Credentials and Least Privilege

The initial `POSTGRES_USER` values are bootstrap administrators created by the
PostgreSQL image. They are synthetic development credentials and must be replaced
in the private `.env`.

Future milestones will add separate least-privilege application roles after the
database schema is implemented. This runbook intentionally creates no users,
schemas or tables.

## Known Limitations and Pending Items

- M-1: publication failure audit design remains mandatory before executable
  database publication SQL is implemented.
- M-2: exact database constraints and indexes remain mandatory before executable
  database schema SQL is implemented.
- Separate least-privilege application roles remain pending.
- Authenticated SQL connectivity directly from Windows remains pending.
- Application-record persistence testing remains deferred until the database
  schema milestone.
- The 642 MB image size and repository digest describe the validated image
  resolution and should be confirmed again if the environment is rebuilt.
