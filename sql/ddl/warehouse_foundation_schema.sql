\set ON_ERROR_STOP on

-- PostgreSQL 16 foundation for transaction_warehouse.
-- Existing relations are never altered; incompatible definitions abort atomically.
BEGIN;
SET LOCAL TIME ZONE 'UTC';

DO $guard$
BEGIN
    IF current_database() IS DISTINCT FROM 'transaction_warehouse' THEN
        RAISE EXCEPTION
            'Refusing Warehouse foundation initialization in database %; expected transaction_warehouse.',
            current_database();
    END IF;
END;
$guard$;

CREATE SCHEMA IF NOT EXISTS ops;
CREATE SCHEMA IF NOT EXISTS raw;
CREATE SCHEMA IF NOT EXISTS staging;

CREATE TEMP TABLE warehouse_foundation_init_state (
    schema_name TEXT NOT NULL,
    table_name TEXT NOT NULL,
    existed_before BOOLEAN NOT NULL,
    PRIMARY KEY (schema_name, table_name)
) ON COMMIT DROP;

INSERT INTO warehouse_foundation_init_state (schema_name, table_name, existed_before)
VALUES
    ('ops', 'pipeline_run', to_regclass('ops.pipeline_run') IS NOT NULL),
    ('ops', 'pipeline_watermark', to_regclass('ops.pipeline_watermark') IS NOT NULL),
    ('ops', 'source_file', to_regclass('ops.source_file') IS NOT NULL),
    ('ops', 'reconciliation_result', to_regclass('ops.reconciliation_result') IS NOT NULL),
    ('ops', 'quarantine_record', to_regclass('ops.quarantine_record') IS NOT NULL),
    ('ops', 'alert_record', to_regclass('ops.alert_record') IS NOT NULL),
    ('ops', 'lineage_record', to_regclass('ops.lineage_record') IS NOT NULL),
    ('ops', 'concurrency_lock', to_regclass('ops.concurrency_lock') IS NOT NULL),
    ('ops', 'batch_checkpoint', to_regclass('ops.batch_checkpoint') IS NOT NULL),
    ('ops', 'retry_attempt', to_regclass('ops.retry_attempt') IS NOT NULL),
    ('ops', 'unresolved_dimension_references',
        to_regclass('ops.unresolved_dimension_references') IS NOT NULL),
    ('ops', 'publication_attempt', to_regclass('ops.publication_attempt') IS NOT NULL),
    ('ops', 'committed_publication_evidence',
        to_regclass('ops.committed_publication_evidence') IS NOT NULL),
    ('ops', 'publication_failure', to_regclass('ops.publication_failure') IS NOT NULL),
    ('raw', 'source_record', to_regclass('raw.source_record') IS NOT NULL),
    ('staging', 'working_source_record',
        to_regclass('staging.working_source_record') IS NOT NULL),
    ('staging', 'working_canonical_transaction',
        to_regclass('staging.working_canonical_transaction') IS NOT NULL),
    ('staging', 'working_dimension_candidate',
        to_regclass('staging.working_dimension_candidate') IS NOT NULL),
    ('staging', 'working_fact_transaction',
        to_regclass('staging.working_fact_transaction') IS NOT NULL),
    ('staging', 'working_fact_finance_ledger',
        to_regclass('staging.working_fact_finance_ledger') IS NOT NULL),
    ('staging', 'working_reconciliation',
        to_regclass('staging.working_reconciliation') IS NOT NULL);

CREATE TABLE IF NOT EXISTS ops.pipeline_run (
    run_id UUID NOT NULL,
    source_id VARCHAR(50) NOT NULL,
    domain VARCHAR(30) NOT NULL,
    load_mode VARCHAR(20) NOT NULL,
    trigger_type VARCHAR(20) NOT NULL,
    trigger_reference VARCHAR(100),
    run_status VARCHAR(30) NOT NULL,
    lower_timestamp TIMESTAMPTZ,
    lower_tie_breaker UUID,
    upper_timestamp TIMESTAMPTZ,
    upper_tie_breaker UUID,
    overlap_interval INTERVAL,
    batch_size INTEGER NOT NULL,
    started_at TIMESTAMPTZ NOT NULL,
    finished_at TIMESTAMPTZ,
    dbt_invocation_id VARCHAR(100),
    error_code VARCHAR(80),
    error_summary VARCHAR(1000),
    is_backfill BOOLEAN NOT NULL,
    extracted_count BIGINT NOT NULL DEFAULT 0,
    landed_count BIGINT NOT NULL DEFAULT 0,
    accepted_count BIGINT NOT NULL DEFAULT 0,
    rejected_count BIGINT NOT NULL DEFAULT 0,
    duplicate_count BIGINT NOT NULL DEFAULT 0,
    inserted_count BIGINT NOT NULL DEFAULT 0,
    updated_count BIGINT NOT NULL DEFAULT 0,
    unchanged_count BIGINT NOT NULL DEFAULT 0,
    target_count BIGINT NOT NULL DEFAULT 0,
    reconciled_count BIGINT NOT NULL DEFAULT 0,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_ops_pipeline_run PRIMARY KEY (run_id),
    CONSTRAINT uq_ops_pipeline_run_run_source UNIQUE (run_id, source_id),
    CONSTRAINT ck_ops_pipeline_run_load_mode
        CHECK (load_mode IN ('full', 'incremental', 'backfill', 'replay')),
    CONSTRAINT ck_ops_pipeline_run_domain
        CHECK (domain IN ('FINANCE', 'RETAIL', 'TELECOM')),
    CONSTRAINT ck_ops_pipeline_run_status
        CHECK (run_status IN (
            'created', 'running', 'load_committed', 'dbt_running', 'dbt_failed',
            'reconciliation_running', 'reconciliation_passed',
            'reconciliation_failed', 'publishing', 'published',
            'publication_failed', 'failed_recoverable', 'failed_permanent',
            'retry_requested', 'quarantined', 'abandoned'
        )),
    CONSTRAINT ck_ops_pipeline_run_counts_nonnegative CHECK (
        extracted_count >= 0 AND landed_count >= 0 AND accepted_count >= 0
        AND rejected_count >= 0 AND duplicate_count >= 0 AND inserted_count >= 0
        AND updated_count >= 0 AND unchanged_count >= 0 AND target_count >= 0
        AND reconciled_count >= 0
    ),
    CONSTRAINT ck_ops_pipeline_run_lower_cursor_pair CHECK (
        (lower_timestamp IS NULL AND lower_tie_breaker IS NULL)
        OR (lower_timestamp IS NOT NULL AND lower_tie_breaker IS NOT NULL)
    ),
    CONSTRAINT ck_ops_pipeline_run_upper_cursor_pair CHECK (
        (upper_timestamp IS NULL AND upper_tie_breaker IS NULL)
        OR (upper_timestamp IS NOT NULL AND upper_tie_breaker IS NOT NULL)
    ),
    CONSTRAINT ck_ops_pipeline_run_cursor_bounds_order CHECK (
        lower_timestamp IS NULL OR upper_timestamp IS NULL
        OR (lower_timestamp, lower_tie_breaker)
           <= (upper_timestamp, upper_tie_breaker)
    )
);

CREATE TABLE IF NOT EXISTS ops.pipeline_watermark (
    source_id VARCHAR(50) NOT NULL,
    normal_watermark_type VARCHAR(50) NOT NULL,
    watermark_timestamp TIMESTAMPTZ NOT NULL,
    tie_breaker UUID NOT NULL,
    source_revision BIGINT NOT NULL,
    overlap_interval INTERVAL NOT NULL,
    last_successful_run_id UUID,
    committed_at TIMESTAMPTZ,
    status VARCHAR(20) NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_ops_pipeline_watermark
        PRIMARY KEY (source_id, normal_watermark_type),
    CONSTRAINT fk_ops_pipeline_watermark_run_source
        FOREIGN KEY (last_successful_run_id, source_id)
        REFERENCES ops.pipeline_run (run_id, source_id)
        ON DELETE RESTRICT
);

