\set ON_ERROR_STOP on

-- PostgreSQL 16 transactional integration checks for the Warehouse foundation.
-- All fixture DML is rolled back. This test does not validate application-level
-- publication/recovery, advisory-lock ownership, UUIDv5 generation, or the
-- deferred warehouse.fact_transactions foreign key. Its zero-value fixture
-- checks test data only; the foundation has no cross-table ledger-exclusion rule.
-- Expected SQLSTATEs: 23502 NOT NULL, 23503 foreign key, 23505 unique,
-- 23514 CHECK, and 22003 for values outside NUMERIC(38,6)'s finite range.
-- Partial-index errors are checked by SQLSTATE without depending on
-- constraint-name diagnostics.

DO $database_guard$
BEGIN
    IF current_database() IS DISTINCT FROM 'transaction_warehouse' THEN
        RAISE EXCEPTION
            'Refusing Warehouse foundation tests in database %; expected transaction_warehouse.',
            current_database();
    END IF;
END;
$database_guard$;

BEGIN ISOLATION LEVEL READ COMMITTED;
SET LOCAL TIME ZONE 'UTC';
SELECT pg_advisory_xact_lock(167772161, 21);

CREATE TEMP TABLE warehouse_test_bootstrap (id INTEGER) ON COMMIT DROP;

CREATE FUNCTION pg_temp.record_pass(test_name TEXT)
RETURNS VOID
LANGUAGE plpgsql
AS $record_pass$
BEGIN
    RAISE NOTICE 'PASS: %', test_name;
END;
$record_pass$;

