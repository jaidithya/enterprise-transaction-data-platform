\set ON_ERROR_STOP on

-- Functional checks for the PostgreSQL 16 Finance source schema.
-- All fixture DML runs in one READ COMMITTED transaction and is rolled back.
-- SQLSTATEs: 23505 unique/primary key, 23503 foreign key, 23514 check,
-- 22003 numeric overflow, and P0001 for the source-maintenance trigger.

DO $$
BEGIN
    IF current_database() IS DISTINCT FROM 'finance_source' THEN
        RAISE EXCEPTION
            'Refusing Finance source tests in database %; expected finance_source.',
            current_database();
    END IF;
END;
$$;

BEGIN ISOLATION LEVEL READ COMMITTED;
SET LOCAL TIME ZONE 'UTC';
SELECT pg_advisory_xact_lock(1209915732, 1);

-- Establish pg_temp for the assertion helper; this object is rolled back too.
CREATE TEMP TABLE finance_test_bootstrap (id INTEGER) ON COMMIT DROP;

CREATE FUNCTION pg_temp.record_pass(test_name TEXT)
RETURNS VOID
LANGUAGE plpgsql
AS $function$
BEGIN
    RAISE NOTICE 'PASS: %', test_name;
END;
$function$;

CREATE FUNCTION pg_temp.expect_error(
    test_name TEXT,
    statement_text TEXT,
    expected_sqlstate TEXT,
    expected_constraint TEXT,
    expected_message_fragment TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
AS $function$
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

    IF COALESCE(actual_constraint, '') <>
       COALESCE(expected_constraint, '') THEN
        RAISE EXCEPTION
            'Test % expected constraint %, received %.',
            test_name, expected_constraint, actual_constraint;
    END IF;

    IF expected_message_fragment IS NOT NULL
       AND POSITION(expected_message_fragment IN actual_message) = 0 THEN
        RAISE EXCEPTION 'Test % expected message containing %, received %.',
            test_name, expected_message_fragment, actual_message;
    END IF;

    PERFORM pg_temp.record_pass(test_name);
END;
$function$;

DO $$
DECLARE
    fixture_ids UUID[] := ARRAY[
        '10000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000002',
        '10000000-0000-4000-8000-000000000003',
        '10000000-0000-4000-8000-000000000099',
        '20000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002',
        '20000000-0000-4000-8000-000000000003',
        '20000000-0000-4000-8000-000000000099',
        '30000000-0000-4000-8000-000000000001',
        '30000000-0000-4000-8000-000000000002',
        '30000000-0000-4000-8000-000000000003',
        '30000000-0000-4000-8000-000000000004',
        '30000000-0000-4000-8000-000000000005',
        '30000000-0000-4000-8000-000000000006',
        '30000000-0000-4000-8000-000000000007',
        '30000000-0000-4000-8000-000000000008',
        '30000000-0000-4000-8000-000000000009',
        '30000000-0000-4000-8000-000000000010',
        '30000000-0000-4000-8000-000000000011',
        '30000000-0000-4000-8000-000000000012',
        '30000000-0000-4000-8000-000000000013',
        '30000000-0000-4000-8000-000000000014',
        '30000000-0000-4000-8000-000000000015',
        '30000000-0000-4000-8000-000000000016',
        '30000000-0000-4000-8000-000000000017',
        '30000000-0000-4000-8000-000000000018',
        '30000000-0000-4000-8000-000000000019',
        '30000000-0000-4000-8000-000000000020',
        '30000000-0000-4000-8000-000000000021'
    ]::UUID[];
BEGIN
    IF EXISTS (
        SELECT 1 FROM finance.customers WHERE customer_id = ANY (fixture_ids)
    ) OR EXISTS (
        SELECT 1 FROM finance.accounts WHERE account_id = ANY (fixture_ids)
    ) OR EXISTS (
        SELECT 1 FROM finance.transactions
        WHERE transaction_id = ANY (fixture_ids)
    ) THEN
        RAISE EXCEPTION 'Deterministic Finance test fixture UUID collision.';
    END IF;

    PERFORM pg_temp.record_pass('deterministic fixture UUID collision check');
END;
$$;

DO $$
DECLARE
    prior_updated_at TIMESTAMPTZ;
    actual_updated_at TIMESTAMPTZ;
    prior_customer_updated_at TIMESTAMPTZ;
    actual_customer_updated_at TIMESTAMPTZ;
    prior_account_updated_at TIMESTAMPTZ;
    actual_account_updated_at TIMESTAMPTZ;
    actual_revision BIGINT;
BEGIN
    INSERT INTO finance.customers (customer_id, customer_segment)
    VALUES
        ('10000000-0000-4000-8000-000000000001', 'TEST_RETAIL'),
        ('10000000-0000-4000-8000-000000000002', 'TEST_BUSINESS');

    INSERT INTO finance.accounts (account_id, customer_id, account_type)
    VALUES
        ('20000000-0000-4000-8000-000000000001',
         '10000000-0000-4000-8000-000000000001', 'CHECKING'),
        ('20000000-0000-4000-8000-000000000002',
         '10000000-0000-4000-8000-000000000001', 'SAVINGS');

    PERFORM pg_temp.record_pass('valid customer and account creation');

    SELECT updated_at INTO prior_customer_updated_at
    FROM finance.customers
    WHERE customer_id = '10000000-0000-4000-8000-000000000001';
    SELECT updated_at INTO prior_account_updated_at
    FROM finance.accounts
    WHERE account_id = '20000000-0000-4000-8000-000000000001';

    UPDATE finance.customers
    SET customer_status = 'INACTIVE'
    WHERE customer_id = '10000000-0000-4000-8000-000000000001';
    SELECT updated_at INTO actual_customer_updated_at
    FROM finance.customers
    WHERE customer_id = '10000000-0000-4000-8000-000000000001';

    UPDATE finance.accounts
    SET account_type = 'CHECKING_TEST'
    WHERE account_id = '20000000-0000-4000-8000-000000000001';
    SELECT updated_at INTO actual_account_updated_at
    FROM finance.accounts
    WHERE account_id = '20000000-0000-4000-8000-000000000001';

    IF actual_customer_updated_at IS NULL
       OR actual_customer_updated_at <= prior_customer_updated_at
       OR actual_account_updated_at IS NULL
       OR actual_account_updated_at <= prior_account_updated_at THEN
        RAISE EXCEPTION 'Customer/account update trigger did not advance updated_at.';
    END IF;
    PERFORM pg_temp.record_pass('customer and account updated_at maintenance');

    INSERT INTO finance.transactions (
        transaction_id, account_id, transaction_type, amount,
        currency_code, transaction_timestamp, source_revision
    ) VALUES (
        '30000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000001',
        'DEPOSIT', 125.50, 'USD', CURRENT_TIMESTAMP - INTERVAL '1 day', 1
    );
    PERFORM pg_temp.record_pass('valid deposit');

    INSERT INTO finance.transactions (
        transaction_id, account_id, transaction_type, amount,
        currency_code, transaction_timestamp, source_revision
    ) VALUES (
        '30000000-0000-4000-8000-000000000002',
        '20000000-0000-4000-8000-000000000001',
        'WITHDRAWAL', 25.25, 'USD', CURRENT_TIMESTAMP - INTERVAL '1 day', 1
    );
    PERFORM pg_temp.record_pass('valid withdrawal');

    INSERT INTO finance.transactions (
        transaction_id, account_id, destination_account_id, transaction_type,
        amount, currency_code, transaction_timestamp, source_revision
    ) VALUES (
        '30000000-0000-4000-8000-000000000003',
        '20000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002',
        'TRANSFER', 40.00, 'USD', CURRENT_TIMESTAMP - INTERVAL '1 day', 1
    );
    PERFORM pg_temp.record_pass('valid transfer with distinct destination');

    INSERT INTO finance.transactions (
        transaction_id, account_id, transaction_type, amount,
        currency_code, transaction_timestamp, source_revision
    ) VALUES (
        '30000000-0000-4000-8000-000000000004',
        '20000000-0000-4000-8000-000000000001',
        'PAYMENT', 18.75, 'USD', CURRENT_TIMESTAMP - INTERVAL '1 day', 1
    );
    PERFORM pg_temp.record_pass('valid payment');

    INSERT INTO finance.transactions (
        transaction_id, account_id, transaction_type, amount,
        currency_code, transaction_timestamp, source_revision
    ) VALUES (
        '30000000-0000-4000-8000-000000000005',
        '20000000-0000-4000-8000-000000000001',
        'DEPOSIT', 0.00, 'USD', CURRENT_TIMESTAMP - INTERVAL '1 day', 1
    );
    IF NOT EXISTS (
        SELECT 1 FROM finance.transactions
        WHERE transaction_id = '30000000-0000-4000-8000-000000000005'
          AND amount = 0.00
    ) THEN
        RAISE EXCEPTION 'Zero-amount transaction was not persisted in the test transaction.';
    END IF;
    PERFORM pg_temp.record_pass('zero amount acceptance');

    INSERT INTO finance.transactions (
        transaction_id, account_id, transaction_type, amount,
        currency_code, transaction_timestamp, source_revision
    ) VALUES (
        '30000000-0000-4000-8000-000000000019',
        '20000000-0000-4000-8000-000000000001',
        'PAYMENT', 10.00, 'USD', CURRENT_TIMESTAMP - INTERVAL '1 day', 1
    )
    RETURNING updated_at, source_revision
    INTO actual_updated_at, actual_revision;

    IF actual_updated_at IS NULL OR actual_revision IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'Insert trigger did not initialize updated_at/source_revision.';
    END IF;
    prior_updated_at := actual_updated_at;

    UPDATE finance.transactions
    SET amount = amount + 1.00
    WHERE transaction_id = '30000000-0000-4000-8000-000000000019'
    RETURNING updated_at, source_revision
    INTO actual_updated_at, actual_revision;

    IF actual_revision IS DISTINCT FROM 2
       OR actual_updated_at IS NULL
       OR actual_updated_at <= prior_updated_at THEN
        RAISE EXCEPTION 'Business update did not increment revision and updated_at.';
    END IF;
    PERFORM pg_temp.record_pass('automatic revision increment and updated_at maintenance');

    prior_updated_at := actual_updated_at;
    UPDATE finance.transactions
    SET transaction_status = transaction_status
    WHERE transaction_id = '30000000-0000-4000-8000-000000000019'
    RETURNING updated_at, source_revision
    INTO actual_updated_at, actual_revision;
    IF actual_revision IS DISTINCT FROM 2
       OR actual_updated_at IS NULL
       OR actual_updated_at <= prior_updated_at THEN
        RAISE EXCEPTION 'No-op update must preserve revision 2 and advance updated_at.';
    END IF;
    PERFORM pg_temp.record_pass('no-op update preserves source_revision');

    UPDATE finance.transactions
    SET amount = amount + 1.00, source_revision = 900
    WHERE transaction_id = '30000000-0000-4000-8000-000000000019'
    RETURNING source_revision INTO actual_revision;
    IF actual_revision IS DISTINCT FROM 3 THEN
        RAISE EXCEPTION 'Manual revision override was not replaced by next revision.';
    END IF;
    PERFORM pg_temp.record_pass('changed payload overrides manual source_revision');

    UPDATE finance.transactions
    SET source_revision = 900
    WHERE transaction_id = '30000000-0000-4000-8000-000000000019'
    RETURNING source_revision INTO actual_revision;
    IF actual_revision IS DISTINCT FROM 3 THEN
        RAISE EXCEPTION 'No-op manual revision override changed source_revision.';
    END IF;
    PERFORM pg_temp.record_pass('no-op manual source_revision override is ignored');
END;
$$;

SELECT pg_temp.expect_error(
    'duplicate customer primary key',
    $sql$ INSERT INTO finance.customers (customer_id, customer_segment)
         VALUES ('10000000-0000-4000-8000-000000000001', 'DUPLICATE') $sql$,
    '23505', 'pk_finance_customers_customer_id'
);

SELECT pg_temp.expect_error(
    'invalid customer foreign key',
    $sql$ INSERT INTO finance.accounts (account_id, customer_id, account_type)
         VALUES ('20000000-0000-4000-8000-000000000003',
                 '10000000-0000-4000-8000-000000000099', 'CHECKING') $sql$,
    '23503', 'fk_finance_accounts_customer_id'
);

SELECT pg_temp.expect_error(
    'invalid source account foreign key',
    $sql$ INSERT INTO finance.transactions (
             transaction_id, account_id, transaction_type, amount,
             currency_code, transaction_timestamp, source_revision
         ) VALUES (
             '30000000-0000-4000-8000-000000000012',
             '20000000-0000-4000-8000-000000000099',
             'DEPOSIT', 1.00, 'USD', CURRENT_TIMESTAMP, 1
         ) $sql$,
    '23503', 'fk_finance_transactions_account_id'
);

SELECT pg_temp.expect_error(
    'invalid transfer destination foreign key',
    $sql$ INSERT INTO finance.transactions (
             transaction_id, account_id, destination_account_id,
             transaction_type, amount, currency_code,
             transaction_timestamp, source_revision
         ) VALUES (
             '30000000-0000-4000-8000-000000000013',
             '20000000-0000-4000-8000-000000000001',
             '20000000-0000-4000-8000-000000000099',
             'TRANSFER', 1.00, 'USD', CURRENT_TIMESTAMP, 1
         ) $sql$,
    '23503', 'fk_finance_transactions_destination_account_id'
);

SELECT pg_temp.expect_error(
    'negative amount',
    $sql$ INSERT INTO finance.transactions (
             transaction_id, account_id, transaction_type, amount,
             currency_code, transaction_timestamp, source_revision
         ) VALUES (
             '30000000-0000-4000-8000-000000000006',
             '20000000-0000-4000-8000-000000000001',
             'WITHDRAWAL', -1.00, 'USD', CURRENT_TIMESTAMP, 1
         ) $sql$,
    '23514', 'ck_finance_transactions_amount'
);

SELECT pg_temp.expect_error(
    'NaN amount',
    $sql$ INSERT INTO finance.transactions (
             transaction_id, account_id, transaction_type, amount,
             currency_code, transaction_timestamp, source_revision
         ) VALUES (
             '30000000-0000-4000-8000-000000000007',
             '20000000-0000-4000-8000-000000000001',
             'DEPOSIT', 'NaN'::NUMERIC, 'USD', CURRENT_TIMESTAMP, 1
         ) $sql$,
    '23514', 'ck_finance_transactions_amount'
);

SELECT pg_temp.expect_error(
    'positive Infinity amount exceeds NUMERIC precision',
    $sql$ INSERT INTO finance.transactions (
             transaction_id, account_id, transaction_type, amount,
             currency_code, transaction_timestamp, source_revision
         ) VALUES (
             '30000000-0000-4000-8000-000000000008',
             '20000000-0000-4000-8000-000000000001',
             'DEPOSIT', 'Infinity'::NUMERIC, 'USD', CURRENT_TIMESTAMP, 1
         ) $sql$,
    '22003', NULL
);

SELECT pg_temp.expect_error(
    'negative Infinity amount exceeds NUMERIC precision',
    $sql$ INSERT INTO finance.transactions (
             transaction_id, account_id, transaction_type, amount,
             currency_code, transaction_timestamp, source_revision
         ) VALUES (
             '30000000-0000-4000-8000-000000000009',
             '20000000-0000-4000-8000-000000000001',
             'WITHDRAWAL', '-Infinity'::NUMERIC, 'USD', CURRENT_TIMESTAMP, 1
         ) $sql$,
    '22003', NULL
);

SELECT pg_temp.expect_error(
    'invalid currency format',
    $sql$ INSERT INTO finance.transactions (
             transaction_id, account_id, transaction_type, amount,
             currency_code, transaction_timestamp, source_revision
         ) VALUES (
             '30000000-0000-4000-8000-000000000010',
             '20000000-0000-4000-8000-000000000001',
             'DEPOSIT', 1.00, 'US1', CURRENT_TIMESTAMP, 1
         ) $sql$,
    '23514', 'ck_finance_transactions_currency_code'
);

SELECT pg_temp.expect_error(
    'invalid transaction type',
    $sql$ INSERT INTO finance.transactions (
             transaction_id, account_id, transaction_type, amount,
             currency_code, transaction_timestamp, source_revision
         ) VALUES (
             '30000000-0000-4000-8000-000000000011',
             '20000000-0000-4000-8000-000000000001',
             'REFUND', 1.00, 'USD', CURRENT_TIMESTAMP, 1
         ) $sql$,
    '23514', 'ck_finance_transactions_transaction_type'
);

SELECT pg_temp.expect_error(
    'transfer requires destination account',
    $sql$ INSERT INTO finance.transactions (
             transaction_id, account_id, transaction_type, amount,
             currency_code, transaction_timestamp, source_revision
         ) VALUES (
             '30000000-0000-4000-8000-000000000014',
             '20000000-0000-4000-8000-000000000001',
             'TRANSFER', 1.00, 'USD', CURRENT_TIMESTAMP, 1
         ) $sql$,
    '23514', 'ck_finance_transactions_transfer_accounts'
);

SELECT pg_temp.expect_error(
    'transfer cannot target its source account',
    $sql$ INSERT INTO finance.transactions (
             transaction_id, account_id, destination_account_id,
             transaction_type, amount, currency_code,
             transaction_timestamp, source_revision
         ) VALUES (
             '30000000-0000-4000-8000-000000000015',
             '20000000-0000-4000-8000-000000000001',
             '20000000-0000-4000-8000-000000000001',
             'TRANSFER', 1.00, 'USD', CURRENT_TIMESTAMP, 1
         ) $sql$,
    '23514', 'ck_finance_transactions_transfer_accounts'
);

SELECT pg_temp.expect_error(
    'non-transfer cannot specify destination account',
    $sql$ INSERT INTO finance.transactions (
             transaction_id, account_id, destination_account_id,
             transaction_type, amount, currency_code,
             transaction_timestamp, source_revision
         ) VALUES (
             '30000000-0000-4000-8000-000000000016',
             '20000000-0000-4000-8000-000000000001',
             '20000000-0000-4000-8000-000000000002',
             'DEPOSIT', 1.00, 'USD', CURRENT_TIMESTAMP, 1
         ) $sql$,
    '23514', 'ck_finance_transactions_transfer_accounts'
);

SELECT pg_temp.expect_error(
    'zero source revision rejected by maintenance trigger',
    $sql$ INSERT INTO finance.transactions (
             transaction_id, account_id, transaction_type, amount,
             currency_code, transaction_timestamp, source_revision
         ) VALUES (
             '30000000-0000-4000-8000-000000000017',
             '20000000-0000-4000-8000-000000000001',
             'DEPOSIT', 1.00, 'USD', CURRENT_TIMESTAMP, 0
         ) $sql$,
    'P0001', NULL, 'Source revision must be greater than zero.'
);

SELECT pg_temp.expect_error(
    'negative source revision rejected by maintenance trigger',
    $sql$ INSERT INTO finance.transactions (
             transaction_id, account_id, transaction_type, amount,
             currency_code, transaction_timestamp, source_revision
         ) VALUES (
             '30000000-0000-4000-8000-000000000018',
             '20000000-0000-4000-8000-000000000001',
             'DEPOSIT', 1.00, 'USD', CURRENT_TIMESTAMP, -1
         ) $sql$,
    'P0001', NULL, 'Source revision must be greater than zero.'
);

SELECT pg_temp.expect_error(
    'customer_id is immutable',
    $sql$ UPDATE finance.customers
         SET customer_id = '10000000-0000-4000-8000-000000000003',
             customer_status = 'INACTIVE'
         WHERE customer_id = '10000000-0000-4000-8000-000000000001' $sql$,
    'P0001', NULL, 'customer_id is immutable.'
);

SELECT pg_temp.expect_error(
    'account_id is immutable',
    $sql$ UPDATE finance.accounts
         SET account_id = '20000000-0000-4000-8000-000000000003',
             account_type = 'MONEY_MARKET'
         WHERE account_id = '20000000-0000-4000-8000-000000000001' $sql$,
    'P0001', NULL, 'account_id and customer_id are immutable.'
);

SELECT pg_temp.expect_error(
    'account customer_id is immutable',
    $sql$ UPDATE finance.accounts
         SET customer_id = '10000000-0000-4000-8000-000000000002',
             account_type = 'MONEY_MARKET'
         WHERE account_id = '20000000-0000-4000-8000-000000000001' $sql$,
    'P0001', NULL, 'account_id and customer_id are immutable.'
);

SELECT pg_temp.expect_error(
    'transaction_id is immutable',
    $sql$ UPDATE finance.transactions
         SET transaction_id = '30000000-0000-4000-8000-000000000021',
             amount = amount + 1.00
         WHERE transaction_id = '30000000-0000-4000-8000-000000000019' $sql$,
    'P0001', NULL, 'transaction_id and source_system are immutable.'
);

SELECT pg_temp.expect_error(
    'source_system is immutable',
    $sql$ UPDATE finance.transactions
         SET source_system = 'OTHER_SOURCE', amount = amount + 1.00
         WHERE transaction_id = '30000000-0000-4000-8000-000000000019' $sql$,
    'P0001', NULL, 'transaction_id and source_system are immutable.'
);

DO $$
DECLARE
    actual_message TEXT;
BEGIN
    BEGIN
        INSERT INTO finance.transactions (
            transaction_id, account_id, transaction_type, amount,
            currency_code, transaction_timestamp, source_revision
        ) VALUES (
            '30000000-0000-4000-8000-000000000020',
            '20000000-0000-4000-8000-000000000001',
            'PAYMENT', 2.00, 'USD', CURRENT_TIMESTAMP, 1
        );
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'expected rollback sentinel';
    EXCEPTION WHEN SQLSTATE 'P0001' THEN
        GET STACKED DIAGNOSTICS actual_message = MESSAGE_TEXT;
        IF actual_message <> 'expected rollback sentinel' THEN
            RAISE;
        END IF;
    END;

    IF EXISTS (
        SELECT 1 FROM finance.transactions
        WHERE transaction_id = '30000000-0000-4000-8000-000000000020'
    ) THEN
        RAISE EXCEPTION 'Nested rollback did not remove its sentinel transaction.';
    END IF;
    PERFORM pg_temp.record_pass('nested rollback removes sentinel fixture');
END;
$$;

ROLLBACK;

DO $$
DECLARE
    fixture_ids UUID[] := ARRAY[
        '10000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000002',
        '10000000-0000-4000-8000-000000000003',
        '10000000-0000-4000-8000-000000000099',
        '20000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002',
        '20000000-0000-4000-8000-000000000003',
        '20000000-0000-4000-8000-000000000099',
        '30000000-0000-4000-8000-000000000001',
        '30000000-0000-4000-8000-000000000002',
        '30000000-0000-4000-8000-000000000003',
        '30000000-0000-4000-8000-000000000004',
        '30000000-0000-4000-8000-000000000005',
        '30000000-0000-4000-8000-000000000006',
        '30000000-0000-4000-8000-000000000007',
        '30000000-0000-4000-8000-000000000008',
        '30000000-0000-4000-8000-000000000009',
        '30000000-0000-4000-8000-000000000010',
        '30000000-0000-4000-8000-000000000011',
        '30000000-0000-4000-8000-000000000012',
        '30000000-0000-4000-8000-000000000013',
        '30000000-0000-4000-8000-000000000014',
        '30000000-0000-4000-8000-000000000015',
        '30000000-0000-4000-8000-000000000016',
        '30000000-0000-4000-8000-000000000017',
        '30000000-0000-4000-8000-000000000018',
        '30000000-0000-4000-8000-000000000019',
        '30000000-0000-4000-8000-000000000020',
        '30000000-0000-4000-8000-000000000021'
    ]::UUID[];
BEGIN
    IF EXISTS (
        SELECT 1 FROM finance.customers WHERE customer_id = ANY (fixture_ids)
    ) OR EXISTS (
        SELECT 1 FROM finance.accounts WHERE account_id = ANY (fixture_ids)
    ) OR EXISTS (
        SELECT 1 FROM finance.transactions
        WHERE transaction_id = ANY (fixture_ids)
    ) THEN
        RAISE EXCEPTION 'Finance test fixture remained after transaction rollback.';
    END IF;

    RAISE NOTICE 'PASS: all deterministic fixtures removed by outer rollback';
END;
$$;

\echo 'SUMMARY: 34 Finance source integration checks passed; all fixture DML rolled back.'
