
# Enterprise Transaction Data Platform

## Project Objective
Build a production-style, metadata-driven, domain-agnostic
ETL/ELT platform supporting Finance, Retail, and Telecom.

The platform must demonstrate real-world enterprise data
engineering practices using synthetic data and simulated
source systems.

## Technology Stack
- Python 3.12
- SQL and PostgreSQL
- SQLAlchemy
- dbt Core
- Apache Airflow
- Docker and Docker Compose
- YAML configuration
- pytest
- GitHub Actions
- Streamlit
- Git and GitHub

## Architecture
- Source systems: CSV, JSON, REST APIs, relational databases
- Raw landing layer
- Staging layer
- Transformation layer
- Enterprise data warehouse
- Data quality and reconciliation layer
- Analytics and reporting layer
- Audit and monitoring framework

## Supported Business Domains
- Finance: deposits, withdrawals, transfers, payments
- Retail: purchases, returns, refunds
- Telecom: billing, recharges, subscription payments

Implement Finance first, followed by Retail and Telecom.
Reuse the core ingestion framework across all domains.

Preserve domain-specific business rules and transaction
semantics. Do not treat all transaction amounts as revenue.

## Development Standards
- Write modular, reusable, maintainable Python code.
- Use type hints and meaningful docstrings.
- Follow PEP 8 coding standards.
- Use configuration-driven processing.
- Avoid hardcoded source and target mappings.
- Separate business logic from infrastructure.
- Use structured logging instead of print statements.
- Implement proper exception handling.
- Use parameterized SQL queries.
- Pin compatible dependency versions.

## ETL Requirements
- Support full and incremental data loads.
- Implement watermark-based processing.
- Support idempotent pipeline execution.
- Prevent duplicate records.
- Handle late-arriving data.
- Detect source schema changes.
- Support rejected record quarantine and reprocessing.
- Implement source-to-target reconciliation.
- Track pipeline execution and record counts.
- Support retry and recovery mechanisms.
- Implement SCD Type 1 and Type 2 where appropriate.

## Data Quality Requirements
- Primary key uniqueness.
- Mandatory column validation.
- Referential integrity checks.
- Duplicate detection.
- Data type validation.
- Domain-specific business rule validation.
- Source-to-target record count reconciliation.
- Transaction amount reconciliation.
- Missing dimension key detection and rematching.

## Security Requirements
- Use synthetic data only.
- Never use employer or confidential production data.
- Never hardcode credentials or API keys.
- Store secrets in environment variables.
- Provide a safe .env.example file.
- Exclude actual .env files from Git.
- Do not expose databases publicly.
- Do not use paid cloud services without approval.

## Testing Requirements
- Write pytest unit and integration tests.
- Implement dbt generic and singular tests.
- Test successful and failed pipeline executions.
- Test incremental loads and duplicate prevention.
- Test reconciliation and recovery scenarios.
- Never claim tests passed unless actually executed.

## AI Agent Rules
- Follow the approved project architecture.
- Work on one milestone at a time.
- Explain the implementation plan before making changes.
- Do not modify unrelated files.
- Do not introduce unnecessary dependencies.
- Do not execute destructive commands.
- Do not execute database DDL or DML without approval.
- Do not commit or push changes without approval.
- Do not deploy infrastructure without approval.
- Do not proceed to the next milestone automatically.
- Report errors, assumptions, and limitations.
- Wait for user confirmation before proceeding.

## Documentation Requirements
- Maintain a professional README.
- Document architecture and data flow.
- Document source-to-target mappings.
- Document database schemas.
- Provide setup and execution instructions.
- Document test scenarios and actual results.
- Maintain troubleshooting and recovery instructions.

## Development Approach
Build incrementally, validate each component, and maintain
production-style engineering standards throughout the project.