CREATE FUNCTION pg_temp.expect_error(
    test_name TEXT,
    statement_text TEXT,
    expected_sqlstate TEXT,
    expected_constraint TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
AS $expect_error$
DECLARE
    actual_sqlstate TEXT;
    actual_constraint TEXT;
    actual_message TEXT;
    caught_error BOOLEAN := FALSE;
BEGIN
    BEGIN
        EXECUTE statement_text;
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS
            actual_sqlstate = RETURNED_SQLSTATE,
            actual_constraint = CONSTRAINT_NAME,
            actual_message = MESSAGE_TEXT;
        caught_error := TRUE;
    END;

    IF NOT caught_error THEN
        RAISE EXCEPTION 'Test % expected SQLSTATE %, but no error occurred.',
            test_name, expected_sqlstate;
    END IF;
    IF actual_sqlstate IS DISTINCT FROM expected_sqlstate THEN
        RAISE EXCEPTION 'Test % expected SQLSTATE %, received % (%).',
            test_name, expected_sqlstate, actual_sqlstate, actual_message;
    END IF;
    IF expected_constraint IS NOT NULL
       AND actual_constraint IS DISTINCT FROM expected_constraint THEN
        RAISE EXCEPTION
            'Test % expected constraint %, received %.',
            test_name, expected_constraint, actual_constraint;
    END IF;

    PERFORM pg_temp.record_pass(test_name);
END;
$expect_error$;

DO $fixture_collision_guard$
DECLARE
    fixture_ids UUID[] := ARRAY[
        'e0000000-0000-4000-8000-000000000001',
        'e0000000-0000-4000-8000-000000000002',
        'e0100000-0000-4000-8000-000000000001',
        'e0200000-0000-4000-8000-000000000001',
        'e0200000-0000-4000-8000-000000000002',
        'e0200000-0000-4000-8000-000000000003',
        'e0300000-0000-4000-8000-000000000001',
        'e0400000-0000-4000-8000-000000000001',
        'e0500000-0000-4000-8000-000000000001',
        'e0500000-0000-4000-8000-000000000002',
        'e0600000-0000-4000-8000-000000000001',
        'e0600000-0000-4000-8000-000000000002',
        'e0700000-0000-4000-8000-000000000001',
        'e0700000-0000-4000-8000-000000000002',
        'e0800000-0000-4000-8000-000000000001',
        'e0900000-0000-4000-8000-000000000001',
        'e0900000-0000-4000-8000-000000000002',
        'e0a00000-0000-4000-8000-000000000001',
        'e0a00000-0000-4000-8000-000000000002',
        'e0b00000-0000-4000-8000-000000000001',
        'e0b00000-0000-4000-8000-000000000002',
        'e1000000-0000-4000-8000-000000000001',
        'e1000000-0000-4000-8000-000000000002',
        'e1000000-0000-4000-8000-000000000003',
        'e1000000-0000-4000-8000-000000000004',
        'e1100000-0000-4000-8000-000000000001',
        'e1100000-0000-4000-8000-000000000002',
        'e1200000-0000-4000-8000-000000000001',
        'e1200000-0000-4000-8000-000000000002',
        'e1300000-0000-4000-8000-000000000001',
        'e1300000-0000-4000-8000-000000000002',
        'e1400000-0000-4000-8000-000000000001',
        'e1400000-0000-4000-8000-000000000002',
        'e1400000-0000-4000-8000-000000000003',
        'e1500000-0000-4000-8000-000000000001',
        'e1500000-0000-4000-8000-000000000002',
        'e1500000-0000-4000-8000-000000000003',
        'efffffff-0000-4000-8000-000000000001',
        'efffffff-0000-4000-8000-000000000002',
        'efffffff-0000-4000-8000-000000000003',
        'efffffff-0000-4000-8000-000000000004',
        'efffffff-0000-4000-8000-000000000005',
        'efffffff-0000-4000-8000-000000000006',
        'efffffff-0000-4000-8000-000000000007',
        'efffffff-0000-4000-8000-000000000008',
        'efffffff-0000-4000-8000-000000000009',
        'efffffff-0000-4000-8000-000000000010',
        'efffffff-0000-4000-8000-000000000011',
        'efffffff-0000-4000-8000-000000000012',
        'efffffff-0000-4000-8000-000000000013',
        'efffffff-0000-4000-8000-000000000014',
        'efffffff-0000-4000-8000-000000000015',
        'efffffff-0000-4000-8000-000000000016',
        'efffffff-0000-4000-8000-000000000017',
        'efffffff-0000-4000-8000-000000000018',
        'efffffff-0000-4000-8000-000000000019',
        'efffffff-0000-4000-8000-000000000020',
        'efffffff-0000-4000-8000-000000000021',
        'efffffff-0000-4000-8000-000000000022',
        'efffffff-0000-4000-8000-000000000023',
        'efffffff-0000-4000-8000-000000000024',
        'efffffff-0000-4000-8000-000000000025',
        'efffffff-0000-4000-8000-000000000026',
        'efffffff-0000-4000-8000-000000000027',
        'efffffff-0000-4000-8000-000000000028',
        'e1500000-0000-4000-8000-000000000004',
        'e1500000-0000-4000-8000-000000000005',
        'f1000000-0000-4000-8000-000000000001',
        'f1000000-0000-4000-8000-000000000002',
        'f2000000-0000-4000-8000-000000000001',
        'f2000000-0000-4000-8000-000000000002',
        'f2000000-0000-4000-8000-000000000003',
        'f3000000-0000-4000-8000-000000000001',
        'f0000000-0000-4000-8000-000000000001',
        'f0000000-0000-4000-8000-000000000002',
        'e0200000-0000-4000-8000-000000000004',
        'e0200000-0000-4000-8000-000000000005',
        'e0200000-0000-4000-8000-000000000006',
        'efffffff-0000-4000-8000-000000000029',
        'efffffff-0000-4000-8000-000000000030',
        'efffffff-0000-4000-8000-000000000031',
        'efffffff-0000-4000-8000-000000000032',
        'efffffff-0000-4000-8000-000000000033',
        'efffffff-0000-4000-8000-000000000034',
        'efffffff-0000-4000-8000-000000000035',
        'efffffff-0000-4000-8000-000000000036',
        'efffffff-0000-4000-8000-000000000037',
        'efffffff-0000-4000-8000-000000000038',
        'efffffff-0000-4000-8000-000000000039',
        'efffffff-0000-4000-8000-000000000040',
        'efffffff-0000-4000-8000-000000000041',
        'efffffff-0000-4000-8000-000000000042',
        'efffffff-0000-4000-8000-000000000043',
        'efffffff-0000-4000-8000-000000000044',
        'efffffff-0000-4000-8000-000000000045',
        'efffffff-0000-4000-8000-000000000046',
        'efffffff-0000-4000-8000-000000000047',
        'efffffff-0000-4000-8000-000000000048',
        'efffffff-0000-4000-8000-000000000049'
    ]::UUID[];
BEGIN
    IF EXISTS (
        SELECT 1
        FROM (
            SELECT run_id AS id FROM ops.pipeline_run
            UNION ALL SELECT source_file_id FROM ops.source_file
            UNION ALL SELECT reconciliation_id FROM ops.reconciliation_result
            UNION ALL SELECT quarantine_id FROM ops.quarantine_record
            UNION ALL SELECT alert_id FROM ops.alert_record
            UNION ALL SELECT lineage_id FROM ops.lineage_record
            UNION ALL SELECT lock_id FROM ops.concurrency_lock
            UNION ALL SELECT retry_id FROM ops.retry_attempt
            UNION ALL SELECT unresolved_reference_id
                FROM ops.unresolved_dimension_references
            UNION ALL SELECT attempt_id FROM ops.publication_attempt
            UNION ALL SELECT evidence_id FROM ops.committed_publication_evidence
            UNION ALL SELECT failure_id FROM ops.publication_failure
            UNION ALL SELECT raw_record_id FROM raw.source_record
            UNION ALL SELECT source_record_key FROM raw.source_record
                WHERE source_record_key IS NOT NULL
            UNION ALL SELECT canonical_transaction_id
                FROM staging.working_canonical_transaction
            UNION ALL SELECT dimension_candidate_id
                FROM staging.working_dimension_candidate
            UNION ALL SELECT working_transaction_id
                FROM staging.working_fact_transaction
            UNION ALL SELECT working_ledger_id
                FROM staging.working_fact_finance_ledger
            UNION ALL SELECT ledger_effect_id
                FROM staging.working_fact_finance_ledger
            UNION ALL SELECT working_reconciliation_id
                FROM staging.working_reconciliation
        ) existing_ids
        WHERE id = ANY (fixture_ids)
    ) OR EXISTS (
        SELECT 1
        FROM ops.pipeline_watermark
        WHERE source_id = 'foundation_test'
          AND normal_watermark_type = 'normal'
    ) OR EXISTS (
        SELECT 1
        FROM ops.source_file
        WHERE source_id = 'foundation_test'
          AND partner_id = 'synthetic_partner'
          AND business_date = DATE '2026-01-02'
          AND file_identifier = 'daily-20260102.csv'
    ) OR EXISTS (
        SELECT 1
        FROM ops.concurrency_lock
        WHERE source_id = 'foundation_test'
          AND status = 'acquired'
    ) THEN
        RAISE EXCEPTION 'Deterministic Warehouse fixture collision.';
    END IF;
    PERFORM pg_temp.record_pass('deterministic fixture UUID collision guard');
END;
$fixture_collision_guard$;

SELECT pg_temp.expect_error(
    'invalid run status',
    $sql$ INSERT INTO ops.pipeline_run (
             run_id, source_id, domain, load_mode, trigger_type, run_status,
             batch_size, started_at, is_backfill
         ) VALUES (
             'efffffff-0000-4000-8000-000000000001', 'foundation_test',
             'FINANCE', 'incremental', 'test', 'not_a_run_status',
             100, CURRENT_TIMESTAMP, FALSE
         ) $sql$,
    '23514', 'ck_ops_pipeline_run_status'
);

SELECT pg_temp.expect_error(
    'incomplete run lower cursor',
    $sql$ INSERT INTO ops.pipeline_run (
             run_id, source_id, domain, load_mode, trigger_type, run_status,
             lower_timestamp, batch_size, started_at, is_backfill
         ) VALUES (
             'efffffff-0000-4000-8000-000000000002', 'foundation_test',
             'FINANCE', 'incremental', 'test', 'running',
             CURRENT_TIMESTAMP, 100, CURRENT_TIMESTAMP, FALSE
         ) $sql$,
    '23514', 'ck_ops_pipeline_run_lower_cursor_pair'
);

SELECT pg_temp.expect_error(
    'reversed run cursor bounds',
    $sql$ INSERT INTO ops.pipeline_run (
             run_id, source_id, domain, load_mode, trigger_type, run_status,
             lower_timestamp, lower_tie_breaker, upper_timestamp,
             upper_tie_breaker, batch_size, started_at, is_backfill
         ) VALUES (
             'efffffff-0000-4000-8000-000000000003', 'foundation_test',
             'FINANCE', 'incremental', 'test', 'running',
             '2026-01-02 00:00:00+00', 'f0000000-0000-4000-8000-000000000002',
             '2026-01-01 00:00:00+00', 'f0000000-0000-4000-8000-000000000001',
             100, CURRENT_TIMESTAMP, FALSE
         ) $sql$,
    '23514', 'ck_ops_pipeline_run_cursor_bounds_order'
);

INSERT INTO ops.pipeline_run (
    run_id, source_id, domain, load_mode, trigger_type, trigger_reference,
    run_status, lower_timestamp, lower_tie_breaker, upper_timestamp,
    upper_tie_breaker, overlap_interval, batch_size, started_at, is_backfill
)
VALUES (
    'e0000000-0000-4000-8000-000000000001',
    'foundation_test', 'FINANCE', 'incremental', 'test',
    'warehouse_foundation_schema_test',
    'running',
    '2026-01-01 00:00:00+00', 'f0000000-0000-4000-8000-000000000001',
    '2026-01-02 00:00:00+00', 'f0000000-0000-4000-8000-000000000002',
    INTERVAL '30 minutes', 100, CURRENT_TIMESTAMP, FALSE
);

INSERT INTO ops.pipeline_run (
    run_id, source_id, domain, load_mode, trigger_type, run_status,
    batch_size, started_at, is_backfill
)
VALUES (
    'e0000000-0000-4000-8000-000000000002',
    'foundation_test', 'FINANCE', 'full', 'test', 'running',
    100, CURRENT_TIMESTAMP, FALSE
);
SELECT pg_temp.record_pass('valid pipeline runs and composite cursor bounds');

INSERT INTO ops.pipeline_watermark (
    source_id, normal_watermark_type, watermark_timestamp, tie_breaker,
    source_revision, overlap_interval, last_successful_run_id, committed_at,
    status
)
VALUES (
    'foundation_test', 'normal',
    '2026-01-02 00:00:00+00', 'f0000000-0000-4000-8000-000000000002',
    8, INTERVAL '30 minutes',
    'e0000000-0000-4000-8000-000000000001', clock_timestamp(), 'OPEN_STATUS'
);

SELECT pg_temp.expect_error(
    'watermark cannot claim a different source owner',
    $sql$ INSERT INTO ops.pipeline_watermark (
             source_id, normal_watermark_type, watermark_timestamp, tie_breaker,
             source_revision, overlap_interval, last_successful_run_id, status
         ) VALUES (
             'another_source', 'normal',
             '2026-01-02 00:00:00+00',
             'f0000000-0000-4000-8000-000000000002',
             8, INTERVAL '30 minutes',
             'e0000000-0000-4000-8000-000000000001', 'OPEN_STATUS'
         ) $sql$,
    '23503', 'fk_ops_pipeline_watermark_run_source'
);

SELECT pg_temp.expect_error(
    'watermark cursor timestamp is mandatory',
    $sql$ INSERT INTO ops.pipeline_watermark (
             source_id, normal_watermark_type, watermark_timestamp, tie_breaker,
             source_revision, overlap_interval, status
         ) VALUES (
             'foundation_test_invalid', 'normal', NULL,
             'f0000000-0000-4000-8000-000000000002',
             8, INTERVAL '30 minutes', 'OPEN_STATUS'
         ) $sql$,
    '23502'
);

INSERT INTO ops.source_file (
    source_file_id, source_id, partner_id, business_date, file_identifier,
    checksum_sha256, expected_at, arrival_at, grace_interval, file_state,
    run_id, row_count, accepted_count, rejected_count, payload_location
)
VALUES (
    'e0100000-0000-4000-8000-000000000001',
    'foundation_test', 'synthetic_partner', DATE '2026-01-02', 'daily-20260102.csv',
    repeat('a', 64), CURRENT_TIMESTAMP, CURRENT_TIMESTAMP, INTERVAL '2 hours',
    'received', 'e0000000-0000-4000-8000-000000000001',
    4, 3, 1, 'synthetic/foundation-test/daily-20260102.csv'
);
SELECT pg_temp.expect_error(
    'invalid partner file state',
    $sql$ INSERT INTO ops.source_file (
             source_file_id, source_id, partner_id, business_date,
             file_identifier, grace_interval, file_state
         ) VALUES (
             'efffffff-0000-4000-8000-000000000004',
             'foundation_test', 'synthetic_partner', DATE '2026-01-03',
             'invalid.csv', INTERVAL '1 hour', 'not_a_file_state'
         ) $sql$,
    '23514', 'ck_ops_source_file_state'
);

SELECT pg_temp.expect_error(
    'partner file schedule identity is unique',
    $sql$ INSERT INTO ops.source_file (
             source_file_id, source_id, partner_id, business_date,
             file_identifier, grace_interval, file_state
         ) VALUES (
             'efffffff-0000-4000-8000-000000000028',
             'foundation_test', 'synthetic_partner', DATE '2026-01-02',
             'daily-20260102.csv', INTERVAL '1 hour', 'received'
         ) $sql$,
    '23505', 'uq_ops_source_file_schedule'
);

INSERT INTO ops.reconciliation_result (
    reconciliation_id, run_id, source_id, reconciliation_scope, domain,
    extracted_count, landed_count, accepted_count, status
)
VALUES (
    'e0200000-0000-4000-8000-000000000001',
    'e0000000-0000-4000-8000-000000000001',
    'foundation_test', 'count_only_aggregate', 'FINANCE',
    4, 4, 3, 'passed'
);

INSERT INTO ops.reconciliation_result (
    reconciliation_id, run_id, source_id, reconciliation_scope,
    source_record_key, domain, source_revision, target_revision,
    extracted_count, landed_count, accepted_count, status
)
VALUES (
    'e0200000-0000-4000-8000-000000000002',
    'e0000000-0000-4000-8000-000000000002',
    'foundation_test', 'record_count',
    'f1000000-0000-4000-8000-000000000001',
    'FINANCE', 7, 7, 1, 1, 1, 'passed'
);

INSERT INTO ops.reconciliation_result (
    reconciliation_id, run_id, source_id, reconciliation_scope,
    source_record_key, status
)
VALUES (
    'e0200000-0000-4000-8000-000000000004',
    'e0000000-0000-4000-8000-000000000001',
    'foundation_test', 'count_only_aggregate',
    'f1000000-0000-4000-8000-000000000001',
    'passed'
);

SELECT pg_temp.expect_error(
    'duplicate record reconciliation grain with NULL currency',
    $sql$ INSERT INTO ops.reconciliation_result (
             reconciliation_id, run_id, source_id, reconciliation_scope,
             source_record_key, status
         ) VALUES (
             'e0200000-0000-4000-8000-000000000005',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'count_only_aggregate',
             'f1000000-0000-4000-8000-000000000001',
             'passed'
         ) $sql$,
    '23505'
);

INSERT INTO ops.reconciliation_result (
    reconciliation_id, run_id, source_id, reconciliation_scope, domain,
    currency_code, extracted_count, landed_count, accepted_count,
    source_amount, target_amount, difference_amount, tolerance_amount, status
)
VALUES (
    'e0200000-0000-4000-8000-000000000003',
    'e0000000-0000-4000-8000-000000000001',
    'foundation_test', 'amount_usd', 'FINANCE', 'USD',
    2, 2, 2, 100.000000, 98.500000, 1.500000, 2.000000, 'passed'
);

SELECT pg_temp.expect_error(
    'duplicate aggregate reconciliation grain with NULL currency',
    $sql$ INSERT INTO ops.reconciliation_result (
             reconciliation_id, run_id, source_id, reconciliation_scope,
             domain, status
         ) VALUES (
             'e0200000-0000-4000-8000-000000000006',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'count_only_aggregate', 'FINANCE', 'passed'
         ) $sql$,
    '23505'
);

SELECT pg_temp.expect_error(
    'difference amount must equal source minus target',
    $sql$ INSERT INTO ops.reconciliation_result (
             reconciliation_id, run_id, source_id, reconciliation_scope,
             domain, currency_code, source_amount, target_amount,
             difference_amount, tolerance_amount, status
         ) VALUES (
             'efffffff-0000-4000-8000-000000000021',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'bad_difference', 'FINANCE', 'USD',
             10, 8, 3, 1, 'failed'
         ) $sql$,
    '23514', 'ck_ops_reconciliation_result_amounts'
);

SELECT pg_temp.expect_error(
    'monetary reconciliation requires comparison currency',
    $sql$ INSERT INTO ops.reconciliation_result (
             reconciliation_id, run_id, source_id, reconciliation_scope,
             source_amount, target_amount, difference_amount,
             tolerance_amount, status
         ) VALUES (
             'efffffff-0000-4000-8000-000000000022',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'missing_currency', 10, 8, 2, 1, 'failed'
         ) $sql$,
    '23514', 'ck_ops_reconciliation_result_amounts'
);

SELECT pg_temp.expect_error(
    'monetary reconciliation tolerance cannot be negative',
    $sql$ INSERT INTO ops.reconciliation_result (
             reconciliation_id, run_id, source_id, reconciliation_scope,
             domain, currency_code, source_amount, target_amount,
             difference_amount, tolerance_amount, status
         ) VALUES (
             'efffffff-0000-4000-8000-000000000027',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'negative_tolerance', 'FINANCE', 'USD',
             10, 8, 2, -1, 'failed'
         ) $sql$,
    '23514', 'ck_ops_reconciliation_result_amounts'
);

SELECT pg_temp.expect_error(
    'ops reconciliation rejects NaN source amount',
    $sql$ INSERT INTO ops.reconciliation_result (
             reconciliation_id, run_id, source_id, reconciliation_scope,
             domain, currency_code, source_amount, target_amount,
             difference_amount, tolerance_amount, status
         ) VALUES (
             'efffffff-0000-4000-8000-000000000029',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'nan_source', 'FINANCE', 'USD',
             'NaN', 8, 'NaN', 1, 'failed'
         ) $sql$,
    '23514', 'ck_ops_reconciliation_result_amounts_finite'
);

SELECT pg_temp.expect_error(
    'ops reconciliation rejects NaN target amount',
    $sql$ INSERT INTO ops.reconciliation_result (
             reconciliation_id, run_id, source_id, reconciliation_scope,
             domain, currency_code, source_amount, target_amount,
             difference_amount, tolerance_amount, status
         ) VALUES (
             'efffffff-0000-4000-8000-000000000030',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'nan_target', 'FINANCE', 'USD',
             10, 'NaN', 'NaN', 1, 'failed'
         ) $sql$,
    '23514', 'ck_ops_reconciliation_result_amounts_finite'
);

SELECT pg_temp.expect_error(
    'ops reconciliation rejects NaN difference amount',
    $sql$ INSERT INTO ops.reconciliation_result (
             reconciliation_id, run_id, source_id, reconciliation_scope,
             domain, currency_code, source_amount, target_amount,
             difference_amount, tolerance_amount, status
         ) VALUES (
             'efffffff-0000-4000-8000-000000000031',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'nan_difference', 'FINANCE', 'USD',
             'NaN', 'NaN', 'NaN', 1, 'failed'
         ) $sql$,
    '23514', 'ck_ops_reconciliation_result_amounts_finite'
);

SELECT pg_temp.expect_error(
    'ops reconciliation rejects NaN tolerance amount',
    $sql$ INSERT INTO ops.reconciliation_result (
             reconciliation_id, run_id, source_id, reconciliation_scope,
             domain, currency_code, source_amount, target_amount,
             difference_amount, tolerance_amount, status
         ) VALUES (
             'efffffff-0000-4000-8000-000000000032',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'nan_tolerance', 'FINANCE', 'USD',
             10, 8, 2, 'NaN', 'failed'
         ) $sql$,
    '23514', 'ck_ops_reconciliation_result_amounts_finite'
);

SELECT pg_temp.expect_error(
    'ops reconciliation rejects positive infinity at declared precision',
    $sql$ INSERT INTO ops.reconciliation_result (
             reconciliation_id, run_id, source_id, reconciliation_scope,
             domain, currency_code, source_amount, target_amount,
             difference_amount, tolerance_amount, status
         ) VALUES (
             'efffffff-0000-4000-8000-000000000033',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'infinite_source', 'FINANCE', 'USD',
             'Infinity', 8, 2, 1, 'failed'
         ) $sql$,
    '22003'
);

SELECT pg_temp.expect_error(
    'ops reconciliation rejects negative infinity at declared precision',
    $sql$ INSERT INTO ops.reconciliation_result (
             reconciliation_id, run_id, source_id, reconciliation_scope,
             domain, currency_code, source_amount, target_amount,
             difference_amount, tolerance_amount, status
         ) VALUES (
             'efffffff-0000-4000-8000-000000000045',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'negative_infinite_source', 'FINANCE', 'USD',
             '-Infinity', 8, 2, 1, 'failed'
         ) $sql$,
    '22003'
);

INSERT INTO ops.alert_record (
    alert_id, run_id, source_id, domain, severity, category, safe_summary,
    occurrence_count, first_seen_at, last_seen_at
)
VALUES (
    'e0400000-0000-4000-8000-000000000001',
    'e0000000-0000-4000-8000-000000000001',
    'foundation_test', 'FINANCE', 'OPEN_SEVERITY',
    'DATA_INTEGRITY', 'Synthetic foundation fixture alert', 1,
    CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
);

SELECT pg_temp.expect_error(
    'alert run/source mismatch',
    $sql$ INSERT INTO ops.alert_record (
             alert_id, run_id, source_id, severity, category, safe_summary,
             first_seen_at, last_seen_at
         ) VALUES (
             'efffffff-0000-4000-8000-000000000005',
             'e0000000-0000-4000-8000-000000000001',
             'another_source', 'LOW', 'DATA_INTEGRITY', 'synthetic',
             CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
         ) $sql$,
    '23503', 'fk_ops_alert_record_run_source'
);

INSERT INTO ops.concurrency_lock (
    lock_id, run_id, source_id, lock_owner, backend_pid,
    lower_timestamp, lower_tie_breaker, upper_timestamp, upper_tie_breaker,
    status, acquired_at
)
VALUES (
    'e0600000-0000-4000-8000-000000000001',
    'e0000000-0000-4000-8000-000000000001',
    'foundation_test', 'schema-test-owner', pg_backend_pid(),
    '2026-01-01 00:00:00+00', 'f0000000-0000-4000-8000-000000000001',
    '2026-01-02 00:00:00+00', 'f0000000-0000-4000-8000-000000000002',
    'acquired', CURRENT_TIMESTAMP
);

SELECT pg_temp.expect_error(
    'one persistent active metadata row per source',
    $sql$ INSERT INTO ops.concurrency_lock (
             lock_id, run_id, source_id, lock_owner, backend_pid,
             status, acquired_at
         ) VALUES (
             'e0600000-0000-4000-8000-000000000002',
             'e0000000-0000-4000-8000-000000000002',
             'foundation_test', 'another-owner', pg_backend_pid(),
             'acquired', CURRENT_TIMESTAMP
         ) $sql$,
    '23505'
);

UPDATE ops.concurrency_lock
SET status = 'released',
    released_at = CURRENT_TIMESTAMP
WHERE lock_id = 'e0600000-0000-4000-8000-000000000001';

INSERT INTO ops.concurrency_lock (
    lock_id, run_id, source_id, lock_owner, backend_pid, status, acquired_at
)
VALUES (
    'e0600000-0000-4000-8000-000000000002',
    'e0000000-0000-4000-8000-000000000002',
    'foundation_test', 'recovery-owner', pg_backend_pid(),
    'acquired', CURRENT_TIMESTAMP
);

UPDATE ops.concurrency_lock
SET status = 'released',
    released_at = CURRENT_TIMESTAMP
WHERE lock_id = 'e0600000-0000-4000-8000-000000000002';

DO $concurrency_recovery_assertions$
BEGIN
    IF (SELECT count(*) FROM ops.concurrency_lock
        WHERE source_id = 'foundation_test' AND status = 'released') <> 2 THEN
        RAISE EXCEPTION 'Released concurrency metadata blocked replacement ownership.';
    END IF;
    PERFORM pg_temp.record_pass(
        'released concurrency metadata permits later source-lock metadata'
    );
END;
$concurrency_recovery_assertions$;

SELECT pg_temp.expect_error(
    'lock cursor bounds must be ordered',
    $sql$ INSERT INTO ops.concurrency_lock (
             lock_id, run_id, source_id, lock_owner, backend_pid,
             lower_timestamp, lower_tie_breaker, upper_timestamp,
             upper_tie_breaker, status, acquired_at
         ) VALUES (
             'efffffff-0000-4000-8000-000000000006',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'invalid-bounds', pg_backend_pid(),
             '2026-01-02 00:00:00+00', 'f0000000-0000-4000-8000-000000000002',
             '2026-01-01 00:00:00+00', 'f0000000-0000-4000-8000-000000000001',
             'acquired', CURRENT_TIMESTAMP
         ) $sql$,
    '23514', 'ck_ops_concurrency_lock_cursor_bounds_order'
);

SELECT pg_temp.expect_error(
    'released lock requires release timestamp',
    $sql$ INSERT INTO ops.concurrency_lock (
             lock_id, run_id, source_id, lock_owner, backend_pid,
             status, acquired_at
         ) VALUES (
             'efffffff-0000-4000-8000-000000000007',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'invalid-release', pg_backend_pid(),
             'released', CURRENT_TIMESTAMP
         ) $sql$,
    '23514', 'ck_ops_concurrency_lock_release'
);

INSERT INTO ops.batch_checkpoint (
    run_id, batch_number, lower_timestamp, lower_tie_breaker,
    upper_timestamp, upper_tie_breaker, expected_record_count,
    landed_record_count, accepted_record_count, rejected_record_count,
    duplicate_record_count, inserted_record_count, updated_record_count,
    unchanged_record_count, status, started_at, finished_at
)
VALUES (
    'e0000000-0000-4000-8000-000000000001', 1,
    '2026-01-01 00:00:00+00', 'f0000000-0000-4000-8000-000000000001',
    '2026-01-02 00:00:00+00', 'f0000000-0000-4000-8000-000000000002',
    4, 4, 3, 1, 0, 2, 1, 0, 'reconciled',
    CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
);

SELECT pg_temp.expect_error(
    'negative checkpoint counts rejected',
    $sql$ INSERT INTO ops.batch_checkpoint (
             run_id, batch_number, expected_record_count, landed_record_count,
             accepted_record_count, rejected_record_count, duplicate_record_count,
             inserted_record_count, updated_record_count, unchanged_record_count,
             status
         ) VALUES (
             'e0000000-0000-4000-8000-000000000001', 2,
             -1, 0, 0, 0, 0, 0, 0, 0, 'pending'
         ) $sql$,
    '23514', 'ck_ops_batch_checkpoint_counts_nonnegative'
);

SELECT pg_temp.expect_error(
    'checkpoint cursor timestamps require tie-breakers',
    $sql$ INSERT INTO ops.batch_checkpoint (
             run_id, batch_number, lower_timestamp, expected_record_count,
             landed_record_count, accepted_record_count, rejected_record_count,
             duplicate_record_count, inserted_record_count, updated_record_count,
             unchanged_record_count, status
         ) VALUES (
             'e0000000-0000-4000-8000-000000000001', 3,
             CURRENT_TIMESTAMP, 0, 0, 0, 0, 0, 0, 0, 0, 'pending'
         ) $sql$,
    '23514', 'ck_ops_batch_checkpoint_lower_cursor_pair'
);

INSERT INTO ops.retry_attempt (
    retry_id, run_id, attempt_number, retry_status, source_id, started_at
)
VALUES (
    'e0700000-0000-4000-8000-000000000001',
    'e0000000-0000-4000-8000-000000000001',
    1, 'succeeded', 'foundation_test', CURRENT_TIMESTAMP
);

SELECT pg_temp.expect_error(
    'retry attempt number uniqueness',
    $sql$ INSERT INTO ops.retry_attempt (
             retry_id, run_id, attempt_number, retry_status, source_id, started_at
         ) VALUES (
             'e0700000-0000-4000-8000-000000000002',
             'e0000000-0000-4000-8000-000000000001',
             1, 'created', 'foundation_test', CURRENT_TIMESTAMP
         ) $sql$,
    '23505', 'uq_ops_retry_attempt_run_number'
);

INSERT INTO ops.unresolved_dimension_references (
    unresolved_reference_id, run_id, transaction_key, dimension_type,
    dimension_business_key, event_timestamp, status, retry_count,
    rematch_run_id, audit_payload
)
VALUES (
    'e0800000-0000-4000-8000-000000000001',
    'e0000000-0000-4000-8000-000000000001',
    NULL, 'account', 'source-account-absent',
    CURRENT_TIMESTAMP, 'OPEN_UNRESOLVED', 0,
    'e0000000-0000-4000-8000-000000000002', '{"fixture": true}'::jsonb
);

INSERT INTO ops.publication_attempt (
    attempt_id, run_id, attempt_number, attempt_status, started_at,
    finished_at, proposed_watermark_timestamp, proposed_watermark_tie_breaker,
    reconciliation_id, dbt_invocation_id
)
VALUES (
    'e0900000-0000-4000-8000-000000000001',
    'e0000000-0000-4000-8000-000000000001',
    1, 'succeeded', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP,
    '2026-01-02 00:00:00+00', 'f0000000-0000-4000-8000-000000000002',
    'e0200000-0000-4000-8000-000000000001', 'test-dbt-invocation-1'
);

INSERT INTO ops.publication_attempt (
    attempt_id, run_id, attempt_number, attempt_status, started_at,
    finished_at, reconciliation_id
)
VALUES (
    'e0900000-0000-4000-8000-000000000002',
    'e0000000-0000-4000-8000-000000000001',
    2, 'failed', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP,
    'e0200000-0000-4000-8000-000000000001'
);

SELECT pg_temp.expect_error(
    'publication attempt status is constrained',
    $sql$ INSERT INTO ops.publication_attempt (
             attempt_id, run_id, attempt_number, attempt_status, started_at
         ) VALUES (
             'efffffff-0000-4000-8000-000000000027',
             'e0000000-0000-4000-8000-000000000001',
             3, 'invalid_status', CURRENT_TIMESTAMP
         ) $sql$,
    '23514', 'ck_ops_publication_attempt_status'
);

SELECT pg_temp.expect_error(
    'publication attempt number uniqueness',
    $sql$ INSERT INTO ops.publication_attempt (
             attempt_id, run_id, attempt_number, attempt_status, started_at
         ) VALUES (
             'efffffff-0000-4000-8000-000000000008',
             'e0000000-0000-4000-8000-000000000001',
             1, 'created', CURRENT_TIMESTAMP
         ) $sql$,
    '23505', 'uq_ops_publication_attempt_run_number'
);

SELECT pg_temp.expect_error(
    'publication attempt cannot reference another run reconciliation',
    $sql$ INSERT INTO ops.publication_attempt (
             attempt_id, run_id, attempt_number, attempt_status, started_at,
             reconciliation_id
         ) VALUES (
             'efffffff-0000-4000-8000-000000000009',
             'e0000000-0000-4000-8000-000000000001',
             3, 'created', CURRENT_TIMESTAMP,
             'e0200000-0000-4000-8000-000000000002'
         ) $sql$,
    '23503', 'fk_ops_publication_attempt_reconciliation'
);

INSERT INTO ops.committed_publication_evidence (
    evidence_id, attempt_id, run_id, attempt_number, source_id,
    source_revision_upper_bound, cursor_upper_timestamp,
    cursor_upper_tie_breaker, committed_at, watermark_timestamp,
    watermark_tie_breaker, reconciliation_id, dbt_invocation_id,
    published_transaction_count, published_ledger_effect_count, payload_hash
)
VALUES (
    'e0a00000-0000-4000-8000-000000000001',
    'e0900000-0000-4000-8000-000000000001',
    'e0000000-0000-4000-8000-000000000001',
    1, 'foundation_test', 8,
    '2026-01-02 00:00:00+00', 'f0000000-0000-4000-8000-000000000002',
    clock_timestamp(), '2026-01-02 00:00:00+00',
    'f0000000-0000-4000-8000-000000000002',
    'e0200000-0000-4000-8000-000000000001',
    'test-dbt-invocation-1', 3, 2, repeat('b', 64)
);

SELECT pg_temp.expect_error(
    'committed evidence rejects negative published counts',
    $sql$ INSERT INTO ops.committed_publication_evidence (
             evidence_id, attempt_id, run_id, attempt_number, source_id,
             source_revision_upper_bound, cursor_upper_timestamp,
             cursor_upper_tie_breaker, committed_at, watermark_timestamp,
             watermark_tie_breaker, reconciliation_id,
             published_transaction_count, published_ledger_effect_count
         ) VALUES (
             'e0a00000-0000-4000-8000-000000000002',
             'e0900000-0000-4000-8000-000000000001',
             'e0000000-0000-4000-8000-000000000001',
             1, 'foundation_test', 8,
             '2026-01-02 00:00:00+00', 'f0000000-0000-4000-8000-000000000002',
             CURRENT_TIMESTAMP, '2026-01-02 00:00:00+00',
             'f0000000-0000-4000-8000-000000000002',
             'e0200000-0000-4000-8000-000000000001', -1, 0
         ) $sql$,
    '23514', 'ck_ops_committed_publication_evidence_counts'
);

SELECT pg_temp.expect_error(
    'one immutable committed evidence row per publication attempt',
    $sql$ INSERT INTO ops.committed_publication_evidence (
             evidence_id, attempt_id, run_id, attempt_number, source_id,
             source_revision_upper_bound, cursor_upper_timestamp,
             cursor_upper_tie_breaker, committed_at, watermark_timestamp,
             watermark_tie_breaker, reconciliation_id,
             published_transaction_count, published_ledger_effect_count
         ) VALUES (
             'efffffff-0000-4000-8000-000000000023',
             'e0900000-0000-4000-8000-000000000001',
             'e0000000-0000-4000-8000-000000000001',
             1, 'foundation_test', 8,
             '2026-01-02 00:00:00+00', 'f0000000-0000-4000-8000-000000000002',
             CURRENT_TIMESTAMP, '2026-01-02 00:00:00+00',
             'f0000000-0000-4000-8000-000000000002',
             'e0200000-0000-4000-8000-000000000001', 1, 0
         ) $sql$,
    '23505'
);

SELECT pg_temp.expect_error(
    'committed evidence requires a matching attempt',
    $sql$ INSERT INTO ops.committed_publication_evidence (
             evidence_id, attempt_id, run_id, attempt_number, source_id,
             source_revision_upper_bound, cursor_upper_timestamp,
             cursor_upper_tie_breaker, committed_at, watermark_timestamp,
             watermark_tie_breaker, reconciliation_id,
             published_transaction_count, published_ledger_effect_count
         ) VALUES (
             'efffffff-0000-4000-8000-000000000010',
             'efffffff-0000-4000-8000-000000000011',
             'e0000000-0000-4000-8000-000000000001',
             1, 'foundation_test', 8,
             '2026-01-02 00:00:00+00', 'f0000000-0000-4000-8000-000000000002',
             CURRENT_TIMESTAMP, '2026-01-02 00:00:00+00',
             'f0000000-0000-4000-8000-000000000002',
             'e0200000-0000-4000-8000-000000000001', 1, 0
         ) $sql$,
    '23503', 'fk_ops_committed_publication_evidence_attempt'
);

INSERT INTO ops.publication_failure (
    failure_id, attempt_id, run_id, failed_phase, error_code, error_class,
    sanitized_message, sqlstate, lock_owner, retryable, occurred_at, recorded_at
)
VALUES (
    'e0b00000-0000-4000-8000-000000000001',
    'e0900000-0000-4000-8000-000000000002',
    'e0000000-0000-4000-8000-000000000001',
    'publish', 'TEST_FAILURE', 'SyntheticFailure', 'synthetic failure only',
    'XX000', 'schema-test-owner', TRUE, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
);

SELECT pg_temp.expect_error(
    'one publication failure record per attempt',
    $sql$ INSERT INTO ops.publication_failure (
             failure_id, attempt_id, run_id, failed_phase, error_code,
             error_class, sanitized_message, retryable, occurred_at, recorded_at
         ) VALUES (
             'e0b00000-0000-4000-8000-000000000002',
             'e0900000-0000-4000-8000-000000000002',
             'e0000000-0000-4000-8000-000000000001',
             'publish', 'DUPLICATE', 'SyntheticFailure', 'synthetic',
             TRUE, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
         ) $sql$,
    '23505', 'uq_ops_publication_failure_attempt'
);

SELECT pg_temp.expect_error(
    'publication failure run/attempt relationship',
    $sql$ INSERT INTO ops.publication_failure (
        failure_id, attempt_id, run_id, failed_phase, error_code,
        error_class, sanitized_message, retryable, occurred_at, recorded_at
    ) VALUES (
        'efffffff-0000-4000-8000-000000000012',
        'e0900000-0000-4000-8000-000000000001',
        'e0000000-0000-4000-8000-000000000002',
        'publish', 'MISMATCH', 'SyntheticFailure', 'synthetic',
        TRUE, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
    ) $sql$,
    '23503', 'fk_ops_publication_failure_attempt'
);
INSERT INTO raw.source_record (
    raw_record_id, run_id, source_id, source_system, source_entity_type,
    source_identifier_type, source_identifier_mapping_version,
    source_record_key, source_record_key_original, source_revision,
    source_update_timestamp, source_event_timestamp, schema_version,
    payload_hash, raw_payload, landing_location, source_location,
    source_row_number
)
VALUES
    (
        'e1000000-0000-4000-8000-000000000001',
        'e0000000-0000-4000-8000-000000000001',
        'foundation_test', 'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
        'f1000000-0000-4000-8000-000000000001',
        'f1000000-0000-4000-8000-000000000001', 7,
        '2026-01-02 00:00:00+00', '2026-01-01 12:00:00+00', 'test-v1',
        repeat('c', 64), '{"transaction_type":"DEPOSIT","amount":"0.00"}'::jsonb,
        'synthetic/raw/foundation_test', 'synthetic/file-1.csv', 1
    ),
    (
        'e1000000-0000-4000-8000-000000000002',
        'e0000000-0000-4000-8000-000000000001',
        'foundation_test', 'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
        'f1000000-0000-4000-8000-000000000001',
        'f1000000-0000-4000-8000-000000000001', 7,
        '2026-01-02 00:00:00+00', '2026-01-01 12:00:00+00', 'test-v1',
        repeat('c', 64), '{"transaction_type":"DEPOSIT","amount":"0.00"}'::jsonb,
        'synthetic/raw/foundation_test', 'synthetic/file-1.csv', 2
    ),
    (
        'e1000000-0000-4000-8000-000000000003',
        'e0000000-0000-4000-8000-000000000001',
        'foundation_test', 'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
        'f1000000-0000-4000-8000-000000000001',
        'f1000000-0000-4000-8000-000000000001', 6,
        '2026-01-01 00:00:00+00', '2025-12-31 12:00:00+00', 'test-v1',
        repeat('d', 64), '{"transaction_type":"DEPOSIT","amount":"1.00"}'::jsonb,
        'synthetic/raw/foundation_test', 'synthetic/file-1.csv', 3
    ),
    (
        'e1000000-0000-4000-8000-000000000004',
        'e0000000-0000-4000-8000-000000000001',
        'foundation_test', 'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
        'f1000000-0000-4000-8000-000000000002',
        'f1000000-0000-4000-8000-000000000002', 1,
        '2026-01-02 00:00:00+00', '2026-01-01 13:00:00+00', 'test-v1',
        repeat('e', 64), '{"transaction_type":"DEPOSIT","amount":"10.00"}'::jsonb,
        'synthetic/raw/foundation_test', 'synthetic/file-1.csv', 4
    );

DO $raw_occurrence_assertions$
BEGIN
    IF (SELECT count(*) FROM raw.source_record
        WHERE run_id = 'e0000000-0000-4000-8000-000000000001'
          AND source_record_key = 'f1000000-0000-4000-8000-000000000001'
          AND source_revision = 7) <> 2 THEN
        RAISE EXCEPTION 'Raw duplicate physical occurrences were not preserved.';
    END IF;
    IF (SELECT count(DISTINCT source_revision) FROM raw.source_record
        WHERE run_id = 'e0000000-0000-4000-8000-000000000001'
          AND source_record_key = 'f1000000-0000-4000-8000-000000000001') <> 2 THEN
        RAISE EXCEPTION 'Raw source revisions were not preserved.';
    END IF;
    PERFORM pg_temp.record_pass('raw duplicate occurrences and source revisions preserved');
END;
$raw_occurrence_assertions$;

SELECT pg_temp.expect_error(
    'raw physical location and row must be supplied together',
    $sql$ INSERT INTO raw.source_record (
             raw_record_id, run_id, source_id, source_system, source_entity_type,
             source_identifier_type, source_identifier_mapping_version,
             source_record_key, source_record_key_original, schema_version,
             payload_hash, source_location
         ) VALUES (
             'efffffff-0000-4000-8000-000000000013',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
             'f1000000-0000-4000-8000-000000000001',
             'f1000000-0000-4000-8000-000000000001',
             'test-v1', repeat('f', 64), 'synthetic/partial-location'
         ) $sql$,
    '23514', 'ck_raw_source_record_location_row_pair'
);

SELECT pg_temp.expect_error(
    'raw canonical key requires original identifier',
    $sql$ INSERT INTO raw.source_record (
             raw_record_id, run_id, source_id, source_system, source_entity_type,
             source_identifier_type, source_identifier_mapping_version,
             source_record_key, schema_version, payload_hash
         ) VALUES (
             'efffffff-0000-4000-8000-000000000014',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
             'f1000000-0000-4000-8000-000000000001', 'test-v1', repeat('f', 64)
         ) $sql$,
    '23514', 'ck_raw_source_record_key_original'
);

SELECT pg_temp.expect_error(
    'raw source ownership must match the run',
    $sql$ INSERT INTO raw.source_record (
             raw_record_id, run_id, source_id, source_system, source_entity_type,
             source_identifier_type, source_identifier_mapping_version,
             schema_version, payload_hash
         ) VALUES (
             'efffffff-0000-4000-8000-000000000024',
             'e0000000-0000-4000-8000-000000000001',
             'another_source', 'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
             'test-v1', repeat('a', 64)
         ) $sql$,
    '23503', 'fk_raw_source_record_run_source'
);

INSERT INTO staging.working_source_record (
    run_id, raw_record_id, source_system, source_entity_type,
    source_identifier_type, source_identifier_mapping_version,
    source_record_key, source_record_key_original, source_revision,
    payload_hash, classification
)
VALUES
    ('e0000000-0000-4000-8000-000000000001',
     'e1000000-0000-4000-8000-000000000001',
     'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
     'f1000000-0000-4000-8000-000000000001',
     'f1000000-0000-4000-8000-000000000001', 7, repeat('c', 64), 'selected'),
    ('e0000000-0000-4000-8000-000000000001',
     'e1000000-0000-4000-8000-000000000002',
     'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
     'f1000000-0000-4000-8000-000000000001',
     'f1000000-0000-4000-8000-000000000001', 7, repeat('c', 64), 'duplicate'),
    ('e0000000-0000-4000-8000-000000000001',
     'e1000000-0000-4000-8000-000000000003',
     'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
     'f1000000-0000-4000-8000-000000000001',
     'f1000000-0000-4000-8000-000000000001', 6, repeat('d', 64), 'stale_revision'),
    ('e0000000-0000-4000-8000-000000000001',
     'e1000000-0000-4000-8000-000000000004',
     'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
     'f1000000-0000-4000-8000-000000000002',
     'f1000000-0000-4000-8000-000000000002', 1, repeat('e', 64), 'new');

DO $occurrence_classification_assertions$
BEGIN
    IF (SELECT count(*) FROM staging.working_source_record
        WHERE run_id = 'e0000000-0000-4000-8000-000000000001') <> 4
       OR (SELECT count(*) FROM staging.working_source_record
           WHERE run_id = 'e0000000-0000-4000-8000-000000000001'
             AND classification IN ('selected', 'duplicate', 'stale_revision', 'new')) <> 4 THEN
        RAISE EXCEPTION 'Run-scoped occurrence classifications were not retained.';
    END IF;
    PERFORM pg_temp.record_pass(
        'run-scoped occurrence-level selected, duplicate, stale, and new classifications'
    );
END;
$occurrence_classification_assertions$;

SELECT pg_temp.expect_error(
    'working occurrence classifications use the approved vocabulary',
    $sql$ INSERT INTO staging.working_source_record (
             run_id, raw_record_id, source_system, source_entity_type,
             source_identifier_type, source_identifier_mapping_version,
             source_record_key, source_record_key_original, payload_hash,
             classification
         ) VALUES (
             'e0000000-0000-4000-8000-000000000001',
             'efffffff-0000-4000-8000-000000000015',
             'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
             'f1000000-0000-4000-8000-000000000001',
             'f1000000-0000-4000-8000-000000000001',
             repeat('a', 64), 'unrecognized'
         ) $sql$,
    '23514', 'ck_staging_working_source_classification'
);

SELECT pg_temp.expect_error(
    'staging raw foreign key prevents cross-run occurrence',
    $sql$ INSERT INTO staging.working_source_record (
             run_id, raw_record_id, source_system, source_entity_type,
             source_identifier_type, source_identifier_mapping_version,
             source_record_key, source_record_key_original, payload_hash,
             classification
         ) VALUES (
             'e0000000-0000-4000-8000-000000000002',
             'e1000000-0000-4000-8000-000000000001',
             'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
             'f1000000-0000-4000-8000-000000000001',
             'f1000000-0000-4000-8000-000000000001',
             repeat('c', 64), 'selected'
         ) $sql$,
    '23503', 'fk_staging_working_source_raw'
);

INSERT INTO staging.working_canonical_transaction (
    run_id, canonical_transaction_id, raw_record_id, source_system,
    source_transaction_id, source_revision, source_update_timestamp,
    source_event_timestamp, domain, transaction_type, amount, currency_code,
    source_sign, payload_hash, classification
)
VALUES
    ('e0000000-0000-4000-8000-000000000001',
     'e1100000-0000-4000-8000-000000000001',
     'e1000000-0000-4000-8000-000000000001',
     'FINANCE_SOURCE', 'f1000000-0000-4000-8000-000000000001',
     7, '2026-01-02 00:00:00+00', '2026-01-01 12:00:00+00',
     'FINANCE', 'DEPOSIT', 0.000000, 'USD', 1, repeat('c', 64), 'new'),
    ('e0000000-0000-4000-8000-000000000001',
     'e1100000-0000-4000-8000-000000000002',
     'e1000000-0000-4000-8000-000000000004',
     'FINANCE_SOURCE', 'f1000000-0000-4000-8000-000000000002',
     1, '2026-01-02 00:00:00+00', '2026-01-01 13:00:00+00',
     'FINANCE', 'DEPOSIT', 10.000000, 'USD', 1, repeat('e', 64), 'new');

SELECT pg_temp.expect_error(
    'canonical revision is unique within a run and source',
    $sql$ INSERT INTO staging.working_canonical_transaction (
             run_id, canonical_transaction_id, raw_record_id, source_system,
             source_transaction_id, source_revision, source_event_timestamp,
             domain, transaction_type, amount, currency_code, source_sign,
             payload_hash, classification
         ) VALUES (
             'e0000000-0000-4000-8000-000000000001',
             'efffffff-0000-4000-8000-000000000016',
             'e1000000-0000-4000-8000-000000000002',
             'FINANCE_SOURCE', 'f1000000-0000-4000-8000-000000000001',
             7, '2026-01-01 12:00:00+00', 'FINANCE', 'DEPOSIT',
             0, 'USD', 1, repeat('c', 64), 'new'
         ) $sql$,
    '23505', 'uq_staging_working_canonical_revision'
);

SELECT pg_temp.expect_error(
    'canonical transaction rejects NaN amount',
    $sql$ INSERT INTO staging.working_canonical_transaction (
             run_id, canonical_transaction_id, raw_record_id, source_system,
             source_transaction_id, source_revision, source_event_timestamp,
             domain, transaction_type, amount, currency_code, source_sign,
             payload_hash, classification
         ) VALUES (
             'e0000000-0000-4000-8000-000000000001',
             'efffffff-0000-4000-8000-000000000039',
             'e1000000-0000-4000-8000-000000000001',
             'FINANCE_SOURCE', 'f1000000-0000-4000-8000-000000000001',
             8, '2026-01-01 12:00:00+00', 'FINANCE', 'DEPOSIT',
             'NaN', 'USD', 1, repeat('c', 64), 'new'
         ) $sql$,
    '23514', 'ck_staging_working_canonical_amount_finite'
);

SELECT pg_temp.expect_error(
    'canonical transaction rejects positive infinity at declared precision',
    $sql$ INSERT INTO staging.working_canonical_transaction (
             run_id, canonical_transaction_id, raw_record_id, source_system,
             source_transaction_id, source_revision, source_event_timestamp,
             domain, transaction_type, amount, currency_code, source_sign,
             payload_hash, classification
         ) VALUES (
             'e0000000-0000-4000-8000-000000000001',
             'efffffff-0000-4000-8000-000000000040',
             'e1000000-0000-4000-8000-000000000001',
             'FINANCE_SOURCE', 'f1000000-0000-4000-8000-000000000001',
             9, '2026-01-01 12:00:00+00', 'FINANCE', 'DEPOSIT',
             'Infinity', 'USD', 1, repeat('c', 64), 'new'
         ) $sql$,
    '22003'
);

SELECT pg_temp.expect_error(
    'canonical transaction rejects negative infinity at declared precision',
    $sql$ INSERT INTO staging.working_canonical_transaction (
             run_id, canonical_transaction_id, raw_record_id, source_system,
             source_transaction_id, source_revision, source_event_timestamp,
             domain, transaction_type, amount, currency_code, source_sign,
             payload_hash, classification
         ) VALUES (
             'e0000000-0000-4000-8000-000000000001',
             'efffffff-0000-4000-8000-000000000046',
             'e1000000-0000-4000-8000-000000000001',
             'FINANCE_SOURCE', 'f1000000-0000-4000-8000-000000000001',
             10, '2026-01-01 12:00:00+00', 'FINANCE', 'DEPOSIT',
             '-Infinity', 'USD', 1, repeat('c', 64), 'new'
         ) $sql$,
    '22003'
);

INSERT INTO staging.working_dimension_candidate (
    run_id, dimension_candidate_id, raw_record_id, dimension_type,
    source_system, dimension_business_key, source_revision,
    effective_start_at, effective_end_at, is_current, attribute_payload,
    payload_hash
)
VALUES (
    'e0000000-0000-4000-8000-000000000001',
    'e1200000-0000-4000-8000-000000000001',
    'e1000000-0000-4000-8000-000000000001',
    'account', 'FINANCE_SOURCE', 'f3000000-0000-4000-8000-000000000001',
    7, '2026-01-01 00:00:00+00', '2026-02-01 00:00:00+00', TRUE,
    '{"status":"ACTIVE"}'::jsonb, repeat('c', 64)
);

SELECT pg_temp.expect_error(
    'working dimension effective window must be increasing',
    $sql$ INSERT INTO staging.working_dimension_candidate (
             run_id, dimension_candidate_id, raw_record_id, dimension_type,
             source_system, dimension_business_key, effective_start_at,
             effective_end_at, attribute_payload, payload_hash
         ) VALUES (
             'e0000000-0000-4000-8000-000000000001',
             'e1200000-0000-4000-8000-000000000002',
             'e1000000-0000-4000-8000-000000000001',
             'account', 'FINANCE_SOURCE', 'invalid-window',
             '2026-02-01 00:00:00+00', '2026-01-01 00:00:00+00',
             '{}'::jsonb, repeat('a', 64)
         ) $sql$,
    '23514', 'ck_staging_working_dimension_window'
);

INSERT INTO staging.working_fact_transaction (
    run_id, working_transaction_id, canonical_transaction_id,
    source_system, domain, source_transaction_id, source_revision,
    transaction_type, transaction_timestamp, currency_code,
    transaction_amount, source_sign, account_natural_key
)
VALUES
    ('e0000000-0000-4000-8000-000000000001',
     'e1300000-0000-4000-8000-000000000001',
     'e1100000-0000-4000-8000-000000000001',
     'FINANCE_SOURCE', 'FINANCE', 'f1000000-0000-4000-8000-000000000001',
     7, 'DEPOSIT', '2026-01-01 12:00:00+00', 'USD',
     0.000000, 1, 'f3000000-0000-4000-8000-000000000001'),
    ('e0000000-0000-4000-8000-000000000001',
     'e1300000-0000-4000-8000-000000000002',
     'e1100000-0000-4000-8000-000000000002',
     'FINANCE_SOURCE', 'FINANCE', 'f1000000-0000-4000-8000-000000000002',
     1, 'DEPOSIT', '2026-01-01 13:00:00+00', 'USD',
     10.000000, 1, 'f3000000-0000-4000-8000-000000000001');

SELECT pg_temp.expect_error(
    'working fact business candidate is unique',
    $sql$ INSERT INTO staging.working_fact_transaction (
             run_id, working_transaction_id, canonical_transaction_id,
             source_system, domain, source_transaction_id, source_revision,
             transaction_type, transaction_timestamp, currency_code,
             transaction_amount, source_sign
         ) VALUES (
             'e0000000-0000-4000-8000-000000000001',
             'efffffff-0000-4000-8000-000000000017',
             'e1100000-0000-4000-8000-000000000002',
             'FINANCE_SOURCE', 'FINANCE', 'f1000000-0000-4000-8000-000000000002',
             1, 'DEPOSIT', '2026-01-01 13:00:00+00', 'USD', 10, 1
         ) $sql$,
    '23505', 'uq_staging_working_fact_candidate'
);

SELECT pg_temp.expect_error(
    'working fact transaction rejects NaN amount',
    $sql$ INSERT INTO staging.working_fact_transaction (
             run_id, working_transaction_id, canonical_transaction_id,
             source_system, domain, source_transaction_id, source_revision,
             transaction_type, transaction_timestamp, currency_code,
             transaction_amount, source_sign
         ) VALUES (
             'e0000000-0000-4000-8000-000000000001',
             'efffffff-0000-4000-8000-000000000041',
             'e1100000-0000-4000-8000-000000000002',
             'FINANCE_SOURCE', 'FINANCE', 'f1000000-0000-4000-8000-000000000003',
             1, 'DEPOSIT', '2026-01-01 14:00:00+00', 'USD', 'NaN', 1
         ) $sql$,
    '23514', 'ck_staging_working_fact_amount_finite'
);

SELECT pg_temp.expect_error(
    'working fact transaction rejects positive infinity at declared precision',
    $sql$ INSERT INTO staging.working_fact_transaction (
             run_id, working_transaction_id, canonical_transaction_id,
             source_system, domain, source_transaction_id, source_revision,
             transaction_type, transaction_timestamp, currency_code,
             transaction_amount, source_sign
         ) VALUES (
             'e0000000-0000-4000-8000-000000000001',
             'efffffff-0000-4000-8000-000000000042',
             'e1100000-0000-4000-8000-000000000002',
             'FINANCE_SOURCE', 'FINANCE', 'f1000000-0000-4000-8000-000000000003',
             2, 'DEPOSIT', '2026-01-01 14:00:00+00', 'USD', 'Infinity', 1
         ) $sql$,
    '22003'
);

SELECT pg_temp.expect_error(
    'working fact transaction rejects negative infinity at declared precision',
    $sql$ INSERT INTO staging.working_fact_transaction (
             run_id, working_transaction_id, canonical_transaction_id,
             source_system, domain, source_transaction_id, source_revision,
             transaction_type, transaction_timestamp, currency_code,
             transaction_amount, source_sign
         ) VALUES (
             'e0000000-0000-4000-8000-000000000001',
             'efffffff-0000-4000-8000-000000000047',
             'e1100000-0000-4000-8000-000000000002',
             'FINANCE_SOURCE', 'FINANCE', 'f1000000-0000-4000-8000-000000000003',
             3, 'DEPOSIT', '2026-01-01 14:00:00+00', 'USD', '-Infinity', 1
         ) $sql$,
    '22003'
);

INSERT INTO staging.working_fact_finance_ledger (
    run_id, working_ledger_id, working_transaction_id, ledger_effect_id,
    source_transaction_id, source_revision, source_account_natural_key,
    ledger_effect, signed_amount, currency_code, effect_timestamp
)
VALUES
    ('e0000000-0000-4000-8000-000000000001',
     'e1400000-0000-4000-8000-000000000001',
     'e1300000-0000-4000-8000-000000000002',
     'f2000000-0000-4000-8000-000000000001',
     'f1000000-0000-4000-8000-000000000002', 1,
     'f3000000-0000-4000-8000-000000000001',
     'DEBIT', -10.000000, 'USD', '2026-01-01 13:00:00+00'),
    ('e0000000-0000-4000-8000-000000000001',
     'e1400000-0000-4000-8000-000000000002',
     'e1300000-0000-4000-8000-000000000002',
     'f2000000-0000-4000-8000-000000000002',
     'f1000000-0000-4000-8000-000000000002', 1,
     'f3000000-0000-4000-8000-000000000001',
     'CREDIT', 10.000000, 'USD', '2026-01-01 13:00:00+00');

DO $ledger_and_zero_value_assertions$
BEGIN
    IF (SELECT count(*) FROM staging.working_fact_finance_ledger
        WHERE run_id = 'e0000000-0000-4000-8000-000000000001'
          AND working_transaction_id = 'e1300000-0000-4000-8000-000000000002') <> 2
       OR (SELECT sum(signed_amount) FROM staging.working_fact_finance_ledger
           WHERE run_id = 'e0000000-0000-4000-8000-000000000001'
             AND working_transaction_id = 'e1300000-0000-4000-8000-000000000002') <> 0 THEN
        RAISE EXCEPTION 'Working transfer ledger effects do not balance.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM staging.working_fact_finance_ledger
        WHERE run_id = 'e0000000-0000-4000-8000-000000000001'
          AND working_transaction_id = 'e1300000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'Zero-value fixture unexpectedly has a ledger effect.';
    END IF;
    PERFORM pg_temp.record_pass(
        'nonzero ledger pair balances and zero-value transaction has no fixture effect'
    );
END;
$ledger_and_zero_value_assertions$;

SELECT pg_temp.expect_error(
    'zero signed ledger amount rejected',
    $sql$ INSERT INTO staging.working_fact_finance_ledger (
             run_id, working_ledger_id, working_transaction_id, ledger_effect_id,
             source_transaction_id, source_revision, source_account_natural_key,
             ledger_effect, signed_amount, currency_code, effect_timestamp
         ) VALUES (
             'e0000000-0000-4000-8000-000000000001',
             'e1400000-0000-4000-8000-000000000003',
             'e1300000-0000-4000-8000-000000000001',
             'f2000000-0000-4000-8000-000000000003',
             'f1000000-0000-4000-8000-000000000001', 7,
             'f3000000-0000-4000-8000-000000000001',
             'DEBIT', 0, 'USD', CURRENT_TIMESTAMP
         ) $sql$,
    '23514', 'ck_staging_working_ledger_sign'
);

SELECT pg_temp.expect_error(
    'working ledger rejects NaN signed amount',
    $sql$ INSERT INTO staging.working_fact_finance_ledger (
             run_id, working_ledger_id, working_transaction_id, ledger_effect_id,
             source_transaction_id, source_revision, source_account_natural_key,
             ledger_effect, signed_amount, currency_code, effect_timestamp
         ) VALUES (
             'e0000000-0000-4000-8000-000000000001',
             'efffffff-0000-4000-8000-000000000049',
             'e1300000-0000-4000-8000-000000000002',
             'f2000000-0000-4000-8000-000000000003',
             'f1000000-0000-4000-8000-000000000002', 1,
             'f3000000-0000-4000-8000-000000000001',
             'CREDIT', 'NaN', 'USD', CURRENT_TIMESTAMP
         ) $sql$,
    '23514', 'ck_staging_working_ledger_amount_finite'
);

SELECT pg_temp.expect_error(
    'working ledger rejects positive infinity at declared precision',
    $sql$ INSERT INTO staging.working_fact_finance_ledger (
             run_id, working_ledger_id, working_transaction_id, ledger_effect_id,
             source_transaction_id, source_revision, source_account_natural_key,
             ledger_effect, signed_amount, currency_code, effect_timestamp
         ) VALUES (
             'e0000000-0000-4000-8000-000000000001',
             'e1400000-0000-4000-8000-000000000003',
             'e1300000-0000-4000-8000-000000000002',
             'f2000000-0000-4000-8000-000000000003',
             'f1000000-0000-4000-8000-000000000002', 2,
             'f3000000-0000-4000-8000-000000000001',
             'DEBIT', 'Infinity', 'USD', CURRENT_TIMESTAMP
         ) $sql$,
    '22003'
);

SELECT pg_temp.expect_error(
    'working ledger rejects negative infinity at declared precision',
    $sql$ INSERT INTO staging.working_fact_finance_ledger (
             run_id, working_ledger_id, working_transaction_id, ledger_effect_id,
             source_transaction_id, source_revision, source_account_natural_key,
             ledger_effect, signed_amount, currency_code, effect_timestamp
         ) VALUES (
             'e0000000-0000-4000-8000-000000000001',
             'e1400000-0000-4000-8000-000000000003',
             'e1300000-0000-4000-8000-000000000002',
             'f2000000-0000-4000-8000-000000000003',
             'f1000000-0000-4000-8000-000000000002', 3,
             'f3000000-0000-4000-8000-000000000001',
             'DEBIT', '-Infinity', 'USD', CURRENT_TIMESTAMP
         ) $sql$,
    '22003'
);

INSERT INTO staging.working_reconciliation (
    working_reconciliation_id, run_id, source_id, reconciliation_scope,
    domain, extracted_count, landed_count, accepted_count, status
)
VALUES (
    'e1500000-0000-4000-8000-000000000001',
    'e0000000-0000-4000-8000-000000000001',
    'foundation_test', 'count_only_aggregate', 'FINANCE',
    4, 4, 3, 'passed'
);

INSERT INTO staging.working_reconciliation (
    working_reconciliation_id, run_id, source_id, reconciliation_scope,
    source_record_key, domain, source_revision, target_revision,
    currency_code, extracted_count, landed_count, accepted_count,
    source_amount, target_amount, difference_amount, tolerance_amount, status
)
VALUES (
    'e1500000-0000-4000-8000-000000000002',
    'e0000000-0000-4000-8000-000000000001',
    'foundation_test', 'amount_record',
    'f1000000-0000-4000-8000-000000000001',
    'FINANCE', 7, 7, 'USD', 1, 1, 1,
    0.000000, 0.000000, 0.000000, 0.000000, 'passed'
);

SELECT pg_temp.expect_error(
    'working reconciliation rejects NaN source amount',
    $sql$ INSERT INTO staging.working_reconciliation (
             working_reconciliation_id, run_id, source_id,
             reconciliation_scope, domain, currency_code,
             source_amount, target_amount, difference_amount,
             tolerance_amount, status
         ) VALUES (
             'efffffff-0000-4000-8000-000000000034',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'nan_source', 'FINANCE', 'USD',
             'NaN', 8, 'NaN', 1, 'failed'
         ) $sql$,
    '23514', 'ck_staging_working_reconciliation_amounts_finite'
);

SELECT pg_temp.expect_error(
    'working reconciliation rejects NaN target amount',
    $sql$ INSERT INTO staging.working_reconciliation (
             working_reconciliation_id, run_id, source_id,
             reconciliation_scope, domain, currency_code,
             source_amount, target_amount, difference_amount,
             tolerance_amount, status
         ) VALUES (
             'efffffff-0000-4000-8000-000000000035',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'nan_target', 'FINANCE', 'USD',
             10, 'NaN', 'NaN', 1, 'failed'
         ) $sql$,
    '23514', 'ck_staging_working_reconciliation_amounts_finite'
);

SELECT pg_temp.expect_error(
    'working reconciliation rejects NaN difference amount',
    $sql$ INSERT INTO staging.working_reconciliation (
             working_reconciliation_id, run_id, source_id,
             reconciliation_scope, domain, currency_code,
             source_amount, target_amount, difference_amount,
             tolerance_amount, status
         ) VALUES (
             'efffffff-0000-4000-8000-000000000036',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'nan_difference', 'FINANCE', 'USD',
             'NaN', 'NaN', 'NaN', 1, 'failed'
         ) $sql$,
    '23514', 'ck_staging_working_reconciliation_amounts_finite'
);

SELECT pg_temp.expect_error(
    'working reconciliation rejects NaN tolerance amount',
    $sql$ INSERT INTO staging.working_reconciliation (
             working_reconciliation_id, run_id, source_id,
             reconciliation_scope, domain, currency_code,
             source_amount, target_amount, difference_amount,
             tolerance_amount, status
         ) VALUES (
             'efffffff-0000-4000-8000-000000000037',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'nan_tolerance', 'FINANCE', 'USD',
             10, 8, 2, 'NaN', 'failed'
         ) $sql$,
    '23514', 'ck_staging_working_reconciliation_amounts_finite'
);

SELECT pg_temp.expect_error(
    'working reconciliation rejects positive infinity at declared precision',
    $sql$ INSERT INTO staging.working_reconciliation (
             working_reconciliation_id, run_id, source_id,
             reconciliation_scope, domain, currency_code,
             source_amount, target_amount, difference_amount,
             tolerance_amount, status
         ) VALUES (
             'efffffff-0000-4000-8000-000000000038',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'infinite_source', 'FINANCE', 'USD',
             'Infinity', 8, 2, 1, 'failed'
         ) $sql$,
    '22003'
);

SELECT pg_temp.expect_error(
    'working reconciliation rejects negative infinity at declared precision',
    $sql$ INSERT INTO staging.working_reconciliation (
             working_reconciliation_id, run_id, source_id,
             reconciliation_scope, domain, currency_code,
             source_amount, target_amount, difference_amount,
             tolerance_amount, status
         ) VALUES (
             'efffffff-0000-4000-8000-000000000048',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'negative_infinite_source', 'FINANCE', 'USD',
             '-Infinity', 8, 2, 1, 'failed'
         ) $sql$,
    '22003'
);

INSERT INTO staging.working_reconciliation (
    working_reconciliation_id, run_id, source_id, reconciliation_scope,
    source_record_key, status
)
VALUES (
    'e1500000-0000-4000-8000-000000000003',
    'e0000000-0000-4000-8000-000000000001',
    'foundation_test', 'count_only_aggregate',
    'f1000000-0000-4000-8000-000000000001',
    'passed'
);

SELECT pg_temp.expect_error(
    'working record reconciliation grain is unique with NULL currency',
    $sql$ INSERT INTO staging.working_reconciliation (
             working_reconciliation_id, run_id, source_id,
             reconciliation_scope, source_record_key, status
         ) VALUES (
             'e1500000-0000-4000-8000-000000000004',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'count_only_aggregate',
             'f1000000-0000-4000-8000-000000000001',
             'passed'
         ) $sql$,
    '23505'
);

SELECT pg_temp.expect_error(
    'working reconciliation rejects negative counts',
    $sql$ INSERT INTO staging.working_reconciliation (
             working_reconciliation_id, run_id, source_id,
             reconciliation_scope, extracted_count, status
         ) VALUES (
             'e1500000-0000-4000-8000-000000000005',
             'e0000000-0000-4000-8000-000000000001',
             'foundation_test', 'bad_count', -1, 'failed'
         ) $sql$,
    '23514', 'ck_staging_working_reconciliation_counts_nonnegative'
);

INSERT INTO ops.quarantine_record (
    quarantine_id, run_id, raw_record_id, source_id,
    source_record_key_original, source_entity_type, source_identifier_type,
    source_identifier_mapping_version, source_revision, payload_hash,
    rule_id, reason, classification, status
)
VALUES (
    'e0300000-0000-4000-8000-000000000001',
    'e0000000-0000-4000-8000-000000000001',
    'e1000000-0000-4000-8000-000000000001',
    'foundation_test', 'f1000000-0000-4000-8000-000000000001',
    'transaction', 'uuid', 'native-v1', 7, repeat('c', 64),
    'TEST_ONLY', 'synthetic rejected-record evidence',
    'OPEN_CLASSIFICATION', 'OPEN_STATUS'
);

SELECT pg_temp.expect_error(
    'quarantine row must refer to raw record in same run',
    $sql$ INSERT INTO ops.quarantine_record (
             quarantine_id, run_id, raw_record_id, source_id,
             source_record_key_original, source_entity_type, source_identifier_type,
             source_identifier_mapping_version, payload_hash, rule_id, reason,
             classification, status
         ) VALUES (
             'efffffff-0000-4000-8000-000000000018',
             'e0000000-0000-4000-8000-000000000002',
             'e1000000-0000-4000-8000-000000000001',
             'foundation_test', 'f1000000-0000-4000-8000-000000000001',
             'transaction', 'uuid', 'native-v1', repeat('c', 64),
             'TEST_ONLY', 'synthetic', 'OPEN_CLASSIFICATION', 'OPEN_STATUS'
         ) $sql$,
    '23503', 'fk_ops_quarantine_record_raw'
);

INSERT INTO ops.lineage_record (
    lineage_id, run_id, raw_record_id, canonical_transaction_id, source_system,
    source_entity_type, source_identifier_type, source_identifier_mapping_version,
    source_record_key, source_record_key_original, source_revision,
    validation_classification, target_table, target_key, target_row_version,
    dbt_model
)
VALUES
    ('e0500000-0000-4000-8000-000000000001',
     'e0000000-0000-4000-8000-000000000001',
     'e1000000-0000-4000-8000-000000000001',
     'e1100000-0000-4000-8000-000000000001',
     'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
     'f1000000-0000-4000-8000-000000000001',
     'f1000000-0000-4000-8000-000000000001', 7,
     'new', 'warehouse.fact_transactions', '9001', 'revision-7', 'int_transactions'),
    ('e0500000-0000-4000-8000-000000000002',
     'e0000000-0000-4000-8000-000000000001',
     'e1000000-0000-4000-8000-000000000001',
     'e1100000-0000-4000-8000-000000000001',
     'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
     'f1000000-0000-4000-8000-000000000001',
     'f1000000-0000-4000-8000-000000000001', 7,
     'newer_revision', 'warehouse.dim_account', '7001', 'version-2', 'dim_account');

SELECT pg_temp.expect_error(
    'lineage source occurrence must belong to the same run',
    $sql$ INSERT INTO ops.lineage_record (
             lineage_id, run_id, raw_record_id, source_system,
             source_entity_type, source_identifier_type,
             source_identifier_mapping_version, validation_classification,
             target_table, target_key
         ) VALUES (
             'efffffff-0000-4000-8000-000000000025',
             'e0000000-0000-4000-8000-000000000002',
             'e1000000-0000-4000-8000-000000000001',
             'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
             'selected', 'warehouse.fact_transactions', '9001'
         ) $sql$,
    '23503', 'fk_ops_lineage_record_raw'
);

SELECT pg_temp.expect_error(
    'lineage target version is unique for each source occurrence',
    $sql$ INSERT INTO ops.lineage_record (
             lineage_id, run_id, raw_record_id, source_system,
             source_entity_type, source_identifier_type,
             source_identifier_mapping_version, source_record_key,
             source_record_key_original, source_revision,
             validation_classification, target_table, target_key, target_row_version
         ) VALUES (
             'efffffff-0000-4000-8000-000000000019',
             'e0000000-0000-4000-8000-000000000001',
             'e1000000-0000-4000-8000-000000000001',
             'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
             'f1000000-0000-4000-8000-000000000001',
             'f1000000-0000-4000-8000-000000000001', 7,
             'new', 'warehouse.fact_transactions', '9001', 'revision-7'
         ) $sql$,
    '23505'
);

SELECT pg_temp.expect_error(
    'lineage classification is limited to target-bearing outcomes',
    $sql$ INSERT INTO ops.lineage_record (
             lineage_id, run_id, raw_record_id, source_system,
             source_entity_type, source_identifier_type,
             source_identifier_mapping_version, validation_classification,
             target_table, target_key
         ) VALUES (
             'efffffff-0000-4000-8000-000000000020',
             'e0000000-0000-4000-8000-000000000001',
             'e1000000-0000-4000-8000-000000000001',
             'FINANCE_SOURCE', 'transaction', 'uuid', 'native-v1',
             'duplicate', 'warehouse.fact_transactions', '9001'
         ) $sql$,
    '23514', 'ck_ops_lineage_record_validation_classification'
);

DO $reconciliation_uniqueness_assertions$
BEGIN
    IF (SELECT count(*) FROM ops.reconciliation_result
        WHERE run_id = 'e0000000-0000-4000-8000-000000000001'
          AND reconciliation_scope = 'amount_usd') <> 1 THEN
        RAISE EXCEPTION 'Currency-aware reconciliation fixture is missing.';
    END IF;
    IF (SELECT currency_code FROM ops.reconciliation_result
        WHERE reconciliation_id = 'e0200000-0000-4000-8000-000000000003')
       IS DISTINCT FROM 'USD'::char(3) THEN
        RAISE EXCEPTION 'Monetary reconciliation lost its currency context.';
    END IF;
    PERFORM pg_temp.record_pass(
        'aggregate, record, nullable-currency, and currency-aware reconciliation grains'
    );
END;
$reconciliation_uniqueness_assertions$;

SELECT pg_temp.expect_error(
    'raw records are retained while lineage references them',
    $sql$ DELETE FROM raw.source_record
         WHERE raw_record_id = 'e1000000-0000-4000-8000-000000000001' $sql$,
    '23503'
);

SELECT pg_temp.expect_error(
    'run deletion is restricted by retained raw/audit evidence',
    $sql$ DELETE FROM ops.pipeline_run
         WHERE run_id = 'e0000000-0000-4000-8000-000000000001' $sql$,
    '23503'
);

SELECT pg_temp.expect_error(
    'reconciliation result deletion is restricted by publication history',
    $sql$ DELETE FROM ops.reconciliation_result
         WHERE reconciliation_id = 'e0200000-0000-4000-8000-000000000001' $sql$,
    '23503'
);

-- Terminal working-data cleanup is explicit and leaves raw and audit evidence.
DELETE FROM staging.working_fact_finance_ledger
WHERE run_id = 'e0000000-0000-4000-8000-000000000001';
DELETE FROM staging.working_fact_transaction
WHERE run_id = 'e0000000-0000-4000-8000-000000000001';
DELETE FROM staging.working_reconciliation
WHERE run_id = 'e0000000-0000-4000-8000-000000000001';
DELETE FROM staging.working_dimension_candidate
WHERE run_id = 'e0000000-0000-4000-8000-000000000001';
DELETE FROM staging.working_canonical_transaction
WHERE run_id = 'e0000000-0000-4000-8000-000000000001';
DELETE FROM staging.working_source_record
WHERE run_id = 'e0000000-0000-4000-8000-000000000001';

DO $cleanup_assertions$
BEGIN
    IF EXISTS (
        SELECT 1 FROM staging.working_source_record
        WHERE run_id = 'e0000000-0000-4000-8000-000000000001'
    ) OR EXISTS (
        SELECT 1 FROM staging.working_canonical_transaction
        WHERE run_id = 'e0000000-0000-4000-8000-000000000001'
    ) OR EXISTS (
        SELECT 1 FROM staging.working_dimension_candidate
        WHERE run_id = 'e0000000-0000-4000-8000-000000000001'
    ) OR EXISTS (
        SELECT 1 FROM staging.working_fact_transaction
        WHERE run_id = 'e0000000-0000-4000-8000-000000000001'
    ) OR EXISTS (
        SELECT 1 FROM staging.working_fact_finance_ledger
        WHERE run_id = 'e0000000-0000-4000-8000-000000000001'
    ) OR EXISTS (
        SELECT 1 FROM staging.working_reconciliation
        WHERE run_id = 'e0000000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'Explicit working-data cleanup left staging rows.';
    END IF;
    IF (SELECT count(*) FROM raw.source_record
        WHERE run_id = 'e0000000-0000-4000-8000-000000000001') <> 4
       OR (SELECT count(*) FROM ops.lineage_record
           WHERE run_id = 'e0000000-0000-4000-8000-000000000001') <> 2
       OR (SELECT count(*) FROM ops.committed_publication_evidence
           WHERE run_id = 'e0000000-0000-4000-8000-000000000001') <> 1 THEN
        RAISE EXCEPTION 'Working cleanup removed retained raw/audit evidence.';
    END IF;
    PERFORM pg_temp.record_pass(
        'run-scoped staging cleanup preserves raw, lineage, and publication evidence'
    );
END;
$cleanup_assertions$;

ROLLBACK;

DO $rollback_verification$
BEGIN
    IF EXISTS (
        SELECT 1 FROM ops.pipeline_run
        WHERE run_id IN (
            'e0000000-0000-4000-8000-000000000001',
            'e0000000-0000-4000-8000-000000000002'
        )
    ) OR EXISTS (
        SELECT 1 FROM ops.pipeline_watermark
        WHERE source_id = 'foundation_test'
          AND normal_watermark_type = 'normal'
    ) OR EXISTS (
        SELECT 1 FROM ops.source_file
        WHERE source_file_id = 'e0100000-0000-4000-8000-000000000001'
    ) OR EXISTS (
        SELECT 1 FROM ops.reconciliation_result
        WHERE reconciliation_id IN (
            'e0200000-0000-4000-8000-000000000001',
            'e0200000-0000-4000-8000-000000000002',
            'e0200000-0000-4000-8000-000000000003',
            'e0200000-0000-4000-8000-000000000004'
        )
    ) OR EXISTS (
        SELECT 1 FROM ops.quarantine_record
        WHERE quarantine_id = 'e0300000-0000-4000-8000-000000000001'
    ) OR EXISTS (
        SELECT 1 FROM ops.alert_record
        WHERE alert_id = 'e0400000-0000-4000-8000-000000000001'
    ) OR EXISTS (
        SELECT 1 FROM ops.lineage_record
        WHERE lineage_id IN (
            'e0500000-0000-4000-8000-000000000001',
            'e0500000-0000-4000-8000-000000000002'
        )
    ) OR EXISTS (
        SELECT 1 FROM ops.concurrency_lock
        WHERE lock_id IN (
            'e0600000-0000-4000-8000-000000000001',
            'e0600000-0000-4000-8000-000000000002'
        )
    ) OR EXISTS (
        SELECT 1 FROM ops.batch_checkpoint
        WHERE run_id = 'e0000000-0000-4000-8000-000000000001'
    ) OR EXISTS (
        SELECT 1 FROM ops.retry_attempt
        WHERE retry_id = 'e0700000-0000-4000-8000-000000000001'
    ) OR EXISTS (
        SELECT 1 FROM ops.unresolved_dimension_references
        WHERE unresolved_reference_id = 'e0800000-0000-4000-8000-000000000001'
    ) OR EXISTS (
        SELECT 1 FROM ops.publication_attempt
        WHERE attempt_id IN (
            'e0900000-0000-4000-8000-000000000001',
            'e0900000-0000-4000-8000-000000000002'
        )
    ) OR EXISTS (
        SELECT 1 FROM raw.source_record
        WHERE raw_record_id IN (
            'e1000000-0000-4000-8000-000000000001',
            'e1000000-0000-4000-8000-000000000002',
            'e1000000-0000-4000-8000-000000000003',
            'e1000000-0000-4000-8000-000000000004'
        )
    ) OR EXISTS (
        SELECT 1 FROM staging.working_source_record
        WHERE run_id IN (
            'e0000000-0000-4000-8000-000000000001',
            'e0000000-0000-4000-8000-000000000002'
        )
    ) OR EXISTS (
        SELECT 1 FROM staging.working_canonical_transaction
        WHERE canonical_transaction_id IN (
            'e1100000-0000-4000-8000-000000000001',
            'e1100000-0000-4000-8000-000000000002'
        )
    ) OR EXISTS (
        SELECT 1 FROM staging.working_dimension_candidate
        WHERE dimension_candidate_id = 'e1200000-0000-4000-8000-000000000001'
    ) OR EXISTS (
        SELECT 1 FROM staging.working_fact_transaction
        WHERE working_transaction_id IN (
            'e1300000-0000-4000-8000-000000000001',
            'e1300000-0000-4000-8000-000000000002'
        )
    ) OR EXISTS (
        SELECT 1 FROM staging.working_fact_finance_ledger
        WHERE working_ledger_id IN (
            'e1400000-0000-4000-8000-000000000001',
            'e1400000-0000-4000-8000-000000000002'
        )
    ) OR EXISTS (
        SELECT 1 FROM staging.working_reconciliation
        WHERE working_reconciliation_id IN (
            'e1500000-0000-4000-8000-000000000001',
            'e1500000-0000-4000-8000-000000000002',
            'e1500000-0000-4000-8000-000000000003'
        )
    ) OR EXISTS (
        SELECT 1 FROM ops.committed_publication_evidence
        WHERE evidence_id = 'e0a00000-0000-4000-8000-000000000001'
    ) OR EXISTS (
        SELECT 1 FROM ops.publication_failure
        WHERE failure_id = 'e0b00000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'A Warehouse foundation fixture remained after rollback.';
    END IF;
    RAISE NOTICE
        'PASS: deterministic Warehouse fixtures absent after outer transaction rollback';
END;
$rollback_verification$;

\echo 'SUMMARY: Warehouse foundation assertions completed; fixture DML rolled back.'