CREATE TABLE IF NOT EXISTS ops.source_file (
    source_file_id UUID NOT NULL,
    source_id VARCHAR(50) NOT NULL,
    partner_id VARCHAR(50) NOT NULL,
    business_date DATE NOT NULL,
    file_identifier VARCHAR(255) NOT NULL,
    checksum_sha256 CHAR(64),
    expected_at TIMESTAMPTZ,
    arrival_at TIMESTAMPTZ,
    grace_interval INTERVAL NOT NULL,
    file_state VARCHAR(30) NOT NULL,
    run_id UUID,
    row_count BIGINT,
    accepted_count BIGINT,
    rejected_count BIGINT,
    payload_location VARCHAR(1000),
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_ops_source_file PRIMARY KEY (source_file_id),
    CONSTRAINT uq_ops_source_file_schedule
        UNIQUE (source_id, partner_id, business_date, file_identifier),
    CONSTRAINT fk_ops_source_file_run_source
        FOREIGN KEY (run_id, source_id)
        REFERENCES ops.pipeline_run (run_id, source_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_ops_source_file_state CHECK (
        file_state IN (
            'expected', 'missing', 'received', 'delayed', 'processing',
            'succeeded', 'failed', 'quarantined', 'replay_required'
        )
    )
);

CREATE TABLE IF NOT EXISTS ops.reconciliation_result (
    reconciliation_id UUID NOT NULL,
    run_id UUID NOT NULL,
    source_id VARCHAR(50) NOT NULL,
    reconciliation_scope VARCHAR(100) NOT NULL,
    source_record_key UUID,
    domain VARCHAR(30),
    source_revision BIGINT,
    target_revision BIGINT,
    currency_code CHAR(3),
    extracted_count BIGINT NOT NULL DEFAULT 0,
    landed_count BIGINT NOT NULL DEFAULT 0,
    accepted_count BIGINT NOT NULL DEFAULT 0,
    rejected_count BIGINT NOT NULL DEFAULT 0,
    duplicate_count BIGINT NOT NULL DEFAULT 0,
    stale_count BIGINT NOT NULL DEFAULT 0,
    superseded_count BIGINT NOT NULL DEFAULT 0,
    conflicting_payload_count BIGINT NOT NULL DEFAULT 0,
    inserted_count BIGINT NOT NULL DEFAULT 0,
    updated_count BIGINT NOT NULL DEFAULT 0,
    unchanged_count BIGINT NOT NULL DEFAULT 0,
    target_transaction_count BIGINT NOT NULL DEFAULT 0,
    target_ledger_effect_count BIGINT NOT NULL DEFAULT 0,
    source_amount NUMERIC(38,6),
    target_amount NUMERIC(38,6),
    difference_amount NUMERIC(38,6),
    tolerance_amount NUMERIC(38,6),
    status VARCHAR(20) NOT NULL,
    reason VARCHAR(1000),
    published BOOLEAN NOT NULL DEFAULT FALSE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_ops_reconciliation_result PRIMARY KEY (reconciliation_id),
    CONSTRAINT uq_ops_reconciliation_result_run_id
        UNIQUE (run_id, reconciliation_id),
    CONSTRAINT fk_ops_reconciliation_result_run_source
        FOREIGN KEY (run_id, source_id)
        REFERENCES ops.pipeline_run (run_id, source_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_ops_reconciliation_result_status
        CHECK (status IN ('warning', 'failed', 'passed')),
    CONSTRAINT ck_ops_reconciliation_result_counts_nonnegative CHECK (
        extracted_count >= 0 AND landed_count >= 0 AND accepted_count >= 0
        AND rejected_count >= 0 AND duplicate_count >= 0 AND stale_count >= 0
        AND superseded_count >= 0 AND conflicting_payload_count >= 0
        AND inserted_count >= 0 AND updated_count >= 0 AND unchanged_count >= 0
        AND target_transaction_count >= 0 AND target_ledger_effect_count >= 0
    ),
    CONSTRAINT ck_ops_reconciliation_result_amounts CHECK (
        (
            source_amount IS NULL AND target_amount IS NULL
            AND difference_amount IS NULL AND tolerance_amount IS NULL
        )
        OR (
            source_amount IS NOT NULL AND target_amount IS NOT NULL
            AND difference_amount IS NOT NULL AND tolerance_amount IS NOT NULL
            AND currency_code IS NOT NULL
            AND difference_amount = source_amount - target_amount
            AND tolerance_amount >= 0
        )
    ),
    CONSTRAINT ck_ops_reconciliation_result_amounts_finite CHECK (
        (source_amount IS NULL OR source_amount NOT IN
            ('NaN'::NUMERIC, 'Infinity'::NUMERIC, '-Infinity'::NUMERIC))
        AND (target_amount IS NULL OR target_amount NOT IN
            ('NaN'::NUMERIC, 'Infinity'::NUMERIC, '-Infinity'::NUMERIC))
        AND (difference_amount IS NULL OR difference_amount NOT IN
            ('NaN'::NUMERIC, 'Infinity'::NUMERIC, '-Infinity'::NUMERIC))
        AND (tolerance_amount IS NULL OR tolerance_amount NOT IN
            ('NaN'::NUMERIC, 'Infinity'::NUMERIC, '-Infinity'::NUMERIC))
    )
);

CREATE TABLE IF NOT EXISTS ops.alert_record (
    alert_id UUID NOT NULL,
    run_id UUID,
    source_id VARCHAR(50),
    domain VARCHAR(30),
    severity VARCHAR(20) NOT NULL,
    category VARCHAR(40) NOT NULL,
    safe_summary VARCHAR(1000) NOT NULL,
    occurrence_count BIGINT NOT NULL DEFAULT 1,
    first_seen_at TIMESTAMPTZ NOT NULL,
    last_seen_at TIMESTAMPTZ NOT NULL,
    CONSTRAINT pk_ops_alert_record PRIMARY KEY (alert_id),
    CONSTRAINT ck_ops_alert_record_run_source_pair CHECK (
        run_id IS NULL OR source_id IS NOT NULL
    ),
    CONSTRAINT fk_ops_alert_record_run_source
        FOREIGN KEY (run_id, source_id)
        REFERENCES ops.pipeline_run (run_id, source_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_ops_alert_record_category CHECK (
        category IN (
            'PIPELINE_FAILURE', 'MISSING_FILE', 'DELAYED_FILE', 'DATA_INTEGRITY',
            'CONTRACT_DRIFT', 'RECONCILIATION_FAILURE'
        )
    )
);

CREATE TABLE IF NOT EXISTS ops.concurrency_lock (
    lock_id UUID NOT NULL,
    run_id UUID NOT NULL,
    source_id VARCHAR(50) NOT NULL,
    lock_owner VARCHAR(255) NOT NULL,
    backend_pid INTEGER NOT NULL,
    lower_timestamp TIMESTAMPTZ,
    lower_tie_breaker UUID,
    upper_timestamp TIMESTAMPTZ,
    upper_tie_breaker UUID,
    status VARCHAR(20) NOT NULL,
    acquired_at TIMESTAMPTZ NOT NULL,
    released_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_ops_concurrency_lock PRIMARY KEY (lock_id),
    CONSTRAINT fk_ops_concurrency_lock_run_source
        FOREIGN KEY (run_id, source_id)
        REFERENCES ops.pipeline_run (run_id, source_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_ops_concurrency_lock_status
        CHECK (status IN ('acquired', 'released')),
    CONSTRAINT ck_ops_concurrency_lock_release CHECK (
        (status = 'acquired' AND released_at IS NULL)
        OR (status = 'released' AND released_at IS NOT NULL)
    ),
    CONSTRAINT ck_ops_concurrency_lock_lower_cursor_pair CHECK (
        (lower_timestamp IS NULL AND lower_tie_breaker IS NULL)
        OR (lower_timestamp IS NOT NULL AND lower_tie_breaker IS NOT NULL)
    ),
    CONSTRAINT ck_ops_concurrency_lock_upper_cursor_pair CHECK (
        (upper_timestamp IS NULL AND upper_tie_breaker IS NULL)
        OR (upper_timestamp IS NOT NULL AND upper_tie_breaker IS NOT NULL)
    ),
    CONSTRAINT ck_ops_concurrency_lock_cursor_bounds_order CHECK (
        lower_timestamp IS NULL OR upper_timestamp IS NULL
        OR (lower_timestamp, lower_tie_breaker)
           <= (upper_timestamp, upper_tie_breaker)
    )
);

CREATE TABLE IF NOT EXISTS ops.batch_checkpoint (
    run_id UUID NOT NULL,
    batch_number INTEGER NOT NULL,
    lower_timestamp TIMESTAMPTZ,
    lower_tie_breaker UUID,
    upper_timestamp TIMESTAMPTZ,
    upper_tie_breaker UUID,
    expected_record_count BIGINT NOT NULL,
    landed_record_count BIGINT NOT NULL,
    accepted_record_count BIGINT NOT NULL,
    rejected_record_count BIGINT NOT NULL,
    duplicate_record_count BIGINT NOT NULL,
    inserted_record_count BIGINT NOT NULL,
    updated_record_count BIGINT NOT NULL,
    unchanged_record_count BIGINT NOT NULL,
    payload_checksum CHAR(64),
    status VARCHAR(20) NOT NULL,
    started_at TIMESTAMPTZ,
    finished_at TIMESTAMPTZ,
    CONSTRAINT pk_ops_batch_checkpoint PRIMARY KEY (run_id, batch_number),
    CONSTRAINT fk_ops_batch_checkpoint_run
        FOREIGN KEY (run_id) REFERENCES ops.pipeline_run (run_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_ops_batch_checkpoint_status CHECK (
        status IN ('pending', 'running', 'landed', 'loaded', 'reconciled',
                   'failed', 'abandoned')
    ),
    CONSTRAINT ck_ops_batch_checkpoint_counts_nonnegative CHECK (
        expected_record_count >= 0 AND landed_record_count >= 0
        AND accepted_record_count >= 0 AND rejected_record_count >= 0
        AND duplicate_record_count >= 0 AND inserted_record_count >= 0
        AND updated_record_count >= 0 AND unchanged_record_count >= 0
    ),
    CONSTRAINT ck_ops_batch_checkpoint_lower_cursor_pair CHECK (
        (lower_timestamp IS NULL AND lower_tie_breaker IS NULL)
        OR (lower_timestamp IS NOT NULL AND lower_tie_breaker IS NOT NULL)
    ),
    CONSTRAINT ck_ops_batch_checkpoint_upper_cursor_pair CHECK (
        (upper_timestamp IS NULL AND upper_tie_breaker IS NULL)
        OR (upper_timestamp IS NOT NULL AND upper_tie_breaker IS NOT NULL)
    ),
    CONSTRAINT ck_ops_batch_checkpoint_cursor_bounds_order CHECK (
        lower_timestamp IS NULL OR upper_timestamp IS NULL
        OR (lower_timestamp, lower_tie_breaker)
           <= (upper_timestamp, upper_tie_breaker)
    )
);

CREATE TABLE IF NOT EXISTS ops.retry_attempt (
    retry_id UUID NOT NULL,
    run_id UUID NOT NULL,
    attempt_number BIGINT NOT NULL,
    retry_status VARCHAR(20) NOT NULL,
    source_id VARCHAR(50) NOT NULL,
    safe_checkpoint VARCHAR(100),
    started_at TIMESTAMPTZ NOT NULL,
    finished_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_ops_retry_attempt PRIMARY KEY (retry_id),
    CONSTRAINT uq_ops_retry_attempt_run_number UNIQUE (run_id, attempt_number),
    CONSTRAINT fk_ops_retry_attempt_run_source
        FOREIGN KEY (run_id, source_id)
        REFERENCES ops.pipeline_run (run_id, source_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_ops_retry_attempt_status CHECK (
        retry_status IN (
            'created', 'running', 'succeeded', 'failed_recoverable',
            'failed_permanent', 'abandoned'
        )
    )
);

-- The transaction_key FK is intentionally deferred until warehouse.fact_transactions
-- exists. Step 11.14B must add
-- fk_ops_unresolved_dimension_references_run_transaction
-- (run_id, transaction_key) REFERENCES warehouse.fact_transactions
-- (run_id, transaction_key) ON DELETE RESTRICT. Step 11.14B must also add the
-- referenced unique key uq_warehouse_fact_transactions_run_key
-- (run_id, transaction_key). Drift validation accepts only this exact optional
-- constraint after Step 11.14B. This relationship assumes run_id remains the
-- fact's immutable publication-origin run during source updates and rematches;
-- changing that identity is incompatible while unresolved history references it.
-- RESTRICT prevents deleting a fact while unresolved/rematch history points to it.
CREATE TABLE IF NOT EXISTS ops.unresolved_dimension_references (
    unresolved_reference_id UUID NOT NULL,
    run_id UUID NOT NULL,
    transaction_key BIGINT,
    dimension_type VARCHAR(50) NOT NULL,
    dimension_business_key VARCHAR(255) NOT NULL,
    event_timestamp TIMESTAMPTZ NOT NULL,
    status VARCHAR(20) NOT NULL,
    retry_count INTEGER NOT NULL DEFAULT 0,
    last_attempt_at TIMESTAMPTZ,
    rematched_dimension_key BIGINT,
    rematch_run_id UUID,
    audit_payload JSONB,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_ops_unresolved_dimension_references
        PRIMARY KEY (unresolved_reference_id),
    CONSTRAINT fk_ops_unresolved_dimension_references_run
        FOREIGN KEY (run_id) REFERENCES ops.pipeline_run (run_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_ops_unresolved_dimension_references_rematch_run
        FOREIGN KEY (rematch_run_id) REFERENCES ops.pipeline_run (run_id)
        ON DELETE RESTRICT
);

CREATE TABLE IF NOT EXISTS ops.publication_attempt (
    attempt_id UUID NOT NULL,
    run_id UUID NOT NULL,
    attempt_number BIGINT NOT NULL,
    attempt_status VARCHAR(20) NOT NULL,
    lock_owner VARCHAR(255),
    started_at TIMESTAMPTZ NOT NULL,
    finished_at TIMESTAMPTZ,
    proposed_watermark_timestamp TIMESTAMPTZ,
    proposed_watermark_tie_breaker UUID,
    reconciliation_id UUID,
    dbt_invocation_id VARCHAR(100),
    CONSTRAINT pk_ops_publication_attempt PRIMARY KEY (attempt_id),
    CONSTRAINT uq_ops_publication_attempt_run_number
        UNIQUE (run_id, attempt_number),
    CONSTRAINT uq_ops_publication_attempt_run_id UNIQUE (run_id, attempt_id),
    CONSTRAINT uq_ops_publication_attempt_run_id_number
        UNIQUE (run_id, attempt_id, attempt_number),
    CONSTRAINT fk_ops_publication_attempt_run
        FOREIGN KEY (run_id) REFERENCES ops.pipeline_run (run_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_ops_publication_attempt_reconciliation
        FOREIGN KEY (run_id, reconciliation_id)
        REFERENCES ops.reconciliation_result (run_id, reconciliation_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_ops_publication_attempt_status CHECK (
        attempt_status IN (
            'created', 'publishing', 'succeeded', 'failed', 'unknown', 'abandoned'
        )
    ),
    CONSTRAINT ck_ops_publication_attempt_watermark_pair CHECK (
        (proposed_watermark_timestamp IS NULL
         AND proposed_watermark_tie_breaker IS NULL)
        OR (proposed_watermark_timestamp IS NOT NULL
            AND proposed_watermark_tie_breaker IS NOT NULL)
    )
);

-- committed_at is a near-commit sample, not the PostgreSQL commit instant.
-- This DDL supplies structural evidence relationships only; publication atomicity
-- and recovery remain application responsibilities. Publication roles must not
-- receive UPDATE or DELETE privileges on this evidence.
CREATE TABLE IF NOT EXISTS ops.committed_publication_evidence (
    evidence_id UUID NOT NULL,
    attempt_id UUID NOT NULL,
    run_id UUID NOT NULL,
    attempt_number BIGINT NOT NULL,
    source_id VARCHAR(50) NOT NULL,
    source_revision_upper_bound BIGINT NOT NULL,
    cursor_upper_timestamp TIMESTAMPTZ NOT NULL,
    cursor_upper_tie_breaker UUID NOT NULL,
    committed_at TIMESTAMPTZ NOT NULL,
    watermark_timestamp TIMESTAMPTZ NOT NULL,
    watermark_tie_breaker UUID NOT NULL,
    reconciliation_id UUID NOT NULL,
    dbt_invocation_id VARCHAR(100),
    published_transaction_count BIGINT NOT NULL,
    published_ledger_effect_count BIGINT NOT NULL,
    payload_hash CHAR(64),
    CONSTRAINT pk_ops_committed_publication_evidence PRIMARY KEY (evidence_id),
    CONSTRAINT uq_ops_committed_publication_evidence_attempt UNIQUE (attempt_id),
    CONSTRAINT uq_ops_committed_publication_evidence_run_attempt
        UNIQUE (run_id, attempt_id),
    CONSTRAINT fk_ops_committed_publication_evidence_attempt
        FOREIGN KEY (run_id, attempt_id, attempt_number)
        REFERENCES ops.publication_attempt (run_id, attempt_id, attempt_number)
        ON DELETE RESTRICT,
    CONSTRAINT fk_ops_committed_publication_evidence_source
        FOREIGN KEY (run_id, source_id)
        REFERENCES ops.pipeline_run (run_id, source_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_ops_committed_publication_evidence_reconciliation
        FOREIGN KEY (run_id, reconciliation_id)
        REFERENCES ops.reconciliation_result (run_id, reconciliation_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_ops_committed_publication_evidence_counts CHECK (
        published_transaction_count >= 0 AND published_ledger_effect_count >= 0
    )
);

CREATE TABLE IF NOT EXISTS ops.publication_failure (
    failure_id UUID NOT NULL,
    attempt_id UUID NOT NULL,
    run_id UUID NOT NULL,
    failed_phase VARCHAR(50) NOT NULL,
    error_code VARCHAR(80) NOT NULL,
    error_class VARCHAR(40) NOT NULL,
    sanitized_message VARCHAR(1000) NOT NULL,
    sqlstate VARCHAR(5),
    lock_owner VARCHAR(255),
    retryable BOOLEAN NOT NULL,
    occurred_at TIMESTAMPTZ NOT NULL,
    recorded_at TIMESTAMPTZ NOT NULL,
    CONSTRAINT pk_ops_publication_failure PRIMARY KEY (failure_id),
    CONSTRAINT uq_ops_publication_failure_attempt UNIQUE (attempt_id),
    CONSTRAINT fk_ops_publication_failure_attempt
        FOREIGN KEY (run_id, attempt_id)
        REFERENCES ops.publication_attempt (run_id, attempt_id)
        ON DELETE RESTRICT
);

CREATE TABLE IF NOT EXISTS raw.source_record (
    raw_record_id UUID NOT NULL,
    run_id UUID NOT NULL,
    source_id VARCHAR(50) NOT NULL,
    source_system VARCHAR(50) NOT NULL,
    source_entity_type VARCHAR(50) NOT NULL,
    source_identifier_type VARCHAR(50) NOT NULL,
    source_identifier_mapping_version VARCHAR(20) NOT NULL,
    source_record_key UUID,
    source_record_key_original TEXT,
    source_revision BIGINT,
    source_update_timestamp TIMESTAMPTZ,
    source_event_timestamp TIMESTAMPTZ,
    schema_version VARCHAR(30) NOT NULL,
    payload_hash CHAR(64) NOT NULL,
    raw_payload JSONB,
    landing_location VARCHAR(1000),
    source_location VARCHAR(1000),
    source_row_number BIGINT,
    extracted_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_raw_source_record PRIMARY KEY (raw_record_id),
    CONSTRAINT uq_raw_source_record_run_record UNIQUE (run_id, raw_record_id),
    CONSTRAINT uq_raw_source_record_run_location_row
        UNIQUE (run_id, source_location, source_row_number),
    CONSTRAINT uq_raw_source_record_occurrence
        UNIQUE (
            run_id, source_system, source_entity_type, source_record_key,
            source_revision, source_location, source_row_number
        ),
    CONSTRAINT ck_raw_source_record_location_row_pair CHECK (
        (source_location IS NULL AND source_row_number IS NULL)
        OR (source_location IS NOT NULL AND source_row_number IS NOT NULL)
    ),
    CONSTRAINT ck_raw_source_record_key_original CHECK (
        source_record_key IS NULL OR source_record_key_original IS NOT NULL
    ),
    CONSTRAINT ck_raw_source_record_identifier_mapping CHECK (
        (source_identifier_mapping_version = 'native-v1'
         AND source_identifier_type = 'uuid')
        OR (source_identifier_mapping_version = 'uuid5-v1'
            AND source_identifier_type <> 'uuid')
    ),
    CONSTRAINT fk_raw_source_record_run_source
        FOREIGN KEY (run_id, source_id)
        REFERENCES ops.pipeline_run (run_id, source_id)
        ON DELETE RESTRICT
);

CREATE TABLE IF NOT EXISTS ops.quarantine_record (
    quarantine_id UUID NOT NULL,
    run_id UUID NOT NULL,
    raw_record_id UUID,
    source_id VARCHAR(50) NOT NULL,
    source_record_key_original TEXT,
    source_entity_type VARCHAR(50) NOT NULL,
    source_identifier_type VARCHAR(50) NOT NULL,
    source_identifier_mapping_version VARCHAR(20) NOT NULL,
    source_revision BIGINT,
    payload_hash CHAR(64) NOT NULL,
    rule_id VARCHAR(80) NOT NULL,
    reason VARCHAR(1000) NOT NULL,
    classification VARCHAR(30) NOT NULL,
    status VARCHAR(20) NOT NULL,
    corrected_payload_location VARCHAR(1000),
    reprocessing_run_id UUID,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_ops_quarantine_record PRIMARY KEY (quarantine_id),
    CONSTRAINT fk_ops_quarantine_record_run_source
        FOREIGN KEY (run_id, source_id)
        REFERENCES ops.pipeline_run (run_id, source_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_ops_quarantine_record_raw
        FOREIGN KEY (run_id, raw_record_id)
        REFERENCES raw.source_record (run_id, raw_record_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_ops_quarantine_record_reprocessing_source
        FOREIGN KEY (reprocessing_run_id, source_id)
        REFERENCES ops.pipeline_run (run_id, source_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_ops_quarantine_record_identifier_mapping CHECK (
        (source_identifier_mapping_version = 'native-v1'
         AND source_identifier_type = 'uuid')
        OR (source_identifier_mapping_version = 'uuid5-v1'
            AND source_identifier_type <> 'uuid')
    )
);

CREATE TABLE IF NOT EXISTS ops.lineage_record (
    lineage_id UUID NOT NULL,
    run_id UUID NOT NULL,
    raw_record_id UUID NOT NULL,
    canonical_transaction_id UUID,
    source_system VARCHAR(50) NOT NULL,
    source_entity_type VARCHAR(50) NOT NULL,
    source_identifier_type VARCHAR(50) NOT NULL,
    source_identifier_mapping_version VARCHAR(20) NOT NULL,
    source_record_key UUID,
    source_record_key_original TEXT,
    source_revision BIGINT,
    validation_classification VARCHAR(30) NOT NULL,
    target_table VARCHAR(100) NOT NULL,
    target_key VARCHAR(255) NOT NULL,
    target_row_version VARCHAR(100),
    dbt_model VARCHAR(100),
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_ops_lineage_record PRIMARY KEY (lineage_id),
    CONSTRAINT fk_ops_lineage_record_run
        FOREIGN KEY (run_id) REFERENCES ops.pipeline_run (run_id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_ops_lineage_record_raw
        FOREIGN KEY (run_id, raw_record_id)
        REFERENCES raw.source_record (run_id, raw_record_id)
        ON DELETE RESTRICT,
    CONSTRAINT ck_ops_lineage_record_validation_classification CHECK (
        validation_classification IN (
            'selected', 'new', 'newer_revision', 'identical_revision'
        )
    ),
    CONSTRAINT ck_ops_lineage_record_identifier_mapping CHECK (
        (source_identifier_mapping_version = 'native-v1'
         AND source_identifier_type = 'uuid')
        OR (source_identifier_mapping_version = 'uuid5-v1'
            AND source_identifier_type <> 'uuid')
    ),
    CONSTRAINT ck_ops_lineage_record_original_identifier CHECK (
        source_record_key IS NULL OR source_record_key_original IS NOT NULL
    )
);

CREATE TABLE IF NOT EXISTS staging.working_source_record (
    run_id UUID NOT NULL,
    raw_record_id UUID NOT NULL,
    source_system VARCHAR(50) NOT NULL,
    source_entity_type VARCHAR(50) NOT NULL,
    source_identifier_type VARCHAR(50) NOT NULL,
    source_identifier_mapping_version VARCHAR(20) NOT NULL,
    source_record_key UUID,
    source_record_key_original TEXT,
    source_revision BIGINT,
    payload_hash CHAR(64) NOT NULL,
    classification VARCHAR(30) NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_staging_working_source_record PRIMARY KEY (run_id, raw_record_id),
    CONSTRAINT fk_staging_working_source_run
        FOREIGN KEY (run_id) REFERENCES ops.pipeline_run (run_id)
        ON DELETE CASCADE,
    CONSTRAINT fk_staging_working_source_raw
        FOREIGN KEY (run_id, raw_record_id)
        REFERENCES raw.source_record (run_id, raw_record_id)
        ON DELETE CASCADE,
    CONSTRAINT ck_staging_working_source_classification CHECK (
        classification IN (
            'selected', 'new', 'newer_revision', 'identical_revision',
            'stale_revision', 'superseded_revision', 'conflicting_payload',
            'rejected', 'duplicate'
        )
    ),
    CONSTRAINT ck_staging_working_source_identifier_mapping CHECK (
        (source_identifier_mapping_version = 'native-v1'
         AND source_identifier_type = 'uuid')
        OR (source_identifier_mapping_version = 'uuid5-v1'
            AND source_identifier_type <> 'uuid')
    ),
    CONSTRAINT ck_staging_working_source_original_identifier CHECK (
        source_record_key IS NULL OR source_record_key_original IS NOT NULL
    )
);

CREATE TABLE IF NOT EXISTS staging.working_canonical_transaction (
    run_id UUID NOT NULL,
    canonical_transaction_id UUID NOT NULL,
    raw_record_id UUID NOT NULL,
    source_system VARCHAR(50) NOT NULL,
    source_transaction_id UUID NOT NULL,
    source_revision BIGINT NOT NULL,
    source_update_timestamp TIMESTAMPTZ,
    source_event_timestamp TIMESTAMPTZ NOT NULL,
    domain VARCHAR(30) NOT NULL,
    transaction_type VARCHAR(50) NOT NULL,
    amount NUMERIC(38,6) NOT NULL,
    currency_code CHAR(3) NOT NULL,
    source_sign SMALLINT NOT NULL,
    payload_hash CHAR(64) NOT NULL,
    classification VARCHAR(30) NOT NULL,
    domain_extension JSONB,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_staging_working_canonical_transaction
        PRIMARY KEY (run_id, canonical_transaction_id),
    CONSTRAINT fk_staging_working_canonical_run
        FOREIGN KEY (run_id) REFERENCES ops.pipeline_run (run_id)
        ON DELETE CASCADE,
    CONSTRAINT fk_staging_working_canonical_source
        FOREIGN KEY (run_id, raw_record_id)
        REFERENCES staging.working_source_record (run_id, raw_record_id)
        ON DELETE CASCADE,
    CONSTRAINT uq_staging_working_canonical_revision
        UNIQUE (run_id, source_system, source_transaction_id, source_revision),
    CONSTRAINT ck_staging_working_canonical_sign CHECK (source_sign IN (-1, 1)),
    CONSTRAINT ck_staging_working_canonical_amount_finite CHECK (
        amount NOT IN ('NaN'::NUMERIC, 'Infinity'::NUMERIC, '-Infinity'::NUMERIC)
    ),
    CONSTRAINT ck_staging_working_canonical_classification CHECK (
        classification IN ('selected', 'new', 'newer_revision', 'identical_revision')
    )
);

CREATE TABLE IF NOT EXISTS staging.working_dimension_candidate (
    run_id UUID NOT NULL,
    dimension_candidate_id UUID NOT NULL,
    raw_record_id UUID NOT NULL,
    dimension_type VARCHAR(50) NOT NULL,
    source_system VARCHAR(50) NOT NULL,
    dimension_business_key VARCHAR(255) NOT NULL,
    source_revision BIGINT,
    source_update_timestamp TIMESTAMPTZ,
    effective_start_at TIMESTAMPTZ,
    effective_end_at TIMESTAMPTZ,
    is_current BOOLEAN,
    attribute_payload JSONB NOT NULL,
    payload_hash CHAR(64) NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_staging_working_dimension_candidate
        PRIMARY KEY (run_id, dimension_candidate_id),
    CONSTRAINT fk_staging_working_dimension_run
        FOREIGN KEY (run_id) REFERENCES ops.pipeline_run (run_id)
        ON DELETE CASCADE,
    CONSTRAINT fk_staging_working_dimension_raw
        FOREIGN KEY (run_id, raw_record_id)
        REFERENCES staging.working_source_record (run_id, raw_record_id)
        ON DELETE CASCADE,
    CONSTRAINT ck_staging_working_dimension_window CHECK (
        effective_end_at IS NULL
        OR (effective_start_at IS NOT NULL AND effective_end_at > effective_start_at)
    )
);

CREATE TABLE IF NOT EXISTS staging.working_fact_transaction (
    run_id UUID NOT NULL,
    working_transaction_id UUID NOT NULL,
    canonical_transaction_id UUID NOT NULL,
    source_system VARCHAR(50) NOT NULL,
    domain VARCHAR(30) NOT NULL,
    source_transaction_id UUID NOT NULL,
    source_revision BIGINT NOT NULL,
    transaction_type VARCHAR(50) NOT NULL,
    transaction_timestamp TIMESTAMPTZ NOT NULL,
    currency_code CHAR(3) NOT NULL,
    transaction_amount NUMERIC(38,6) NOT NULL,
    source_sign SMALLINT NOT NULL,
    account_natural_key UUID,
    destination_account_natural_key UUID,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_staging_working_fact_transaction
        PRIMARY KEY (run_id, working_transaction_id),
    CONSTRAINT fk_staging_working_fact_run
        FOREIGN KEY (run_id) REFERENCES ops.pipeline_run (run_id)
        ON DELETE CASCADE,
    CONSTRAINT fk_staging_working_fact_canonical
        FOREIGN KEY (run_id, canonical_transaction_id)
        REFERENCES staging.working_canonical_transaction
            (run_id, canonical_transaction_id)
        ON DELETE CASCADE,
    CONSTRAINT uq_staging_working_fact_candidate
        UNIQUE (run_id, source_system, domain, source_transaction_id, source_revision),
    CONSTRAINT ck_staging_working_fact_sign CHECK (source_sign IN (-1, 1)),
    CONSTRAINT ck_staging_working_fact_amount_finite CHECK (
        transaction_amount NOT IN
            ('NaN'::NUMERIC, 'Infinity'::NUMERIC, '-Infinity'::NUMERIC)
    )
);

CREATE TABLE IF NOT EXISTS staging.working_fact_finance_ledger (
    run_id UUID NOT NULL,
    working_ledger_id UUID NOT NULL,
    working_transaction_id UUID NOT NULL,
    ledger_effect_id UUID NOT NULL,
    source_transaction_id UUID NOT NULL,
    source_revision BIGINT NOT NULL,
    source_account_natural_key UUID NOT NULL,
    ledger_effect VARCHAR(20) NOT NULL,
    signed_amount NUMERIC(38,6) NOT NULL,
    currency_code CHAR(3) NOT NULL,
    effect_timestamp TIMESTAMPTZ NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_staging_working_fact_finance_ledger
        PRIMARY KEY (run_id, working_ledger_id),
    CONSTRAINT fk_staging_working_ledger_run
        FOREIGN KEY (run_id) REFERENCES ops.pipeline_run (run_id)
        ON DELETE CASCADE,
    CONSTRAINT fk_staging_working_ledger_transaction
        FOREIGN KEY (run_id, working_transaction_id)
        REFERENCES staging.working_fact_transaction (run_id, working_transaction_id)
        ON DELETE CASCADE,
    CONSTRAINT uq_staging_working_ledger_effect UNIQUE (run_id, ledger_effect_id),
    CONSTRAINT ck_staging_working_ledger_sign CHECK (
        (ledger_effect = 'DEBIT' AND signed_amount < 0)
        OR (ledger_effect = 'CREDIT' AND signed_amount > 0)
    ),
    CONSTRAINT ck_staging_working_ledger_amount_finite CHECK (
        signed_amount NOT IN ('NaN'::NUMERIC, 'Infinity'::NUMERIC, '-Infinity'::NUMERIC)
    )
);

CREATE TABLE IF NOT EXISTS staging.working_reconciliation (
    working_reconciliation_id UUID NOT NULL,
    run_id UUID NOT NULL,
    source_id VARCHAR(50) NOT NULL,
    reconciliation_scope VARCHAR(100) NOT NULL,
    source_record_key UUID,
    domain VARCHAR(30),
    source_revision BIGINT,
    target_revision BIGINT,
    currency_code CHAR(3),
    extracted_count BIGINT NOT NULL DEFAULT 0,
    landed_count BIGINT NOT NULL DEFAULT 0,
    accepted_count BIGINT NOT NULL DEFAULT 0,
    rejected_count BIGINT NOT NULL DEFAULT 0,
    duplicate_count BIGINT NOT NULL DEFAULT 0,
    stale_count BIGINT NOT NULL DEFAULT 0,
    superseded_count BIGINT NOT NULL DEFAULT 0,
    conflicting_payload_count BIGINT NOT NULL DEFAULT 0,
    inserted_count BIGINT NOT NULL DEFAULT 0,
    updated_count BIGINT NOT NULL DEFAULT 0,
    unchanged_count BIGINT NOT NULL DEFAULT 0,
    target_transaction_count BIGINT NOT NULL DEFAULT 0,
    target_ledger_effect_count BIGINT NOT NULL DEFAULT 0,
    source_amount NUMERIC(38,6),
    target_amount NUMERIC(38,6),
    difference_amount NUMERIC(38,6),
    tolerance_amount NUMERIC(38,6),
    status VARCHAR(20) NOT NULL,
    reason VARCHAR(1000),
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_staging_working_reconciliation
        PRIMARY KEY (run_id, working_reconciliation_id),
    CONSTRAINT fk_staging_working_reconciliation_run_source
        FOREIGN KEY (run_id, source_id)
        REFERENCES ops.pipeline_run (run_id, source_id)
        ON DELETE CASCADE,
    CONSTRAINT ck_staging_working_reconciliation_amounts CHECK (
        (
            source_amount IS NULL AND target_amount IS NULL
            AND difference_amount IS NULL AND tolerance_amount IS NULL
        )
        OR (
            source_amount IS NOT NULL AND target_amount IS NOT NULL
            AND difference_amount IS NOT NULL AND tolerance_amount IS NOT NULL
            AND currency_code IS NOT NULL
            AND difference_amount = source_amount - target_amount
            AND tolerance_amount >= 0
        )
    ),
    CONSTRAINT ck_staging_working_reconciliation_amounts_finite CHECK (
        (source_amount IS NULL OR source_amount NOT IN
            ('NaN'::NUMERIC, 'Infinity'::NUMERIC, '-Infinity'::NUMERIC))
        AND (target_amount IS NULL OR target_amount NOT IN
            ('NaN'::NUMERIC, 'Infinity'::NUMERIC, '-Infinity'::NUMERIC))
        AND (difference_amount IS NULL OR difference_amount NOT IN
            ('NaN'::NUMERIC, 'Infinity'::NUMERIC, '-Infinity'::NUMERIC))
        AND (tolerance_amount IS NULL OR tolerance_amount NOT IN
            ('NaN'::NUMERIC, 'Infinity'::NUMERIC, '-Infinity'::NUMERIC))
    ),
    CONSTRAINT ck_staging_working_reconciliation_status
        CHECK (status IN ('warning', 'failed', 'passed')),
    CONSTRAINT ck_staging_working_reconciliation_counts_nonnegative CHECK (
        extracted_count >= 0 AND landed_count >= 0 AND accepted_count >= 0
        AND rejected_count >= 0 AND duplicate_count >= 0 AND stale_count >= 0
        AND superseded_count >= 0 AND conflicting_payload_count >= 0
        AND inserted_count >= 0 AND updated_count >= 0 AND unchanged_count >= 0
        AND target_transaction_count >= 0 AND target_ledger_effect_count >= 0
    )
);

CREATE TEMP TABLE warehouse_foundation_expected_indexes (
    schema_name TEXT NOT NULL,
    table_name TEXT NOT NULL,
    index_name TEXT NOT NULL,
    key_columns TEXT[] NOT NULL,
    is_unique BOOLEAN NOT NULL,
    nulls_not_distinct BOOLEAN NOT NULL DEFAULT FALSE,
    predicate TEXT,
    create_statement TEXT NOT NULL,
    PRIMARY KEY (schema_name, index_name)
) ON COMMIT DROP;

INSERT INTO warehouse_foundation_expected_indexes
    (schema_name, table_name, index_name, key_columns, is_unique,
     nulls_not_distinct, predicate, create_statement)
VALUES
    ('ops', 'pipeline_run', 'ix_ops_pipeline_run_source_status',
     ARRAY['source_id', 'run_status'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_pipeline_run_source_status ON ops.pipeline_run (source_id, run_status)'),
    ('ops', 'pipeline_run', 'ix_ops_pipeline_run_started',
     ARRAY['started_at'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_pipeline_run_started ON ops.pipeline_run (started_at)'),
    ('ops', 'pipeline_run', 'ix_ops_pipeline_run_source_upper',
     ARRAY['source_id', 'upper_timestamp'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_pipeline_run_source_upper ON ops.pipeline_run (source_id, upper_timestamp)'),
    ('ops', 'pipeline_watermark', 'ix_ops_pipeline_watermark_last_run',
     ARRAY['last_successful_run_id'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_pipeline_watermark_last_run ON ops.pipeline_watermark (last_successful_run_id)'),
    ('ops', 'source_file', 'ix_ops_source_file_due',
     ARRAY['source_id', 'file_state', 'expected_at'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_source_file_due ON ops.source_file (source_id, file_state, expected_at)'),
    ('ops', 'source_file', 'ix_ops_source_file_run',
     ARRAY['run_id'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_source_file_run ON ops.source_file (run_id)'),
    ('ops', 'reconciliation_result', 'uq_ops_reconciliation_result_aggregate_scope',
     ARRAY['run_id', 'source_id', 'reconciliation_scope', 'domain',
           'currency_code', 'source_revision', 'target_revision'],
     TRUE, TRUE, 'source_record_key IS NULL',
     'CREATE UNIQUE INDEX uq_ops_reconciliation_result_aggregate_scope ON ops.reconciliation_result (run_id, source_id, reconciliation_scope, domain, currency_code, source_revision, target_revision) NULLS NOT DISTINCT WHERE source_record_key IS NULL'),
    ('ops', 'reconciliation_result', 'uq_ops_reconciliation_result_record_scope',
     ARRAY['run_id', 'source_id', 'reconciliation_scope', 'domain',
           'source_record_key', 'source_revision', 'target_revision',
           'currency_code'],
     TRUE, TRUE, 'source_record_key IS NOT NULL',
     'CREATE UNIQUE INDEX uq_ops_reconciliation_result_record_scope ON ops.reconciliation_result (run_id, source_id, reconciliation_scope, domain, source_record_key, source_revision, target_revision, currency_code) NULLS NOT DISTINCT WHERE source_record_key IS NOT NULL'),
    ('ops', 'reconciliation_result', 'ix_ops_reconciliation_result_run_status',
     ARRAY['run_id', 'status'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_reconciliation_result_run_status ON ops.reconciliation_result (run_id, status)'),
    ('ops', 'quarantine_record', 'ix_ops_quarantine_record_run_status',
     ARRAY['run_id', 'status'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_quarantine_record_run_status ON ops.quarantine_record (run_id, status)'),
    ('ops', 'quarantine_record', 'ix_ops_quarantine_record_raw',
     ARRAY['raw_record_id'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_quarantine_record_raw ON ops.quarantine_record (raw_record_id)'),
    ('ops', 'alert_record', 'ix_ops_alert_record_category_last_seen',
     ARRAY['category', 'last_seen_at'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_alert_record_category_last_seen ON ops.alert_record (category, last_seen_at)'),
    ('ops', 'alert_record', 'ix_ops_alert_record_run_category',
     ARRAY['run_id', 'category', 'last_seen_at'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_alert_record_run_category ON ops.alert_record (run_id, category, last_seen_at)'),
    ('ops', 'lineage_record', 'uq_ops_lineage_record_target_version',
     ARRAY['run_id', 'raw_record_id', 'target_table', 'target_key',
           'target_row_version'],
     TRUE, TRUE, NULL,
     'CREATE UNIQUE INDEX uq_ops_lineage_record_target_version ON ops.lineage_record (run_id, raw_record_id, target_table, target_key, target_row_version) NULLS NOT DISTINCT'),
    ('ops', 'lineage_record', 'ix_ops_lineage_record_raw',
     ARRAY['raw_record_id', 'created_at'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_lineage_record_raw ON ops.lineage_record (raw_record_id, created_at)'),
    ('ops', 'lineage_record', 'ix_ops_lineage_record_target',
     ARRAY['target_table', 'target_key'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_lineage_record_target ON ops.lineage_record (target_table, target_key)'),
    ('ops', 'concurrency_lock', 'uq_ops_concurrency_lock_active_source',
     ARRAY['source_id'], TRUE, FALSE, 'status = ''acquired''',
     'CREATE UNIQUE INDEX uq_ops_concurrency_lock_active_source ON ops.concurrency_lock (source_id) WHERE status = ''acquired'''),
    ('ops', 'concurrency_lock', 'ix_ops_concurrency_lock_run_status',
     ARRAY['run_id', 'status'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_concurrency_lock_run_status ON ops.concurrency_lock (run_id, status)'),
    ('ops', 'batch_checkpoint', 'ix_ops_batch_checkpoint_status_started',
     ARRAY['status', 'started_at'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_batch_checkpoint_status_started ON ops.batch_checkpoint (status, started_at)'),
    ('ops', 'retry_attempt', 'ix_ops_retry_attempt_run_started',
     ARRAY['run_id', 'started_at'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_retry_attempt_run_started ON ops.retry_attempt (run_id, started_at)'),
    ('ops', 'unresolved_dimension_references',
     'uq_ops_unresolved_dimension_references_transaction',
     ARRAY['transaction_key', 'dimension_type', 'dimension_business_key'],
     TRUE, FALSE, 'transaction_key IS NOT NULL',
     'CREATE UNIQUE INDEX uq_ops_unresolved_dimension_references_transaction ON ops.unresolved_dimension_references (transaction_key, dimension_type, dimension_business_key) WHERE transaction_key IS NOT NULL'),
    ('ops', 'unresolved_dimension_references',
     'ix_ops_unresolved_dimension_references_run_status',
     ARRAY['run_id', 'status'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_unresolved_dimension_references_run_status ON ops.unresolved_dimension_references (run_id, status)'),
    ('ops', 'unresolved_dimension_references',
     'ix_ops_unresolved_dimension_references_retry',
     ARRAY['status', 'last_attempt_at'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_unresolved_dimension_references_retry ON ops.unresolved_dimension_references (status, last_attempt_at)'),
    ('ops', 'publication_attempt', 'ix_ops_publication_attempt_run_status',
     ARRAY['run_id', 'attempt_status', 'started_at'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_publication_attempt_run_status ON ops.publication_attempt (run_id, attempt_status, started_at)'),
    ('ops', 'committed_publication_evidence',
     'ix_ops_committed_publication_evidence_committed',
     ARRAY['run_id', 'committed_at'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_committed_publication_evidence_committed ON ops.committed_publication_evidence (run_id, committed_at)'),
    ('ops', 'publication_failure', 'ix_ops_publication_failure_run_occurred',
     ARRAY['run_id', 'occurred_at'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_ops_publication_failure_run_occurred ON ops.publication_failure (run_id, occurred_at)'),
    ('raw', 'source_record', 'ix_raw_source_record_run',
     ARRAY['run_id'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_raw_source_record_run ON raw.source_record (run_id)'),
    ('raw', 'source_record', 'ix_raw_source_record_source_revision',
     ARRAY['source_system', 'source_record_key', 'source_revision'],
     FALSE, FALSE, NULL,
     'CREATE INDEX ix_raw_source_record_source_revision ON raw.source_record (source_system, source_record_key, source_revision)'),
    ('raw', 'source_record', 'ix_raw_source_record_payload_hash',
     ARRAY['payload_hash'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_raw_source_record_payload_hash ON raw.source_record (payload_hash)'),
    ('raw', 'source_record', 'ix_raw_source_record_extracted_at',
     ARRAY['extracted_at'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_raw_source_record_extracted_at ON raw.source_record (extracted_at)'),
    ('staging', 'working_source_record', 'ix_staging_working_source_revision',
     ARRAY['run_id', 'source_system', 'source_record_key', 'source_revision'],
     FALSE, FALSE, NULL,
     'CREATE INDEX ix_staging_working_source_revision ON staging.working_source_record (run_id, source_system, source_record_key, source_revision)'),
    ('staging', 'working_canonical_transaction',
     'ix_staging_working_canonical_raw',
     ARRAY['run_id', 'raw_record_id'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_staging_working_canonical_raw ON staging.working_canonical_transaction (run_id, raw_record_id)'),
    ('staging', 'working_dimension_candidate',
     'ix_staging_working_dimension_key',
     ARRAY['run_id', 'dimension_type', 'source_system', 'dimension_business_key'],
     FALSE, FALSE, NULL,
     'CREATE INDEX ix_staging_working_dimension_key ON staging.working_dimension_candidate (run_id, dimension_type, source_system, dimension_business_key)'),
    ('staging', 'working_dimension_candidate',
     'ix_staging_working_dimension_raw',
     ARRAY['run_id', 'raw_record_id'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_staging_working_dimension_raw ON staging.working_dimension_candidate (run_id, raw_record_id)'),
    ('staging', 'working_fact_transaction',
     'ix_staging_working_fact_canonical',
     ARRAY['run_id', 'canonical_transaction_id'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_staging_working_fact_canonical ON staging.working_fact_transaction (run_id, canonical_transaction_id)'),
    ('staging', 'working_fact_finance_ledger',
     'ix_staging_working_ledger_transaction',
     ARRAY['run_id', 'working_transaction_id'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_staging_working_ledger_transaction ON staging.working_fact_finance_ledger (run_id, working_transaction_id)'),
    ('staging', 'working_reconciliation',
     'uq_staging_working_reconciliation_aggregate',
     ARRAY['run_id', 'source_id', 'reconciliation_scope', 'domain',
           'currency_code', 'source_revision', 'target_revision'],
     TRUE, TRUE, 'source_record_key IS NULL',
     'CREATE UNIQUE INDEX uq_staging_working_reconciliation_aggregate ON staging.working_reconciliation (run_id, source_id, reconciliation_scope, domain, currency_code, source_revision, target_revision) NULLS NOT DISTINCT WHERE source_record_key IS NULL'),
    ('staging', 'working_reconciliation',
     'uq_staging_working_reconciliation_record',
     ARRAY['run_id', 'source_id', 'reconciliation_scope', 'domain',
           'source_record_key', 'source_revision', 'target_revision',
           'currency_code'],
     TRUE, TRUE, 'source_record_key IS NOT NULL',
     'CREATE UNIQUE INDEX uq_staging_working_reconciliation_record ON staging.working_reconciliation (run_id, source_id, reconciliation_scope, domain, source_record_key, source_revision, target_revision, currency_code) NULLS NOT DISTINCT WHERE source_record_key IS NOT NULL'),
    ('staging', 'working_reconciliation',
     'ix_staging_working_reconciliation_status',
     ARRAY['run_id', 'status'], FALSE, FALSE, NULL,
     'CREATE INDEX ix_staging_working_reconciliation_status ON staging.working_reconciliation (run_id, status)');

DO $create_foundation_indexes$
DECLARE
    index_row RECORD;
    table_is_new BOOLEAN;
BEGIN
    FOR index_row IN
        SELECT * FROM warehouse_foundation_expected_indexes
    LOOP
        SELECT NOT existed_before
        INTO table_is_new
        FROM warehouse_foundation_init_state
        WHERE schema_name = index_row.schema_name
          AND table_name = index_row.table_name;

        IF table_is_new THEN
            EXECUTE index_row.create_statement;
        END IF;
    END LOOP;
END;
$create_foundation_indexes$;

CREATE TEMP TABLE warehouse_foundation_expected_columns (
    schema_name TEXT NOT NULL,
    table_name TEXT NOT NULL,
    column_name TEXT NOT NULL,
    formatted_type TEXT NOT NULL,
    is_not_null BOOLEAN NOT NULL,
    default_expression TEXT,
    PRIMARY KEY (schema_name, table_name, column_name)
) ON COMMIT DROP;

INSERT INTO warehouse_foundation_expected_columns
    (schema_name, table_name, column_name, formatted_type, is_not_null,
     default_expression)
VALUES
    ('ops', 'pipeline_run', 'run_id', 'uuid', TRUE, NULL),
    ('ops', 'pipeline_run', 'source_id', 'character varying(50)', TRUE, NULL),
    ('ops', 'pipeline_run', 'domain', 'character varying(30)', TRUE, NULL),
    ('ops', 'pipeline_run', 'load_mode', 'character varying(20)', TRUE, NULL),
    ('ops', 'pipeline_run', 'trigger_type', 'character varying(20)', TRUE, NULL),
    ('ops', 'pipeline_run', 'trigger_reference', 'character varying(100)', FALSE, NULL),
    ('ops', 'pipeline_run', 'run_status', 'character varying(30)', TRUE, NULL),
    ('ops', 'pipeline_run', 'lower_timestamp', 'timestamp with time zone', FALSE, NULL),
    ('ops', 'pipeline_run', 'lower_tie_breaker', 'uuid', FALSE, NULL),
    ('ops', 'pipeline_run', 'upper_timestamp', 'timestamp with time zone', FALSE, NULL),
    ('ops', 'pipeline_run', 'upper_tie_breaker', 'uuid', FALSE, NULL),
    ('ops', 'pipeline_run', 'overlap_interval', 'interval', FALSE, NULL),
    ('ops', 'pipeline_run', 'batch_size', 'integer', TRUE, NULL),
    ('ops', 'pipeline_run', 'started_at', 'timestamp with time zone', TRUE, NULL),
    ('ops', 'pipeline_run', 'finished_at', 'timestamp with time zone', FALSE, NULL),
    ('ops', 'pipeline_run', 'dbt_invocation_id', 'character varying(100)', FALSE, NULL),
    ('ops', 'pipeline_run', 'error_code', 'character varying(80)', FALSE, NULL),
    ('ops', 'pipeline_run', 'error_summary', 'character varying(1000)', FALSE, NULL),
    ('ops', 'pipeline_run', 'is_backfill', 'boolean', TRUE, NULL),
    ('ops', 'pipeline_run', 'extracted_count', 'bigint', TRUE, '0'),
    ('ops', 'pipeline_run', 'landed_count', 'bigint', TRUE, '0'),
    ('ops', 'pipeline_run', 'accepted_count', 'bigint', TRUE, '0'),
    ('ops', 'pipeline_run', 'rejected_count', 'bigint', TRUE, '0'),
    ('ops', 'pipeline_run', 'duplicate_count', 'bigint', TRUE, '0'),
    ('ops', 'pipeline_run', 'inserted_count', 'bigint', TRUE, '0'),
    ('ops', 'pipeline_run', 'updated_count', 'bigint', TRUE, '0'),
    ('ops', 'pipeline_run', 'unchanged_count', 'bigint', TRUE, '0'),
    ('ops', 'pipeline_run', 'target_count', 'bigint', TRUE, '0'),
    ('ops', 'pipeline_run', 'reconciled_count', 'bigint', TRUE, '0'),
    ('ops', 'pipeline_run', 'created_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),
    ('ops', 'pipeline_run', 'updated_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),

    ('ops', 'pipeline_watermark', 'source_id', 'character varying(50)', TRUE, NULL),
    ('ops', 'pipeline_watermark', 'normal_watermark_type', 'character varying(50)', TRUE, NULL),
    ('ops', 'pipeline_watermark', 'watermark_timestamp', 'timestamp with time zone', TRUE, NULL),
    ('ops', 'pipeline_watermark', 'tie_breaker', 'uuid', TRUE, NULL),
    ('ops', 'pipeline_watermark', 'source_revision', 'bigint', TRUE, NULL),
    ('ops', 'pipeline_watermark', 'overlap_interval', 'interval', TRUE, NULL),
    ('ops', 'pipeline_watermark', 'last_successful_run_id', 'uuid', FALSE, NULL),
    ('ops', 'pipeline_watermark', 'committed_at', 'timestamp with time zone', FALSE, NULL),
    ('ops', 'pipeline_watermark', 'status', 'character varying(20)', TRUE, NULL),
    ('ops', 'pipeline_watermark', 'created_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),

    ('ops', 'source_file', 'source_file_id', 'uuid', TRUE, NULL),
    ('ops', 'source_file', 'source_id', 'character varying(50)', TRUE, NULL),
    ('ops', 'source_file', 'partner_id', 'character varying(50)', TRUE, NULL),
    ('ops', 'source_file', 'business_date', 'date', TRUE, NULL),
    ('ops', 'source_file', 'file_identifier', 'character varying(255)', TRUE, NULL),
    ('ops', 'source_file', 'checksum_sha256', 'character(64)', FALSE, NULL),
    ('ops', 'source_file', 'expected_at', 'timestamp with time zone', FALSE, NULL),
    ('ops', 'source_file', 'arrival_at', 'timestamp with time zone', FALSE, NULL),
    ('ops', 'source_file', 'grace_interval', 'interval', TRUE, NULL),
    ('ops', 'source_file', 'file_state', 'character varying(30)', TRUE, NULL),
    ('ops', 'source_file', 'run_id', 'uuid', FALSE, NULL),
    ('ops', 'source_file', 'row_count', 'bigint', FALSE, NULL),
    ('ops', 'source_file', 'accepted_count', 'bigint', FALSE, NULL),
    ('ops', 'source_file', 'rejected_count', 'bigint', FALSE, NULL),
    ('ops', 'source_file', 'payload_location', 'character varying(1000)', FALSE, NULL),
    ('ops', 'source_file', 'created_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),
    ('ops', 'source_file', 'updated_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),

    ('ops', 'reconciliation_result', 'reconciliation_id', 'uuid', TRUE, NULL),
    ('ops', 'reconciliation_result', 'run_id', 'uuid', TRUE, NULL),
    ('ops', 'reconciliation_result', 'source_id', 'character varying(50)', TRUE, NULL),
    ('ops', 'reconciliation_result', 'reconciliation_scope', 'character varying(100)', TRUE, NULL),
    ('ops', 'reconciliation_result', 'source_record_key', 'uuid', FALSE, NULL),
    ('ops', 'reconciliation_result', 'domain', 'character varying(30)', FALSE, NULL),
    ('ops', 'reconciliation_result', 'source_revision', 'bigint', FALSE, NULL),
    ('ops', 'reconciliation_result', 'target_revision', 'bigint', FALSE, NULL),
    ('ops', 'reconciliation_result', 'currency_code', 'character(3)', FALSE, NULL),
    ('ops', 'reconciliation_result', 'extracted_count', 'bigint', TRUE, '0'),
    ('ops', 'reconciliation_result', 'landed_count', 'bigint', TRUE, '0'),
    ('ops', 'reconciliation_result', 'accepted_count', 'bigint', TRUE, '0'),
    ('ops', 'reconciliation_result', 'rejected_count', 'bigint', TRUE, '0'),
    ('ops', 'reconciliation_result', 'duplicate_count', 'bigint', TRUE, '0'),
    ('ops', 'reconciliation_result', 'stale_count', 'bigint', TRUE, '0'),
    ('ops', 'reconciliation_result', 'superseded_count', 'bigint', TRUE, '0'),
    ('ops', 'reconciliation_result', 'conflicting_payload_count', 'bigint', TRUE, '0'),
    ('ops', 'reconciliation_result', 'inserted_count', 'bigint', TRUE, '0'),
    ('ops', 'reconciliation_result', 'updated_count', 'bigint', TRUE, '0'),
    ('ops', 'reconciliation_result', 'unchanged_count', 'bigint', TRUE, '0'),
    ('ops', 'reconciliation_result', 'target_transaction_count', 'bigint', TRUE, '0'),
    ('ops', 'reconciliation_result', 'target_ledger_effect_count', 'bigint', TRUE, '0'),
    ('ops', 'reconciliation_result', 'source_amount', 'numeric(38,6)', FALSE, NULL),
    ('ops', 'reconciliation_result', 'target_amount', 'numeric(38,6)', FALSE, NULL),
    ('ops', 'reconciliation_result', 'difference_amount', 'numeric(38,6)', FALSE, NULL),
    ('ops', 'reconciliation_result', 'tolerance_amount', 'numeric(38,6)', FALSE, NULL),
    ('ops', 'reconciliation_result', 'status', 'character varying(20)', TRUE, NULL),
    ('ops', 'reconciliation_result', 'reason', 'character varying(1000)', FALSE, NULL),
    ('ops', 'reconciliation_result', 'published', 'boolean', TRUE, 'false'),
    ('ops', 'reconciliation_result', 'created_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),

    ('ops', 'quarantine_record', 'quarantine_id', 'uuid', TRUE, NULL),
    ('ops', 'quarantine_record', 'run_id', 'uuid', TRUE, NULL),
    ('ops', 'quarantine_record', 'raw_record_id', 'uuid', FALSE, NULL),
    ('ops', 'quarantine_record', 'source_id', 'character varying(50)', TRUE, NULL),
    ('ops', 'quarantine_record', 'source_record_key_original', 'text', FALSE, NULL),
    ('ops', 'quarantine_record', 'source_entity_type', 'character varying(50)', TRUE, NULL),
    ('ops', 'quarantine_record', 'source_identifier_type', 'character varying(50)', TRUE, NULL),
    ('ops', 'quarantine_record', 'source_identifier_mapping_version', 'character varying(20)', TRUE, NULL),
    ('ops', 'quarantine_record', 'source_revision', 'bigint', FALSE, NULL),
    ('ops', 'quarantine_record', 'payload_hash', 'character(64)', TRUE, NULL),
    ('ops', 'quarantine_record', 'rule_id', 'character varying(80)', TRUE, NULL),
    ('ops', 'quarantine_record', 'reason', 'character varying(1000)', TRUE, NULL),
    ('ops', 'quarantine_record', 'classification', 'character varying(30)', TRUE, NULL),
    ('ops', 'quarantine_record', 'status', 'character varying(20)', TRUE, NULL),
    ('ops', 'quarantine_record', 'corrected_payload_location', 'character varying(1000)', FALSE, NULL),
    ('ops', 'quarantine_record', 'reprocessing_run_id', 'uuid', FALSE, NULL),
    ('ops', 'quarantine_record', 'created_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),
    ('ops', 'quarantine_record', 'updated_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),

    ('ops', 'alert_record', 'alert_id', 'uuid', TRUE, NULL),
    ('ops', 'alert_record', 'run_id', 'uuid', FALSE, NULL),
    ('ops', 'alert_record', 'source_id', 'character varying(50)', FALSE, NULL),
    ('ops', 'alert_record', 'domain', 'character varying(30)', FALSE, NULL),
    ('ops', 'alert_record', 'severity', 'character varying(20)', TRUE, NULL),
    ('ops', 'alert_record', 'category', 'character varying(40)', TRUE, NULL),
    ('ops', 'alert_record', 'safe_summary', 'character varying(1000)', TRUE, NULL),
    ('ops', 'alert_record', 'occurrence_count', 'bigint', TRUE, '1'),
    ('ops', 'alert_record', 'first_seen_at', 'timestamp with time zone', TRUE, NULL),
    ('ops', 'alert_record', 'last_seen_at', 'timestamp with time zone', TRUE, NULL),

    ('ops', 'lineage_record', 'lineage_id', 'uuid', TRUE, NULL),
    ('ops', 'lineage_record', 'run_id', 'uuid', TRUE, NULL),
    ('ops', 'lineage_record', 'raw_record_id', 'uuid', TRUE, NULL),
    ('ops', 'lineage_record', 'canonical_transaction_id', 'uuid', FALSE, NULL),
    ('ops', 'lineage_record', 'source_system', 'character varying(50)', TRUE, NULL),
    ('ops', 'lineage_record', 'source_entity_type', 'character varying(50)', TRUE, NULL),
    ('ops', 'lineage_record', 'source_identifier_type', 'character varying(50)', TRUE, NULL),
    ('ops', 'lineage_record', 'source_identifier_mapping_version', 'character varying(20)', TRUE, NULL),
    ('ops', 'lineage_record', 'source_record_key', 'uuid', FALSE, NULL),
    ('ops', 'lineage_record', 'source_record_key_original', 'text', FALSE, NULL),
    ('ops', 'lineage_record', 'source_revision', 'bigint', FALSE, NULL),
    ('ops', 'lineage_record', 'validation_classification', 'character varying(30)', TRUE, NULL),
    ('ops', 'lineage_record', 'target_table', 'character varying(100)', TRUE, NULL),
    ('ops', 'lineage_record', 'target_key', 'character varying(255)', TRUE, NULL),
    ('ops', 'lineage_record', 'target_row_version', 'character varying(100)', FALSE, NULL),
    ('ops', 'lineage_record', 'dbt_model', 'character varying(100)', FALSE, NULL),
    ('ops', 'lineage_record', 'created_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),

    ('ops', 'concurrency_lock', 'lock_id', 'uuid', TRUE, NULL),
    ('ops', 'concurrency_lock', 'run_id', 'uuid', TRUE, NULL),
    ('ops', 'concurrency_lock', 'source_id', 'character varying(50)', TRUE, NULL),
    ('ops', 'concurrency_lock', 'lock_owner', 'character varying(255)', TRUE, NULL),
    ('ops', 'concurrency_lock', 'backend_pid', 'integer', TRUE, NULL),
    ('ops', 'concurrency_lock', 'lower_timestamp', 'timestamp with time zone', FALSE, NULL),
    ('ops', 'concurrency_lock', 'lower_tie_breaker', 'uuid', FALSE, NULL),
    ('ops', 'concurrency_lock', 'upper_timestamp', 'timestamp with time zone', FALSE, NULL),
    ('ops', 'concurrency_lock', 'upper_tie_breaker', 'uuid', FALSE, NULL),
    ('ops', 'concurrency_lock', 'status', 'character varying(20)', TRUE, NULL),
    ('ops', 'concurrency_lock', 'acquired_at', 'timestamp with time zone', TRUE, NULL),
    ('ops', 'concurrency_lock', 'released_at', 'timestamp with time zone', FALSE, NULL),
    ('ops', 'concurrency_lock', 'created_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),

    ('ops', 'batch_checkpoint', 'run_id', 'uuid', TRUE, NULL),
    ('ops', 'batch_checkpoint', 'batch_number', 'integer', TRUE, NULL),
    ('ops', 'batch_checkpoint', 'lower_timestamp', 'timestamp with time zone', FALSE, NULL),
    ('ops', 'batch_checkpoint', 'lower_tie_breaker', 'uuid', FALSE, NULL),
    ('ops', 'batch_checkpoint', 'upper_timestamp', 'timestamp with time zone', FALSE, NULL),
    ('ops', 'batch_checkpoint', 'upper_tie_breaker', 'uuid', FALSE, NULL),
    ('ops', 'batch_checkpoint', 'expected_record_count', 'bigint', TRUE, NULL),
    ('ops', 'batch_checkpoint', 'landed_record_count', 'bigint', TRUE, NULL),
    ('ops', 'batch_checkpoint', 'accepted_record_count', 'bigint', TRUE, NULL),
    ('ops', 'batch_checkpoint', 'rejected_record_count', 'bigint', TRUE, NULL),
    ('ops', 'batch_checkpoint', 'duplicate_record_count', 'bigint', TRUE, NULL),
    ('ops', 'batch_checkpoint', 'inserted_record_count', 'bigint', TRUE, NULL),
    ('ops', 'batch_checkpoint', 'updated_record_count', 'bigint', TRUE, NULL),
    ('ops', 'batch_checkpoint', 'unchanged_record_count', 'bigint', TRUE, NULL),
    ('ops', 'batch_checkpoint', 'payload_checksum', 'character(64)', FALSE, NULL),
    ('ops', 'batch_checkpoint', 'status', 'character varying(20)', TRUE, NULL),
    ('ops', 'batch_checkpoint', 'started_at', 'timestamp with time zone', FALSE, NULL),
    ('ops', 'batch_checkpoint', 'finished_at', 'timestamp with time zone', FALSE, NULL),

    ('ops', 'retry_attempt', 'retry_id', 'uuid', TRUE, NULL),
    ('ops', 'retry_attempt', 'run_id', 'uuid', TRUE, NULL),
    ('ops', 'retry_attempt', 'attempt_number', 'bigint', TRUE, NULL),
    ('ops', 'retry_attempt', 'retry_status', 'character varying(20)', TRUE, NULL),
    ('ops', 'retry_attempt', 'source_id', 'character varying(50)', TRUE, NULL),
    ('ops', 'retry_attempt', 'safe_checkpoint', 'character varying(100)', FALSE, NULL),
    ('ops', 'retry_attempt', 'started_at', 'timestamp with time zone', TRUE, NULL),
    ('ops', 'retry_attempt', 'finished_at', 'timestamp with time zone', FALSE, NULL),
    ('ops', 'retry_attempt', 'created_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),

    ('ops', 'unresolved_dimension_references', 'unresolved_reference_id', 'uuid', TRUE, NULL),
    ('ops', 'unresolved_dimension_references', 'run_id', 'uuid', TRUE, NULL),
    ('ops', 'unresolved_dimension_references', 'transaction_key', 'bigint', FALSE, NULL),
    ('ops', 'unresolved_dimension_references', 'dimension_type', 'character varying(50)', TRUE, NULL),
    ('ops', 'unresolved_dimension_references', 'dimension_business_key', 'character varying(255)', TRUE, NULL),
    ('ops', 'unresolved_dimension_references', 'event_timestamp', 'timestamp with time zone', TRUE, NULL),
    ('ops', 'unresolved_dimension_references', 'status', 'character varying(20)', TRUE, NULL),
    ('ops', 'unresolved_dimension_references', 'retry_count', 'integer', TRUE, '0'),
    ('ops', 'unresolved_dimension_references', 'last_attempt_at', 'timestamp with time zone', FALSE, NULL),
    ('ops', 'unresolved_dimension_references', 'rematched_dimension_key', 'bigint', FALSE, NULL),
    ('ops', 'unresolved_dimension_references', 'rematch_run_id', 'uuid', FALSE, NULL),
    ('ops', 'unresolved_dimension_references', 'audit_payload', 'jsonb', FALSE, NULL),
    ('ops', 'unresolved_dimension_references', 'created_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),

    ('ops', 'publication_attempt', 'attempt_id', 'uuid', TRUE, NULL),
    ('ops', 'publication_attempt', 'run_id', 'uuid', TRUE, NULL),
    ('ops', 'publication_attempt', 'attempt_number', 'bigint', TRUE, NULL),
    ('ops', 'publication_attempt', 'attempt_status', 'character varying(20)', TRUE, NULL),
    ('ops', 'publication_attempt', 'lock_owner', 'character varying(255)', FALSE, NULL),
    ('ops', 'publication_attempt', 'started_at', 'timestamp with time zone', TRUE, NULL),
    ('ops', 'publication_attempt', 'finished_at', 'timestamp with time zone', FALSE, NULL),
    ('ops', 'publication_attempt', 'proposed_watermark_timestamp', 'timestamp with time zone', FALSE, NULL),
    ('ops', 'publication_attempt', 'proposed_watermark_tie_breaker', 'uuid', FALSE, NULL),
    ('ops', 'publication_attempt', 'reconciliation_id', 'uuid', FALSE, NULL),
    ('ops', 'publication_attempt', 'dbt_invocation_id', 'character varying(100)', FALSE, NULL),

    ('ops', 'committed_publication_evidence', 'evidence_id', 'uuid', TRUE, NULL),
    ('ops', 'committed_publication_evidence', 'attempt_id', 'uuid', TRUE, NULL),
    ('ops', 'committed_publication_evidence', 'run_id', 'uuid', TRUE, NULL),
    ('ops', 'committed_publication_evidence', 'attempt_number', 'bigint', TRUE, NULL),
    ('ops', 'committed_publication_evidence', 'source_id', 'character varying(50)', TRUE, NULL),
    ('ops', 'committed_publication_evidence', 'source_revision_upper_bound', 'bigint', TRUE, NULL),
    ('ops', 'committed_publication_evidence', 'cursor_upper_timestamp', 'timestamp with time zone', TRUE, NULL),
    ('ops', 'committed_publication_evidence', 'cursor_upper_tie_breaker', 'uuid', TRUE, NULL),
    ('ops', 'committed_publication_evidence', 'committed_at', 'timestamp with time zone', TRUE, NULL),
    ('ops', 'committed_publication_evidence', 'watermark_timestamp', 'timestamp with time zone', TRUE, NULL),
    ('ops', 'committed_publication_evidence', 'watermark_tie_breaker', 'uuid', TRUE, NULL),
    ('ops', 'committed_publication_evidence', 'reconciliation_id', 'uuid', TRUE, NULL),
    ('ops', 'committed_publication_evidence', 'dbt_invocation_id', 'character varying(100)', FALSE, NULL),
    ('ops', 'committed_publication_evidence', 'published_transaction_count', 'bigint', TRUE, NULL),
    ('ops', 'committed_publication_evidence', 'published_ledger_effect_count', 'bigint', TRUE, NULL),
    ('ops', 'committed_publication_evidence', 'payload_hash', 'character(64)', FALSE, NULL),

    ('ops', 'publication_failure', 'failure_id', 'uuid', TRUE, NULL),
    ('ops', 'publication_failure', 'attempt_id', 'uuid', TRUE, NULL),
    ('ops', 'publication_failure', 'run_id', 'uuid', TRUE, NULL),
    ('ops', 'publication_failure', 'failed_phase', 'character varying(50)', TRUE, NULL),
    ('ops', 'publication_failure', 'error_code', 'character varying(80)', TRUE, NULL),
    ('ops', 'publication_failure', 'error_class', 'character varying(40)', TRUE, NULL),
    ('ops', 'publication_failure', 'sanitized_message', 'character varying(1000)', TRUE, NULL),
    ('ops', 'publication_failure', 'sqlstate', 'character varying(5)', FALSE, NULL),
    ('ops', 'publication_failure', 'lock_owner', 'character varying(255)', FALSE, NULL),
    ('ops', 'publication_failure', 'retryable', 'boolean', TRUE, NULL),
    ('ops', 'publication_failure', 'occurred_at', 'timestamp with time zone', TRUE, NULL),
    ('ops', 'publication_failure', 'recorded_at', 'timestamp with time zone', TRUE, NULL),

    ('raw', 'source_record', 'raw_record_id', 'uuid', TRUE, NULL),
    ('raw', 'source_record', 'run_id', 'uuid', TRUE, NULL),
    ('raw', 'source_record', 'source_id', 'character varying(50)', TRUE, NULL),
    ('raw', 'source_record', 'source_system', 'character varying(50)', TRUE, NULL),
    ('raw', 'source_record', 'source_entity_type', 'character varying(50)', TRUE, NULL),
    ('raw', 'source_record', 'source_identifier_type', 'character varying(50)', TRUE, NULL),
    ('raw', 'source_record', 'source_identifier_mapping_version', 'character varying(20)', TRUE, NULL),
    ('raw', 'source_record', 'source_record_key', 'uuid', FALSE, NULL),
    ('raw', 'source_record', 'source_record_key_original', 'text', FALSE, NULL),
    ('raw', 'source_record', 'source_revision', 'bigint', FALSE, NULL),
    ('raw', 'source_record', 'source_update_timestamp', 'timestamp with time zone', FALSE, NULL),
    ('raw', 'source_record', 'source_event_timestamp', 'timestamp with time zone', FALSE, NULL),
    ('raw', 'source_record', 'schema_version', 'character varying(30)', TRUE, NULL),
    ('raw', 'source_record', 'payload_hash', 'character(64)', TRUE, NULL),
    ('raw', 'source_record', 'raw_payload', 'jsonb', FALSE, NULL),
    ('raw', 'source_record', 'landing_location', 'character varying(1000)', FALSE, NULL),
    ('raw', 'source_record', 'source_location', 'character varying(1000)', FALSE, NULL),
    ('raw', 'source_record', 'source_row_number', 'bigint', FALSE, NULL),
    ('raw', 'source_record', 'extracted_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),
    ('raw', 'source_record', 'created_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),

    ('staging', 'working_source_record', 'run_id', 'uuid', TRUE, NULL),
    ('staging', 'working_source_record', 'raw_record_id', 'uuid', TRUE, NULL),
    ('staging', 'working_source_record', 'source_system', 'character varying(50)', TRUE, NULL),
    ('staging', 'working_source_record', 'source_entity_type', 'character varying(50)', TRUE, NULL),
    ('staging', 'working_source_record', 'source_identifier_type', 'character varying(50)', TRUE, NULL),
    ('staging', 'working_source_record', 'source_identifier_mapping_version', 'character varying(20)', TRUE, NULL),
    ('staging', 'working_source_record', 'source_record_key', 'uuid', FALSE, NULL),
    ('staging', 'working_source_record', 'source_record_key_original', 'text', FALSE, NULL),
    ('staging', 'working_source_record', 'source_revision', 'bigint', FALSE, NULL),
    ('staging', 'working_source_record', 'payload_hash', 'character(64)', TRUE, NULL),
    ('staging', 'working_source_record', 'classification', 'character varying(30)', TRUE, NULL),
    ('staging', 'working_source_record', 'created_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),

    ('staging', 'working_canonical_transaction', 'run_id', 'uuid', TRUE, NULL),
    ('staging', 'working_canonical_transaction', 'canonical_transaction_id', 'uuid', TRUE, NULL),
    ('staging', 'working_canonical_transaction', 'raw_record_id', 'uuid', TRUE, NULL),
    ('staging', 'working_canonical_transaction', 'source_system', 'character varying(50)', TRUE, NULL),
    ('staging', 'working_canonical_transaction', 'source_transaction_id', 'uuid', TRUE, NULL),
    ('staging', 'working_canonical_transaction', 'source_revision', 'bigint', TRUE, NULL),
    ('staging', 'working_canonical_transaction', 'source_update_timestamp', 'timestamp with time zone', FALSE, NULL),
    ('staging', 'working_canonical_transaction', 'source_event_timestamp', 'timestamp with time zone', TRUE, NULL),
    ('staging', 'working_canonical_transaction', 'domain', 'character varying(30)', TRUE, NULL),
    ('staging', 'working_canonical_transaction', 'transaction_type', 'character varying(50)', TRUE, NULL),
    ('staging', 'working_canonical_transaction', 'amount', 'numeric(38,6)', TRUE, NULL),
    ('staging', 'working_canonical_transaction', 'currency_code', 'character(3)', TRUE, NULL),
    ('staging', 'working_canonical_transaction', 'source_sign', 'smallint', TRUE, NULL),
    ('staging', 'working_canonical_transaction', 'payload_hash', 'character(64)', TRUE, NULL),
    ('staging', 'working_canonical_transaction', 'classification', 'character varying(30)', TRUE, NULL),
    ('staging', 'working_canonical_transaction', 'domain_extension', 'jsonb', FALSE, NULL),
    ('staging', 'working_canonical_transaction', 'created_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),

    ('staging', 'working_dimension_candidate', 'run_id', 'uuid', TRUE, NULL),
    ('staging', 'working_dimension_candidate', 'dimension_candidate_id', 'uuid', TRUE, NULL),
    ('staging', 'working_dimension_candidate', 'raw_record_id', 'uuid', TRUE, NULL),
    ('staging', 'working_dimension_candidate', 'dimension_type', 'character varying(50)', TRUE, NULL),
    ('staging', 'working_dimension_candidate', 'source_system', 'character varying(50)', TRUE, NULL),
    ('staging', 'working_dimension_candidate', 'dimension_business_key', 'character varying(255)', TRUE, NULL),
    ('staging', 'working_dimension_candidate', 'source_revision', 'bigint', FALSE, NULL),
    ('staging', 'working_dimension_candidate', 'source_update_timestamp', 'timestamp with time zone', FALSE, NULL),
    ('staging', 'working_dimension_candidate', 'effective_start_at', 'timestamp with time zone', FALSE, NULL),
    ('staging', 'working_dimension_candidate', 'effective_end_at', 'timestamp with time zone', FALSE, NULL),
    ('staging', 'working_dimension_candidate', 'is_current', 'boolean', FALSE, NULL),
    ('staging', 'working_dimension_candidate', 'attribute_payload', 'jsonb', TRUE, NULL),
    ('staging', 'working_dimension_candidate', 'payload_hash', 'character(64)', TRUE, NULL),
    ('staging', 'working_dimension_candidate', 'created_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),

    ('staging', 'working_fact_transaction', 'run_id', 'uuid', TRUE, NULL),
    ('staging', 'working_fact_transaction', 'working_transaction_id', 'uuid', TRUE, NULL),
    ('staging', 'working_fact_transaction', 'canonical_transaction_id', 'uuid', TRUE, NULL),
    ('staging', 'working_fact_transaction', 'source_system', 'character varying(50)', TRUE, NULL),
    ('staging', 'working_fact_transaction', 'domain', 'character varying(30)', TRUE, NULL),
    ('staging', 'working_fact_transaction', 'source_transaction_id', 'uuid', TRUE, NULL),
    ('staging', 'working_fact_transaction', 'source_revision', 'bigint', TRUE, NULL),
    ('staging', 'working_fact_transaction', 'transaction_type', 'character varying(50)', TRUE, NULL),
    ('staging', 'working_fact_transaction', 'transaction_timestamp', 'timestamp with time zone', TRUE, NULL),
    ('staging', 'working_fact_transaction', 'currency_code', 'character(3)', TRUE, NULL),
    ('staging', 'working_fact_transaction', 'transaction_amount', 'numeric(38,6)', TRUE, NULL),
    ('staging', 'working_fact_transaction', 'source_sign', 'smallint', TRUE, NULL),
    ('staging', 'working_fact_transaction', 'account_natural_key', 'uuid', FALSE, NULL),
    ('staging', 'working_fact_transaction', 'destination_account_natural_key', 'uuid', FALSE, NULL),
    ('staging', 'working_fact_transaction', 'created_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),

    ('staging', 'working_fact_finance_ledger', 'run_id', 'uuid', TRUE, NULL),
    ('staging', 'working_fact_finance_ledger', 'working_ledger_id', 'uuid', TRUE, NULL),
    ('staging', 'working_fact_finance_ledger', 'working_transaction_id', 'uuid', TRUE, NULL),
    ('staging', 'working_fact_finance_ledger', 'ledger_effect_id', 'uuid', TRUE, NULL),
    ('staging', 'working_fact_finance_ledger', 'source_transaction_id', 'uuid', TRUE, NULL),
    ('staging', 'working_fact_finance_ledger', 'source_revision', 'bigint', TRUE, NULL),
    ('staging', 'working_fact_finance_ledger', 'source_account_natural_key', 'uuid', TRUE, NULL),
    ('staging', 'working_fact_finance_ledger', 'ledger_effect', 'character varying(20)', TRUE, NULL),
    ('staging', 'working_fact_finance_ledger', 'signed_amount', 'numeric(38,6)', TRUE, NULL),
    ('staging', 'working_fact_finance_ledger', 'currency_code', 'character(3)', TRUE, NULL),
    ('staging', 'working_fact_finance_ledger', 'effect_timestamp', 'timestamp with time zone', TRUE, NULL),
    ('staging', 'working_fact_finance_ledger', 'created_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP'),

    ('staging', 'working_reconciliation', 'working_reconciliation_id', 'uuid', TRUE, NULL),
    ('staging', 'working_reconciliation', 'run_id', 'uuid', TRUE, NULL),
    ('staging', 'working_reconciliation', 'source_id', 'character varying(50)', TRUE, NULL),
    ('staging', 'working_reconciliation', 'reconciliation_scope', 'character varying(100)', TRUE, NULL),
    ('staging', 'working_reconciliation', 'source_record_key', 'uuid', FALSE, NULL),
    ('staging', 'working_reconciliation', 'domain', 'character varying(30)', FALSE, NULL),
    ('staging', 'working_reconciliation', 'source_revision', 'bigint', FALSE, NULL),
    ('staging', 'working_reconciliation', 'target_revision', 'bigint', FALSE, NULL),
    ('staging', 'working_reconciliation', 'currency_code', 'character(3)', FALSE, NULL),
    ('staging', 'working_reconciliation', 'extracted_count', 'bigint', TRUE, '0'),
    ('staging', 'working_reconciliation', 'landed_count', 'bigint', TRUE, '0'),
    ('staging', 'working_reconciliation', 'accepted_count', 'bigint', TRUE, '0'),
    ('staging', 'working_reconciliation', 'rejected_count', 'bigint', TRUE, '0'),
    ('staging', 'working_reconciliation', 'duplicate_count', 'bigint', TRUE, '0'),
    ('staging', 'working_reconciliation', 'stale_count', 'bigint', TRUE, '0'),
    ('staging', 'working_reconciliation', 'superseded_count', 'bigint', TRUE, '0'),
    ('staging', 'working_reconciliation', 'conflicting_payload_count', 'bigint', TRUE, '0'),
    ('staging', 'working_reconciliation', 'inserted_count', 'bigint', TRUE, '0'),
    ('staging', 'working_reconciliation', 'updated_count', 'bigint', TRUE, '0'),
    ('staging', 'working_reconciliation', 'unchanged_count', 'bigint', TRUE, '0'),
    ('staging', 'working_reconciliation', 'target_transaction_count', 'bigint', TRUE, '0'),
    ('staging', 'working_reconciliation', 'target_ledger_effect_count', 'bigint', TRUE, '0'),
    ('staging', 'working_reconciliation', 'source_amount', 'numeric(38,6)', FALSE, NULL),
    ('staging', 'working_reconciliation', 'target_amount', 'numeric(38,6)', FALSE, NULL),
    ('staging', 'working_reconciliation', 'difference_amount', 'numeric(38,6)', FALSE, NULL),
    ('staging', 'working_reconciliation', 'tolerance_amount', 'numeric(38,6)', FALSE, NULL),
    ('staging', 'working_reconciliation', 'status', 'character varying(20)', TRUE, NULL),
    ('staging', 'working_reconciliation', 'reason', 'character varying(1000)', FALSE, NULL),
    ('staging', 'working_reconciliation', 'created_at', 'timestamp with time zone', TRUE, 'CURRENT_TIMESTAMP');

DO $validate_foundation_columns$
DECLARE
    mismatch TEXT;
BEGIN
    IF EXISTS (
        SELECT 1
        FROM warehouse_foundation_init_state s
        JOIN pg_class c ON c.oid = to_regclass(format('%I.%I', s.schema_name, s.table_name))
        WHERE c.relkind <> 'r'
    ) THEN
        RAISE EXCEPTION
            'Schema drift: a required foundation relation is not an ordinary table.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM warehouse_foundation_init_state s
        LEFT JOIN pg_class c ON c.oid = to_regclass(format('%I.%I', s.schema_name, s.table_name))
        WHERE c.oid IS NULL
    ) THEN
        RAISE EXCEPTION 'Schema drift: a required foundation table is missing.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM warehouse_foundation_expected_columns e
        JOIN pg_class c
          ON c.oid = to_regclass(format('%I.%I', e.schema_name, e.table_name))
        JOIN pg_attribute a ON a.attrelid = c.oid
        WHERE a.attnum > 0
          AND NOT a.attisdropped
          AND (a.attidentity <> '' OR a.attgenerated <> '')
    ) THEN
        RAISE EXCEPTION
            'Schema drift: unexpected identity or generated column in a foundation table.';
    END IF;

    WITH actual_columns AS (
        SELECT n.nspname::TEXT AS schema_name,
               c.relname::TEXT AS table_name,
               a.attname::TEXT AS column_name,
               format_type(a.atttypid, a.atttypmod) AS formatted_type,
               a.attnotnull AS is_not_null,
               pg_get_expr(d.adbin, d.adrelid) AS default_expression
        FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        JOIN pg_attribute a ON a.attrelid = c.oid
        LEFT JOIN pg_attrdef d
          ON d.adrelid = a.attrelid
         AND d.adnum = a.attnum
        WHERE (n.nspname, c.relname) IN (
            SELECT schema_name, table_name
            FROM warehouse_foundation_init_state
        )
          AND a.attnum > 0
          AND NOT a.attisdropped
    ),
    differences AS (
        (
            SELECT schema_name, table_name, column_name, formatted_type,
                   is_not_null, default_expression
            FROM warehouse_foundation_expected_columns
            EXCEPT
            SELECT schema_name, table_name, column_name, formatted_type,
                   is_not_null, default_expression
            FROM actual_columns
        )
        UNION ALL
        (
            SELECT schema_name, table_name, column_name, formatted_type,
                   is_not_null, default_expression
            FROM actual_columns
            EXCEPT
            SELECT schema_name, table_name, column_name, formatted_type,
                   is_not_null, default_expression
            FROM warehouse_foundation_expected_columns
        )
    )
    SELECT string_agg(
               format('%I.%I.%I type=%s not_null=%s default=%s',
                      schema_name, table_name, column_name, formatted_type,
                      is_not_null, COALESCE(default_expression, '<none>')),
               '; '
           )
    INTO mismatch
    FROM differences;

    IF mismatch IS NOT NULL THEN
        RAISE EXCEPTION 'Schema drift: column inventory mismatch: %', mismatch;
    END IF;
END;
$validate_foundation_columns$;

CREATE TEMP TABLE warehouse_foundation_expected_constraints (
    schema_name TEXT NOT NULL,
    table_name TEXT NOT NULL,
    constraint_name TEXT NOT NULL,
    constraint_type CHAR(1) NOT NULL,
    key_columns TEXT[],
    referenced_schema TEXT,
    referenced_table TEXT,
    referenced_columns TEXT[],
    update_action CHAR(1),
    delete_action CHAR(1),
    PRIMARY KEY (schema_name, table_name, constraint_name)
) ON COMMIT DROP;

INSERT INTO warehouse_foundation_expected_constraints
    (schema_name, table_name, constraint_name, constraint_type, key_columns,
     referenced_schema, referenced_table, referenced_columns,
     update_action, delete_action)
VALUES
    ('ops', 'pipeline_run', 'pk_ops_pipeline_run', 'p', ARRAY['run_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'pipeline_run', 'uq_ops_pipeline_run_run_source', 'u', ARRAY['run_id', 'source_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'pipeline_run', 'ck_ops_pipeline_run_load_mode', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'pipeline_run', 'ck_ops_pipeline_run_domain', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'pipeline_run', 'ck_ops_pipeline_run_status', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'pipeline_run', 'ck_ops_pipeline_run_counts_nonnegative', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'pipeline_run', 'ck_ops_pipeline_run_lower_cursor_pair', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'pipeline_run', 'ck_ops_pipeline_run_upper_cursor_pair', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'pipeline_run', 'ck_ops_pipeline_run_cursor_bounds_order', 'c', NULL, NULL, NULL, NULL, NULL, NULL),

    ('ops', 'pipeline_watermark', 'pk_ops_pipeline_watermark', 'p', ARRAY['source_id', 'normal_watermark_type'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'pipeline_watermark', 'fk_ops_pipeline_watermark_run_source', 'f', ARRAY['last_successful_run_id', 'source_id'], 'ops', 'pipeline_run', ARRAY['run_id', 'source_id'], 'a', 'r'),

    ('ops', 'source_file', 'pk_ops_source_file', 'p', ARRAY['source_file_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'source_file', 'uq_ops_source_file_schedule', 'u', ARRAY['source_id', 'partner_id', 'business_date', 'file_identifier'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'source_file', 'fk_ops_source_file_run_source', 'f', ARRAY['run_id', 'source_id'], 'ops', 'pipeline_run', ARRAY['run_id', 'source_id'], 'a', 'r'),
    ('ops', 'source_file', 'ck_ops_source_file_state', 'c', NULL, NULL, NULL, NULL, NULL, NULL),

    ('ops', 'reconciliation_result', 'pk_ops_reconciliation_result', 'p', ARRAY['reconciliation_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'reconciliation_result', 'uq_ops_reconciliation_result_run_id', 'u', ARRAY['run_id', 'reconciliation_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'reconciliation_result', 'fk_ops_reconciliation_result_run_source', 'f', ARRAY['run_id', 'source_id'], 'ops', 'pipeline_run', ARRAY['run_id', 'source_id'], 'a', 'r'),
    ('ops', 'reconciliation_result', 'ck_ops_reconciliation_result_status', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'reconciliation_result', 'ck_ops_reconciliation_result_counts_nonnegative', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'reconciliation_result', 'ck_ops_reconciliation_result_amounts', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'reconciliation_result', 'ck_ops_reconciliation_result_amounts_finite', 'c', NULL, NULL, NULL, NULL, NULL, NULL),

    ('ops', 'alert_record', 'pk_ops_alert_record', 'p', ARRAY['alert_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'alert_record', 'ck_ops_alert_record_run_source_pair', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'alert_record', 'fk_ops_alert_record_run_source', 'f', ARRAY['run_id', 'source_id'], 'ops', 'pipeline_run', ARRAY['run_id', 'source_id'], 'a', 'r'),
    ('ops', 'alert_record', 'ck_ops_alert_record_category', 'c', NULL, NULL, NULL, NULL, NULL, NULL),

    ('ops', 'concurrency_lock', 'pk_ops_concurrency_lock', 'p', ARRAY['lock_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'concurrency_lock', 'fk_ops_concurrency_lock_run_source', 'f', ARRAY['run_id', 'source_id'], 'ops', 'pipeline_run', ARRAY['run_id', 'source_id'], 'a', 'r'),
    ('ops', 'concurrency_lock', 'ck_ops_concurrency_lock_status', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'concurrency_lock', 'ck_ops_concurrency_lock_release', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'concurrency_lock', 'ck_ops_concurrency_lock_lower_cursor_pair', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'concurrency_lock', 'ck_ops_concurrency_lock_upper_cursor_pair', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'concurrency_lock', 'ck_ops_concurrency_lock_cursor_bounds_order', 'c', NULL, NULL, NULL, NULL, NULL, NULL),

    ('ops', 'batch_checkpoint', 'pk_ops_batch_checkpoint', 'p', ARRAY['run_id', 'batch_number'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'batch_checkpoint', 'fk_ops_batch_checkpoint_run', 'f', ARRAY['run_id'], 'ops', 'pipeline_run', ARRAY['run_id'], 'a', 'r'),
    ('ops', 'batch_checkpoint', 'ck_ops_batch_checkpoint_status', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'batch_checkpoint', 'ck_ops_batch_checkpoint_counts_nonnegative', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'batch_checkpoint', 'ck_ops_batch_checkpoint_lower_cursor_pair', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'batch_checkpoint', 'ck_ops_batch_checkpoint_upper_cursor_pair', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'batch_checkpoint', 'ck_ops_batch_checkpoint_cursor_bounds_order', 'c', NULL, NULL, NULL, NULL, NULL, NULL),

    ('ops', 'retry_attempt', 'pk_ops_retry_attempt', 'p', ARRAY['retry_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'retry_attempt', 'uq_ops_retry_attempt_run_number', 'u', ARRAY['run_id', 'attempt_number'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'retry_attempt', 'fk_ops_retry_attempt_run_source', 'f', ARRAY['run_id', 'source_id'], 'ops', 'pipeline_run', ARRAY['run_id', 'source_id'], 'a', 'r'),
    ('ops', 'retry_attempt', 'ck_ops_retry_attempt_status', 'c', NULL, NULL, NULL, NULL, NULL, NULL),

    ('ops', 'unresolved_dimension_references', 'pk_ops_unresolved_dimension_references', 'p', ARRAY['unresolved_reference_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'unresolved_dimension_references', 'fk_ops_unresolved_dimension_references_run', 'f', ARRAY['run_id'], 'ops', 'pipeline_run', ARRAY['run_id'], 'a', 'r'),
    ('ops', 'unresolved_dimension_references', 'fk_ops_unresolved_dimension_references_rematch_run', 'f', ARRAY['rematch_run_id'], 'ops', 'pipeline_run', ARRAY['run_id'], 'a', 'r'),

    ('ops', 'publication_attempt', 'pk_ops_publication_attempt', 'p', ARRAY['attempt_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'publication_attempt', 'uq_ops_publication_attempt_run_number', 'u', ARRAY['run_id', 'attempt_number'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'publication_attempt', 'uq_ops_publication_attempt_run_id', 'u', ARRAY['run_id', 'attempt_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'publication_attempt', 'uq_ops_publication_attempt_run_id_number', 'u', ARRAY['run_id', 'attempt_id', 'attempt_number'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'publication_attempt', 'fk_ops_publication_attempt_run', 'f', ARRAY['run_id'], 'ops', 'pipeline_run', ARRAY['run_id'], 'a', 'r'),
    ('ops', 'publication_attempt', 'fk_ops_publication_attempt_reconciliation', 'f', ARRAY['run_id', 'reconciliation_id'], 'ops', 'reconciliation_result', ARRAY['run_id', 'reconciliation_id'], 'a', 'r'),
    ('ops', 'publication_attempt', 'ck_ops_publication_attempt_status', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'publication_attempt', 'ck_ops_publication_attempt_watermark_pair', 'c', NULL, NULL, NULL, NULL, NULL, NULL),

    ('ops', 'committed_publication_evidence', 'pk_ops_committed_publication_evidence', 'p', ARRAY['evidence_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'committed_publication_evidence', 'uq_ops_committed_publication_evidence_attempt', 'u', ARRAY['attempt_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'committed_publication_evidence', 'uq_ops_committed_publication_evidence_run_attempt', 'u', ARRAY['run_id', 'attempt_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'committed_publication_evidence', 'fk_ops_committed_publication_evidence_attempt', 'f', ARRAY['run_id', 'attempt_id', 'attempt_number'], 'ops', 'publication_attempt', ARRAY['run_id', 'attempt_id', 'attempt_number'], 'a', 'r'),
    ('ops', 'committed_publication_evidence', 'fk_ops_committed_publication_evidence_source', 'f', ARRAY['run_id', 'source_id'], 'ops', 'pipeline_run', ARRAY['run_id', 'source_id'], 'a', 'r'),
    ('ops', 'committed_publication_evidence', 'fk_ops_committed_publication_evidence_reconciliation', 'f', ARRAY['run_id', 'reconciliation_id'], 'ops', 'reconciliation_result', ARRAY['run_id', 'reconciliation_id'], 'a', 'r'),
    ('ops', 'committed_publication_evidence', 'ck_ops_committed_publication_evidence_counts', 'c', NULL, NULL, NULL, NULL, NULL, NULL),

    ('ops', 'publication_failure', 'pk_ops_publication_failure', 'p', ARRAY['failure_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'publication_failure', 'uq_ops_publication_failure_attempt', 'u', ARRAY['attempt_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'publication_failure', 'fk_ops_publication_failure_attempt', 'f', ARRAY['run_id', 'attempt_id'], 'ops', 'publication_attempt', ARRAY['run_id', 'attempt_id'], 'a', 'r'),

    ('ops', 'quarantine_record', 'pk_ops_quarantine_record', 'p', ARRAY['quarantine_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'quarantine_record', 'fk_ops_quarantine_record_run_source', 'f', ARRAY['run_id', 'source_id'], 'ops', 'pipeline_run', ARRAY['run_id', 'source_id'], 'a', 'r'),
    ('ops', 'quarantine_record', 'fk_ops_quarantine_record_raw', 'f', ARRAY['run_id', 'raw_record_id'], 'raw', 'source_record', ARRAY['run_id', 'raw_record_id'], 'a', 'r'),
    ('ops', 'quarantine_record', 'fk_ops_quarantine_record_reprocessing_source', 'f', ARRAY['reprocessing_run_id', 'source_id'], 'ops', 'pipeline_run', ARRAY['run_id', 'source_id'], 'a', 'r'),
    ('ops', 'quarantine_record', 'ck_ops_quarantine_record_identifier_mapping', 'c', NULL, NULL, NULL, NULL, NULL, NULL),

    ('ops', 'lineage_record', 'pk_ops_lineage_record', 'p', ARRAY['lineage_id'], NULL, NULL, NULL, NULL, NULL),
    ('ops', 'lineage_record', 'fk_ops_lineage_record_run', 'f', ARRAY['run_id'], 'ops', 'pipeline_run', ARRAY['run_id'], 'a', 'r'),
    ('ops', 'lineage_record', 'fk_ops_lineage_record_raw', 'f', ARRAY['run_id', 'raw_record_id'], 'raw', 'source_record', ARRAY['run_id', 'raw_record_id'], 'a', 'r'),
    ('ops', 'lineage_record', 'ck_ops_lineage_record_validation_classification', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'lineage_record', 'ck_ops_lineage_record_identifier_mapping', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('ops', 'lineage_record', 'ck_ops_lineage_record_original_identifier', 'c', NULL, NULL, NULL, NULL, NULL, NULL),

    ('raw', 'source_record', 'pk_raw_source_record', 'p', ARRAY['raw_record_id'], NULL, NULL, NULL, NULL, NULL),
    ('raw', 'source_record', 'uq_raw_source_record_run_record', 'u', ARRAY['run_id', 'raw_record_id'], NULL, NULL, NULL, NULL, NULL),
    ('raw', 'source_record', 'uq_raw_source_record_run_location_row', 'u', ARRAY['run_id', 'source_location', 'source_row_number'], NULL, NULL, NULL, NULL, NULL),
    ('raw', 'source_record', 'uq_raw_source_record_occurrence', 'u', ARRAY['run_id', 'source_system', 'source_entity_type', 'source_record_key', 'source_revision', 'source_location', 'source_row_number'], NULL, NULL, NULL, NULL, NULL),
    ('raw', 'source_record', 'ck_raw_source_record_location_row_pair', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('raw', 'source_record', 'ck_raw_source_record_key_original', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('raw', 'source_record', 'ck_raw_source_record_identifier_mapping', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('raw', 'source_record', 'fk_raw_source_record_run_source', 'f', ARRAY['run_id', 'source_id'], 'ops', 'pipeline_run', ARRAY['run_id', 'source_id'], 'a', 'r'),

    ('staging', 'working_source_record', 'pk_staging_working_source_record', 'p', ARRAY['run_id', 'raw_record_id'], NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_source_record', 'fk_staging_working_source_run', 'f', ARRAY['run_id'], 'ops', 'pipeline_run', ARRAY['run_id'], 'a', 'c'),
    ('staging', 'working_source_record', 'fk_staging_working_source_raw', 'f', ARRAY['run_id', 'raw_record_id'], 'raw', 'source_record', ARRAY['run_id', 'raw_record_id'], 'a', 'c'),
    ('staging', 'working_source_record', 'ck_staging_working_source_classification', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_source_record', 'ck_staging_working_source_identifier_mapping', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_source_record', 'ck_staging_working_source_original_identifier', 'c', NULL, NULL, NULL, NULL, NULL, NULL),

    ('staging', 'working_canonical_transaction', 'pk_staging_working_canonical_transaction', 'p', ARRAY['run_id', 'canonical_transaction_id'], NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_canonical_transaction', 'fk_staging_working_canonical_run', 'f', ARRAY['run_id'], 'ops', 'pipeline_run', ARRAY['run_id'], 'a', 'c'),
    ('staging', 'working_canonical_transaction', 'fk_staging_working_canonical_source', 'f', ARRAY['run_id', 'raw_record_id'], 'staging', 'working_source_record', ARRAY['run_id', 'raw_record_id'], 'a', 'c'),
    ('staging', 'working_canonical_transaction', 'uq_staging_working_canonical_revision', 'u', ARRAY['run_id', 'source_system', 'source_transaction_id', 'source_revision'], NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_canonical_transaction', 'ck_staging_working_canonical_sign', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_canonical_transaction', 'ck_staging_working_canonical_amount_finite', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_canonical_transaction', 'ck_staging_working_canonical_classification', 'c', NULL, NULL, NULL, NULL, NULL, NULL),

    ('staging', 'working_dimension_candidate', 'pk_staging_working_dimension_candidate', 'p', ARRAY['run_id', 'dimension_candidate_id'], NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_dimension_candidate', 'fk_staging_working_dimension_run', 'f', ARRAY['run_id'], 'ops', 'pipeline_run', ARRAY['run_id'], 'a', 'c'),
    ('staging', 'working_dimension_candidate', 'fk_staging_working_dimension_raw', 'f', ARRAY['run_id', 'raw_record_id'], 'staging', 'working_source_record', ARRAY['run_id', 'raw_record_id'], 'a', 'c'),
    ('staging', 'working_dimension_candidate', 'ck_staging_working_dimension_window', 'c', NULL, NULL, NULL, NULL, NULL, NULL),

    ('staging', 'working_fact_transaction', 'pk_staging_working_fact_transaction', 'p', ARRAY['run_id', 'working_transaction_id'], NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_fact_transaction', 'fk_staging_working_fact_run', 'f', ARRAY['run_id'], 'ops', 'pipeline_run', ARRAY['run_id'], 'a', 'c'),
    ('staging', 'working_fact_transaction', 'fk_staging_working_fact_canonical', 'f', ARRAY['run_id', 'canonical_transaction_id'], 'staging', 'working_canonical_transaction', ARRAY['run_id', 'canonical_transaction_id'], 'a', 'c'),
    ('staging', 'working_fact_transaction', 'uq_staging_working_fact_candidate', 'u', ARRAY['run_id', 'source_system', 'domain', 'source_transaction_id', 'source_revision'], NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_fact_transaction', 'ck_staging_working_fact_sign', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_fact_transaction', 'ck_staging_working_fact_amount_finite', 'c', NULL, NULL, NULL, NULL, NULL, NULL),

    ('staging', 'working_fact_finance_ledger', 'pk_staging_working_fact_finance_ledger', 'p', ARRAY['run_id', 'working_ledger_id'], NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_fact_finance_ledger', 'fk_staging_working_ledger_run', 'f', ARRAY['run_id'], 'ops', 'pipeline_run', ARRAY['run_id'], 'a', 'c'),
    ('staging', 'working_fact_finance_ledger', 'fk_staging_working_ledger_transaction', 'f', ARRAY['run_id', 'working_transaction_id'], 'staging', 'working_fact_transaction', ARRAY['run_id', 'working_transaction_id'], 'a', 'c'),
    ('staging', 'working_fact_finance_ledger', 'uq_staging_working_ledger_effect', 'u', ARRAY['run_id', 'ledger_effect_id'], NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_fact_finance_ledger', 'ck_staging_working_ledger_sign', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_fact_finance_ledger', 'ck_staging_working_ledger_amount_finite', 'c', NULL, NULL, NULL, NULL, NULL, NULL),

    ('staging', 'working_reconciliation', 'pk_staging_working_reconciliation', 'p', ARRAY['run_id', 'working_reconciliation_id'], NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_reconciliation', 'fk_staging_working_reconciliation_run_source', 'f', ARRAY['run_id', 'source_id'], 'ops', 'pipeline_run', ARRAY['run_id', 'source_id'], 'a', 'c'),
    ('staging', 'working_reconciliation', 'ck_staging_working_reconciliation_amounts', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_reconciliation', 'ck_staging_working_reconciliation_amounts_finite', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_reconciliation', 'ck_staging_working_reconciliation_status', 'c', NULL, NULL, NULL, NULL, NULL, NULL),
    ('staging', 'working_reconciliation', 'ck_staging_working_reconciliation_counts_nonnegative', 'c', NULL, NULL, NULL, NULL, NULL, NULL);

CREATE TEMP TABLE warehouse_foundation_expected_checks (
    schema_name TEXT NOT NULL,
    table_name TEXT NOT NULL,
    constraint_name TEXT NOT NULL,
    expression TEXT NOT NULL,
    PRIMARY KEY (schema_name, table_name, constraint_name)
) ON COMMIT DROP;

INSERT INTO warehouse_foundation_expected_checks
    (schema_name, table_name, constraint_name, expression)
VALUES
    ('ops', 'pipeline_run', 'ck_ops_pipeline_run_load_mode',
     'load_mode IN (''full'', ''incremental'', ''backfill'', ''replay'')'),
    ('ops', 'pipeline_run', 'ck_ops_pipeline_run_domain',
     'domain IN (''FINANCE'', ''RETAIL'', ''TELECOM'')'),
    ('ops', 'pipeline_run', 'ck_ops_pipeline_run_status',
     'run_status IN (''created'', ''running'', ''load_committed'', ''dbt_running'', ''dbt_failed'', ''reconciliation_running'', ''reconciliation_passed'', ''reconciliation_failed'', ''publishing'', ''published'', ''publication_failed'', ''failed_recoverable'', ''failed_permanent'', ''retry_requested'', ''quarantined'', ''abandoned'')'),
    ('ops', 'pipeline_run', 'ck_ops_pipeline_run_counts_nonnegative',
     'extracted_count >= 0 AND landed_count >= 0 AND accepted_count >= 0 AND rejected_count >= 0 AND duplicate_count >= 0 AND inserted_count >= 0 AND updated_count >= 0 AND unchanged_count >= 0 AND target_count >= 0 AND reconciled_count >= 0'),
    ('ops', 'pipeline_run', 'ck_ops_pipeline_run_lower_cursor_pair',
     '(lower_timestamp IS NULL AND lower_tie_breaker IS NULL) OR (lower_timestamp IS NOT NULL AND lower_tie_breaker IS NOT NULL)'),
    ('ops', 'pipeline_run', 'ck_ops_pipeline_run_upper_cursor_pair',
     '(upper_timestamp IS NULL AND upper_tie_breaker IS NULL) OR (upper_timestamp IS NOT NULL AND upper_tie_breaker IS NOT NULL)'),
    ('ops', 'pipeline_run', 'ck_ops_pipeline_run_cursor_bounds_order',
     'lower_timestamp IS NULL OR upper_timestamp IS NULL OR (lower_timestamp, lower_tie_breaker) <= (upper_timestamp, upper_tie_breaker)'),
    ('ops', 'source_file', 'ck_ops_source_file_state',
     'file_state IN (''expected'', ''missing'', ''received'', ''delayed'', ''processing'', ''succeeded'', ''failed'', ''quarantined'', ''replay_required'')'),
    ('ops', 'reconciliation_result', 'ck_ops_reconciliation_result_status',
     'status IN (''warning'', ''failed'', ''passed'')'),
    ('ops', 'reconciliation_result', 'ck_ops_reconciliation_result_counts_nonnegative',
     'extracted_count >= 0 AND landed_count >= 0 AND accepted_count >= 0 AND rejected_count >= 0 AND duplicate_count >= 0 AND stale_count >= 0 AND superseded_count >= 0 AND conflicting_payload_count >= 0 AND inserted_count >= 0 AND updated_count >= 0 AND unchanged_count >= 0 AND target_transaction_count >= 0 AND target_ledger_effect_count >= 0'),
    ('ops', 'reconciliation_result', 'ck_ops_reconciliation_result_amounts',
     '(source_amount IS NULL AND target_amount IS NULL AND difference_amount IS NULL AND tolerance_amount IS NULL) OR (source_amount IS NOT NULL AND target_amount IS NOT NULL AND difference_amount IS NOT NULL AND tolerance_amount IS NOT NULL AND currency_code IS NOT NULL AND difference_amount = source_amount - target_amount AND tolerance_amount >= 0)'),
    ('ops', 'reconciliation_result', 'ck_ops_reconciliation_result_amounts_finite',
     '(source_amount IS NULL OR source_amount NOT IN (''NaN''::numeric, ''Infinity''::numeric, ''-Infinity''::numeric)) AND (target_amount IS NULL OR target_amount NOT IN (''NaN''::numeric, ''Infinity''::numeric, ''-Infinity''::numeric)) AND (difference_amount IS NULL OR difference_amount NOT IN (''NaN''::numeric, ''Infinity''::numeric, ''-Infinity''::numeric)) AND (tolerance_amount IS NULL OR tolerance_amount NOT IN (''NaN''::numeric, ''Infinity''::numeric, ''-Infinity''::numeric))'),
    ('ops', 'alert_record', 'ck_ops_alert_record_run_source_pair',
     'run_id IS NULL OR source_id IS NOT NULL'),
    ('ops', 'alert_record', 'ck_ops_alert_record_category',
     'category IN (''PIPELINE_FAILURE'', ''MISSING_FILE'', ''DELAYED_FILE'', ''DATA_INTEGRITY'', ''CONTRACT_DRIFT'', ''RECONCILIATION_FAILURE'')'),
    ('ops', 'concurrency_lock', 'ck_ops_concurrency_lock_status',
     'status IN (''acquired'', ''released'')'),
    ('ops', 'concurrency_lock', 'ck_ops_concurrency_lock_release',
     '(status = ''acquired'' AND released_at IS NULL) OR (status = ''released'' AND released_at IS NOT NULL)'),
    ('ops', 'concurrency_lock', 'ck_ops_concurrency_lock_lower_cursor_pair',
     '(lower_timestamp IS NULL AND lower_tie_breaker IS NULL) OR (lower_timestamp IS NOT NULL AND lower_tie_breaker IS NOT NULL)'),
    ('ops', 'concurrency_lock', 'ck_ops_concurrency_lock_upper_cursor_pair',
     '(upper_timestamp IS NULL AND upper_tie_breaker IS NULL) OR (upper_timestamp IS NOT NULL AND upper_tie_breaker IS NOT NULL)'),
    ('ops', 'concurrency_lock', 'ck_ops_concurrency_lock_cursor_bounds_order',
     'lower_timestamp IS NULL OR upper_timestamp IS NULL OR (lower_timestamp, lower_tie_breaker) <= (upper_timestamp, upper_tie_breaker)'),
    ('ops', 'batch_checkpoint', 'ck_ops_batch_checkpoint_status',
     'status IN (''pending'', ''running'', ''landed'', ''loaded'', ''reconciled'', ''failed'', ''abandoned'')'),
    ('ops', 'batch_checkpoint', 'ck_ops_batch_checkpoint_counts_nonnegative',
     'expected_record_count >= 0 AND landed_record_count >= 0 AND accepted_record_count >= 0 AND rejected_record_count >= 0 AND duplicate_record_count >= 0 AND inserted_record_count >= 0 AND updated_record_count >= 0 AND unchanged_record_count >= 0'),
    ('ops', 'batch_checkpoint', 'ck_ops_batch_checkpoint_lower_cursor_pair',
     '(lower_timestamp IS NULL AND lower_tie_breaker IS NULL) OR (lower_timestamp IS NOT NULL AND lower_tie_breaker IS NOT NULL)'),
    ('ops', 'batch_checkpoint', 'ck_ops_batch_checkpoint_upper_cursor_pair',
     '(upper_timestamp IS NULL AND upper_tie_breaker IS NULL) OR (upper_timestamp IS NOT NULL AND upper_tie_breaker IS NOT NULL)'),
    ('ops', 'batch_checkpoint', 'ck_ops_batch_checkpoint_cursor_bounds_order',
     'lower_timestamp IS NULL OR upper_timestamp IS NULL OR (lower_timestamp, lower_tie_breaker) <= (upper_timestamp, upper_tie_breaker)'),
    ('ops', 'retry_attempt', 'ck_ops_retry_attempt_status',
     'retry_status IN (''created'', ''running'', ''succeeded'', ''failed_recoverable'', ''failed_permanent'', ''abandoned'')'),
    ('ops', 'publication_attempt', 'ck_ops_publication_attempt_status',
     'attempt_status IN (''created'', ''publishing'', ''succeeded'', ''failed'', ''unknown'', ''abandoned'')'),
    ('ops', 'publication_attempt', 'ck_ops_publication_attempt_watermark_pair',
     '(proposed_watermark_timestamp IS NULL AND proposed_watermark_tie_breaker IS NULL) OR (proposed_watermark_timestamp IS NOT NULL AND proposed_watermark_tie_breaker IS NOT NULL)'),
    ('ops', 'committed_publication_evidence', 'ck_ops_committed_publication_evidence_counts',
     'published_transaction_count >= 0 AND published_ledger_effect_count >= 0'),
    ('ops', 'quarantine_record', 'ck_ops_quarantine_record_identifier_mapping',
     '(source_identifier_mapping_version = ''native-v1'' AND source_identifier_type = ''uuid'') OR (source_identifier_mapping_version = ''uuid5-v1'' AND source_identifier_type <> ''uuid'')'),
    ('ops', 'lineage_record', 'ck_ops_lineage_record_validation_classification',
     'validation_classification IN (''selected'', ''new'', ''newer_revision'', ''identical_revision'')'),
    ('ops', 'lineage_record', 'ck_ops_lineage_record_identifier_mapping',
     '(source_identifier_mapping_version = ''native-v1'' AND source_identifier_type = ''uuid'') OR (source_identifier_mapping_version = ''uuid5-v1'' AND source_identifier_type <> ''uuid'')'),
    ('ops', 'lineage_record', 'ck_ops_lineage_record_original_identifier',
     'source_record_key IS NULL OR source_record_key_original IS NOT NULL'),
    ('raw', 'source_record', 'ck_raw_source_record_location_row_pair',
     '(source_location IS NULL AND source_row_number IS NULL) OR (source_location IS NOT NULL AND source_row_number IS NOT NULL)'),
    ('raw', 'source_record', 'ck_raw_source_record_key_original',
     'source_record_key IS NULL OR source_record_key_original IS NOT NULL'),
    ('raw', 'source_record', 'ck_raw_source_record_identifier_mapping',
     '(source_identifier_mapping_version = ''native-v1'' AND source_identifier_type = ''uuid'') OR (source_identifier_mapping_version = ''uuid5-v1'' AND source_identifier_type <> ''uuid'')'),
    ('staging', 'working_source_record', 'ck_staging_working_source_classification',
     'classification IN (''selected'', ''new'', ''newer_revision'', ''identical_revision'', ''stale_revision'', ''superseded_revision'', ''conflicting_payload'', ''rejected'', ''duplicate'')'),
    ('staging', 'working_source_record', 'ck_staging_working_source_identifier_mapping',
     '(source_identifier_mapping_version = ''native-v1'' AND source_identifier_type = ''uuid'') OR (source_identifier_mapping_version = ''uuid5-v1'' AND source_identifier_type <> ''uuid'')'),
    ('staging', 'working_source_record', 'ck_staging_working_source_original_identifier',
     'source_record_key IS NULL OR source_record_key_original IS NOT NULL'),
    ('staging', 'working_canonical_transaction', 'ck_staging_working_canonical_sign',
     'source_sign IN (-1, 1)'),
    ('staging', 'working_canonical_transaction', 'ck_staging_working_canonical_amount_finite',
     'amount NOT IN (''NaN''::numeric, ''Infinity''::numeric, ''-Infinity''::numeric)'),
    ('staging', 'working_canonical_transaction', 'ck_staging_working_canonical_classification',
     'classification IN (''selected'', ''new'', ''newer_revision'', ''identical_revision'')'),
    ('staging', 'working_dimension_candidate', 'ck_staging_working_dimension_window',
     'effective_end_at IS NULL OR (effective_start_at IS NOT NULL AND effective_end_at > effective_start_at)'),
    ('staging', 'working_fact_transaction', 'ck_staging_working_fact_sign',
     'source_sign IN (-1, 1)'),
    ('staging', 'working_fact_transaction', 'ck_staging_working_fact_amount_finite',
     'transaction_amount NOT IN (''NaN''::numeric, ''Infinity''::numeric, ''-Infinity''::numeric)'),
    ('staging', 'working_fact_finance_ledger', 'ck_staging_working_ledger_sign',
     '(ledger_effect = ''DEBIT'' AND signed_amount < 0) OR (ledger_effect = ''CREDIT'' AND signed_amount > 0)'),
    ('staging', 'working_fact_finance_ledger', 'ck_staging_working_ledger_amount_finite',
     'signed_amount NOT IN (''NaN''::numeric, ''Infinity''::numeric, ''-Infinity''::numeric)'),
    ('staging', 'working_reconciliation', 'ck_staging_working_reconciliation_amounts',
     '(source_amount IS NULL AND target_amount IS NULL AND difference_amount IS NULL AND tolerance_amount IS NULL) OR (source_amount IS NOT NULL AND target_amount IS NOT NULL AND difference_amount IS NOT NULL AND tolerance_amount IS NOT NULL AND currency_code IS NOT NULL AND difference_amount = source_amount - target_amount AND tolerance_amount >= 0)'),
    ('staging', 'working_reconciliation', 'ck_staging_working_reconciliation_amounts_finite',
     '(source_amount IS NULL OR source_amount NOT IN (''NaN''::numeric, ''Infinity''::numeric, ''-Infinity''::numeric)) AND (target_amount IS NULL OR target_amount NOT IN (''NaN''::numeric, ''Infinity''::numeric, ''-Infinity''::numeric)) AND (difference_amount IS NULL OR difference_amount NOT IN (''NaN''::numeric, ''Infinity''::numeric, ''-Infinity''::numeric)) AND (tolerance_amount IS NULL OR tolerance_amount NOT IN (''NaN''::numeric, ''Infinity''::numeric, ''-Infinity''::numeric))'),
    ('staging', 'working_reconciliation', 'ck_staging_working_reconciliation_status',
     'status IN (''warning'', ''failed'', ''passed'')'),
    ('staging', 'working_reconciliation', 'ck_staging_working_reconciliation_counts_nonnegative',
     'extracted_count >= 0 AND landed_count >= 0 AND accepted_count >= 0 AND rejected_count >= 0 AND duplicate_count >= 0 AND stale_count >= 0 AND superseded_count >= 0 AND conflicting_payload_count >= 0 AND inserted_count >= 0 AND updated_count >= 0 AND unchanged_count >= 0 AND target_transaction_count >= 0 AND target_ledger_effect_count >= 0');

-- Expected expressions are parsed and deparsed by PostgreSQL using these
-- manifest-aligned column types; no casts, grouping, or operators are stripped.
-- Keep these types aligned with the column manifest. Future drift tests should
-- mutate casts, grouping/precedence, operators, literals, and index predicates;
-- distinct parse trees may be reported as drift even when semantically equivalent.
CREATE TEMP TABLE warehouse_foundation_expression_probe (
    run_id UUID,
    source_id VARCHAR(50),
    load_mode VARCHAR(20),
    domain VARCHAR(30),
    run_status VARCHAR(30),
    extracted_count BIGINT,
    landed_count BIGINT,
    accepted_count BIGINT,
    rejected_count BIGINT,
    duplicate_count BIGINT,
    stale_count BIGINT,
    superseded_count BIGINT,
    conflicting_payload_count BIGINT,
    inserted_count BIGINT,
    updated_count BIGINT,
    unchanged_count BIGINT,
    target_transaction_count BIGINT,
    target_ledger_effect_count BIGINT,
    target_count BIGINT,
    reconciled_count BIGINT,
    lower_timestamp TIMESTAMPTZ,
    lower_tie_breaker UUID,
    upper_timestamp TIMESTAMPTZ,
    upper_tie_breaker UUID,
    file_state VARCHAR(30),
    source_amount NUMERIC(38,6),
    target_amount NUMERIC(38,6),
    difference_amount NUMERIC(38,6),
    tolerance_amount NUMERIC(38,6),
    currency_code CHAR(3),
    status VARCHAR(20),
    category VARCHAR(40),
    released_at TIMESTAMPTZ,
    expected_record_count BIGINT,
    landed_record_count BIGINT,
    accepted_record_count BIGINT,
    rejected_record_count BIGINT,
    duplicate_record_count BIGINT,
    inserted_record_count BIGINT,
    updated_record_count BIGINT,
    unchanged_record_count BIGINT,
    retry_status VARCHAR(20),
    attempt_status VARCHAR(20),
    proposed_watermark_timestamp TIMESTAMPTZ,
    proposed_watermark_tie_breaker UUID,
    published_transaction_count BIGINT,
    published_ledger_effect_count BIGINT,
    source_identifier_mapping_version VARCHAR(20),
    source_identifier_type VARCHAR(50),
    validation_classification VARCHAR(30),
    source_record_key UUID,
    source_record_key_original TEXT,
    source_location VARCHAR(1000),
    source_row_number BIGINT,
    classification VARCHAR(30),
    source_sign SMALLINT,
    effective_start_at TIMESTAMPTZ,
    effective_end_at TIMESTAMPTZ,
    ledger_effect VARCHAR(20),
    signed_amount NUMERIC(38,6),
    transaction_amount NUMERIC(38,6),
    amount NUMERIC(38,6),
    transaction_key BIGINT,
    dimension_type VARCHAR(50),
    dimension_business_key VARCHAR(255),
    reconciliation_scope VARCHAR(100),
    source_revision BIGINT,
    target_revision BIGINT
) ON COMMIT DROP;

DO $warehouse_foundation_probe_checks$
DECLARE
    expected_check RECORD;
BEGIN
    FOR expected_check IN
        SELECT constraint_name, expression
        FROM warehouse_foundation_expected_checks
    LOOP
        EXECUTE format(
            'ALTER TABLE pg_temp.warehouse_foundation_expression_probe '
            'ADD CONSTRAINT %I CHECK (%s)',
            expected_check.constraint_name,
            expected_check.expression
        );
    END LOOP;
END;
$warehouse_foundation_probe_checks$;

CREATE TEMP TABLE warehouse_foundation_index_probes (
    expected_index_name TEXT PRIMARY KEY,
    probe_index_name TEXT UNIQUE NOT NULL
) ON COMMIT DROP;

DO $warehouse_foundation_probe_indexes$
DECLARE
    expected_index RECORD;
    probe_index_name TEXT;
    key_columns TEXT;
    probe_number INTEGER := 0;
BEGIN
    FOR expected_index IN
        SELECT ei.index_name, ei.key_columns, ei.is_unique, ei.predicate
        FROM warehouse_foundation_expected_indexes AS ei
        WHERE ei.predicate IS NOT NULL
        ORDER BY ei.index_name
    LOOP
        probe_number := probe_number + 1;
        probe_index_name := format('wf_predicate_%s', probe_number);
        SELECT string_agg(format('%I', key.column_name), ', ' ORDER BY key.ordinal)
        INTO key_columns
        FROM unnest(expected_index.key_columns)
             WITH ORDINALITY AS key(column_name, ordinal);

        EXECUTE format(
            'CREATE %s INDEX %I ON pg_temp.warehouse_foundation_expression_probe '
            '(%s) WHERE %s',
            CASE WHEN expected_index.is_unique THEN 'UNIQUE' ELSE '' END,
            probe_index_name,
            key_columns,
            expected_index.predicate
        );
        INSERT INTO warehouse_foundation_index_probes
            (expected_index_name, probe_index_name)
        VALUES (expected_index.index_name, probe_index_name);
    END LOOP;
END;
$warehouse_foundation_probe_indexes$;

DO $validate_foundation_constraints$
DECLARE
    mismatch TEXT;
BEGIN
    WITH actual_constraints AS (
        SELECT n.nspname::TEXT AS schema_name,
               r.relname::TEXT AS table_name,
               c.conname::TEXT AS constraint_name,
               c.contype AS constraint_type,
               CASE WHEN c.contype IN ('p', 'u', 'f') THEN
                   ARRAY(
                       SELECT a.attname::TEXT
                       FROM unnest(c.conkey) WITH ORDINALITY AS key(attnum, ordinal)
                       JOIN pg_attribute a
                         ON a.attrelid = c.conrelid
                        AND a.attnum = key.attnum
                       ORDER BY key.ordinal
                   )
               ELSE NULL END AS key_columns,
               rn.nspname::TEXT AS referenced_schema,
               rr.relname::TEXT AS referenced_table,
               CASE WHEN c.contype = 'f' THEN
                   ARRAY(
                       SELECT a.attname::TEXT
                       FROM unnest(c.confkey) WITH ORDINALITY AS key(attnum, ordinal)
                       JOIN pg_attribute a
                         ON a.attrelid = c.confrelid
                        AND a.attnum = key.attnum
                       ORDER BY key.ordinal
                   )
               ELSE NULL END AS referenced_columns,
               CASE WHEN c.contype = 'f' THEN c.confupdtype END AS update_action,
               CASE WHEN c.contype = 'f' THEN c.confdeltype END AS delete_action,
               ri.relname::TEXT AS referenced_index_name,
               c.convalidated,
               c.condeferrable,
               c.condeferred,
               c.conislocal,
               c.coninhcount,
               c.conparentid,
               c.connoinherit,
               CASE WHEN c.contype = 'c'
                    THEN pg_get_expr(c.conbin, c.conrelid)
               END AS check_expression
        FROM pg_constraint c
        JOIN pg_class r ON r.oid = c.conrelid
        JOIN pg_namespace n ON n.oid = r.relnamespace
        LEFT JOIN pg_class rr ON rr.oid = c.confrelid
        LEFT JOIN pg_namespace rn ON rn.oid = rr.relnamespace
        LEFT JOIN pg_class ri ON ri.oid = c.conindid
        WHERE (n.nspname, r.relname) IN (
            SELECT schema_name, table_name
            FROM warehouse_foundation_init_state
        )
    ),
    probe_checks AS (
        SELECT c.conname::TEXT AS constraint_name,
               pg_get_expr(c.conbin, c.conrelid) AS check_expression
        FROM pg_constraint c
        WHERE c.conrelid = 'pg_temp.warehouse_foundation_expression_probe'::regclass
          AND c.contype = 'c'
    ),
    constraint_differences AS (
        SELECT e.schema_name, e.table_name, e.constraint_name,
               'missing or incompatible constraint'::TEXT AS issue
        FROM warehouse_foundation_expected_constraints e
        LEFT JOIN actual_constraints a
          ON a.schema_name = e.schema_name
         AND a.table_name = e.table_name
         AND a.constraint_name = e.constraint_name
        WHERE a.constraint_name IS NULL
           OR a.constraint_type IS DISTINCT FROM e.constraint_type
           OR a.key_columns IS DISTINCT FROM e.key_columns
           OR a.referenced_schema IS DISTINCT FROM e.referenced_schema
           OR a.referenced_table IS DISTINCT FROM e.referenced_table
           OR a.referenced_columns IS DISTINCT FROM e.referenced_columns
           OR a.update_action IS DISTINCT FROM e.update_action
           OR a.delete_action IS DISTINCT FROM e.delete_action
           OR NOT a.convalidated
           OR a.condeferrable
           OR a.condeferred
           OR NOT a.conislocal
           OR a.coninhcount <> 0
           OR a.conparentid <> 0
           OR (a.constraint_type = 'c' AND a.connoinherit)
           OR (e.constraint_type = 'f' AND (
                 (SELECT c.confmatchtype
                  FROM pg_constraint c
                  JOIN pg_class r ON r.oid = c.conrelid
                  JOIN pg_namespace n ON n.oid = r.relnamespace
                  WHERE n.nspname = e.schema_name
                    AND r.relname = e.table_name
                    AND c.conname = e.constraint_name) <> 's'
              ))
        UNION ALL
        SELECT a.schema_name, a.table_name, a.constraint_name,
               'unexpected constraint'::TEXT
        FROM actual_constraints a
        LEFT JOIN warehouse_foundation_expected_constraints e
          ON e.schema_name = a.schema_name
         AND e.table_name = a.table_name
         AND e.constraint_name = a.constraint_name
        WHERE e.constraint_name IS NULL
          AND NOT (
              a.schema_name = 'ops'
              AND a.table_name = 'unresolved_dimension_references'
              AND a.constraint_name =
                  'fk_ops_unresolved_dimension_references_run_transaction'
          )
        UNION ALL
        SELECT a.schema_name, a.table_name, a.constraint_name,
               'incompatible deferred transaction foreign key'::TEXT
        FROM actual_constraints a
        WHERE a.schema_name = 'ops'
          AND a.table_name = 'unresolved_dimension_references'
          AND a.constraint_name =
              'fk_ops_unresolved_dimension_references_run_transaction'
          AND (
              a.constraint_type IS DISTINCT FROM 'f'
              OR a.key_columns IS DISTINCT FROM ARRAY['run_id', 'transaction_key']
              OR a.referenced_schema IS DISTINCT FROM 'warehouse'
              OR a.referenced_table IS DISTINCT FROM 'fact_transactions'
              OR a.referenced_columns IS DISTINCT FROM ARRAY['run_id', 'transaction_key']
              OR a.update_action IS DISTINCT FROM 'a'
              OR a.delete_action IS DISTINCT FROM 'r'
              OR a.referenced_index_name IS DISTINCT FROM
                    'uq_warehouse_fact_transactions_run_key'
              OR NOT a.convalidated
              OR a.condeferrable
              OR a.condeferred
              OR NOT a.conislocal
              OR a.coninhcount <> 0
              OR a.conparentid <> 0
              OR (a.constraint_type = 'c' AND a.connoinherit)
              OR (SELECT c.confmatchtype
                  FROM pg_constraint c
                  JOIN pg_class r ON r.oid = c.conrelid
                  JOIN pg_namespace n ON n.oid = r.relnamespace
                  WHERE n.nspname = a.schema_name
                    AND r.relname = a.table_name
                    AND c.conname = a.constraint_name) IS DISTINCT FROM 's'
          )
    ),
    check_differences AS (
        SELECT e.schema_name, e.table_name, e.constraint_name,
               'check expression differs'::TEXT AS issue
        FROM warehouse_foundation_expected_checks e
        LEFT JOIN actual_constraints a
          ON a.schema_name = e.schema_name
         AND a.table_name = e.table_name
         AND a.constraint_name = e.constraint_name
        LEFT JOIN probe_checks p ON p.constraint_name = e.constraint_name
        WHERE a.constraint_name IS NULL
           OR a.constraint_type <> 'c'
           OR p.constraint_name IS NULL
           OR a.check_expression IS DISTINCT FROM p.check_expression
    ),
    all_differences AS (
        SELECT * FROM constraint_differences
        UNION ALL
        SELECT * FROM check_differences
    )
    SELECT string_agg(
               format('%I.%I.%I: %s', schema_name, table_name,
                      constraint_name, issue),
               '; '
           )
    INTO mismatch
    FROM all_differences;

    IF mismatch IS NOT NULL THEN
        RAISE EXCEPTION 'Schema drift: constraint inventory/definition mismatch: %',
            mismatch;
    END IF;
END;
$validate_foundation_constraints$;

DO $validate_foundation_indexes$
DECLARE
    mismatch TEXT;
BEGIN
    WITH expected_indexes AS (
        SELECT e.schema_name,
               e.table_name,
               e.constraint_name AS index_name,
               e.key_columns,
               TRUE AS is_unique,
               (e.constraint_type = 'p') AS is_primary,
               FALSE AS nulls_not_distinct,
               NULL::TEXT AS predicate
        FROM warehouse_foundation_expected_constraints e
        WHERE e.constraint_type IN ('p', 'u')
        UNION ALL
        SELECT schema_name, table_name, index_name, key_columns,
               is_unique, FALSE, nulls_not_distinct, predicate
        FROM warehouse_foundation_expected_indexes
    ),
    probe_index_predicates AS (
        SELECT p.expected_index_name AS index_name,
               pg_get_expr(i.indpred, i.indrelid) AS predicate_expression
        FROM warehouse_foundation_index_probes p
        JOIN pg_index i
          ON i.indexrelid = to_regclass(
              format('pg_temp.%I', p.probe_index_name)
          )
    ),
    actual_indexes AS (
        SELECT n.nspname::TEXT AS schema_name,
               t.relname::TEXT AS table_name,
               ix.relname::TEXT AS index_name,
               ARRAY(
                   SELECT COALESCE(a.attname::TEXT, '<expression>')
                   FROM unnest(i.indkey) WITH ORDINALITY AS key(attnum, ordinal)
                   LEFT JOIN pg_attribute a
                     ON a.attrelid = i.indrelid
                    AND a.attnum = key.attnum
                   WHERE key.ordinal <= i.indnkeyatts
                   ORDER BY key.ordinal
               ) AS key_columns,
               i.indisunique AS is_unique,
               i.indisprimary AS is_primary,
               i.indnullsnotdistinct AS nulls_not_distinct,
               CASE WHEN i.indpred IS NULL THEN NULL
                    ELSE pg_get_expr(i.indpred, i.indrelid)
               END AS predicate_expression,
               am.amname,
               i.indisvalid,
               i.indisready,
               i.indislive,
               i.indnkeyatts,
               i.indnatts,
               i.indexprs IS NOT NULL AS has_expressions,
               i.indisexclusion AS is_exclusion,
               i.indisreplident AS is_replica_identity,
               ix.reloptions,
               EXISTS (
                   SELECT 1
                   FROM unnest(i.indoption) WITH ORDINALITY AS option_bits(option, ordinal)
                   WHERE option_bits.ordinal <= i.indnkeyatts
                     AND option_bits.option <> 0
               ) AS has_nondefault_order,
               EXISTS (
                   SELECT 1
                   FROM unnest(i.indclass) WITH ORDINALITY AS class_oid(opclass_oid, ordinal)
                   JOIN pg_opclass opc ON opc.oid = class_oid.opclass_oid
                   JOIN pg_namespace opn ON opn.oid = opc.opcnamespace
                   WHERE class_oid.ordinal <= i.indnkeyatts
                     AND (NOT opc.opcdefault
                          OR opn.nspname <> 'pg_catalog'
                          OR opc.opcmethod <> ix.relam)
               ) AS has_nondefault_opclass,
               EXISTS (
                   SELECT 1
                   FROM unnest(i.indcollation) WITH ORDINALITY AS collation_oid(collation_oid, ordinal)
                   JOIN unnest(i.indkey) WITH ORDINALITY AS key(attnum, ordinal)
                     ON key.ordinal = collation_oid.ordinal
                   JOIN pg_attribute a
                     ON a.attrelid = i.indrelid
                    AND a.attnum = key.attnum
                   WHERE collation_oid.ordinal <= i.indnkeyatts
                     AND collation_oid.collation_oid <> a.attcollation
               ) AS has_nondefault_collation
        FROM pg_index i
        JOIN pg_class ix ON ix.oid = i.indexrelid
        JOIN pg_class t ON t.oid = i.indrelid
        JOIN pg_namespace n ON n.oid = t.relnamespace
        JOIN pg_am am ON am.oid = ix.relam
        WHERE (n.nspname, t.relname) IN (
            SELECT schema_name, table_name
            FROM warehouse_foundation_init_state
        )
    ),
    differences AS (
        SELECT e.schema_name, e.table_name, e.index_name,
               'missing or incompatible index'::TEXT AS issue
        FROM expected_indexes e
        LEFT JOIN actual_indexes a
          ON a.schema_name = e.schema_name
         AND a.table_name = e.table_name
         AND a.index_name = e.index_name
        LEFT JOIN probe_index_predicates p
          ON p.index_name = e.index_name
        WHERE a.index_name IS NULL
           OR a.key_columns IS DISTINCT FROM e.key_columns
           OR a.is_unique IS DISTINCT FROM e.is_unique
           OR a.is_primary IS DISTINCT FROM e.is_primary
           OR a.nulls_not_distinct IS DISTINCT FROM e.nulls_not_distinct
           OR a.predicate_expression IS DISTINCT FROM p.predicate_expression
           OR a.amname IS DISTINCT FROM 'btree'
           OR NOT a.indisvalid OR NOT a.indisready OR NOT a.indislive
           OR a.indnkeyatts <> cardinality(e.key_columns)
           OR a.indnatts <> a.indnkeyatts
           OR a.has_expressions OR a.is_exclusion OR a.is_replica_identity
           OR a.reloptions IS NOT NULL
           OR a.has_nondefault_order OR a.has_nondefault_opclass
           OR a.has_nondefault_collation
        UNION ALL
        SELECT a.schema_name, a.table_name, a.index_name,
               'unexpected index'::TEXT
        FROM actual_indexes a
        LEFT JOIN expected_indexes e
          ON e.schema_name = a.schema_name
         AND e.table_name = a.table_name
         AND e.index_name = a.index_name
        WHERE e.index_name IS NULL
    )
    SELECT string_agg(
               format('%I.%I.%I: %s', schema_name, table_name, index_name, issue),
               '; '
           )
    INTO mismatch
    FROM differences;

    IF mismatch IS NOT NULL THEN
        RAISE EXCEPTION 'Schema drift: index inventory/definition mismatch: %',
            mismatch;
    END IF;
END;
$validate_foundation_indexes$;

COMMIT;

