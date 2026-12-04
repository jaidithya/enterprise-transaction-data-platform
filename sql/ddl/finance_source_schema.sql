\set ON_ERROR_STOP on

-- Finance source database initialization
-- Target: finance_source / finance
-- Fresh setup creates objects; existing matching setup validates; incompatible setup fails.

BEGIN;
SET LOCAL TIME ZONE 'UTC';

DO $$
BEGIN
    IF current_database() <> 'finance_source' THEN
        RAISE EXCEPTION 'Refusing initialization in database %; expected finance_source.',
            current_database();
    END IF;
END;
$$;

CREATE SCHEMA IF NOT EXISTS finance;

CREATE TEMP TABLE finance_init_state (
    table_name TEXT PRIMARY KEY,
    existed_before BOOLEAN NOT NULL
) ON COMMIT DROP;

INSERT INTO finance_init_state
VALUES
    ('customers', to_regclass('finance.customers') IS NOT NULL),
    ('accounts', to_regclass('finance.accounts') IS NOT NULL),
    ('transactions', to_regclass('finance.transactions') IS NOT NULL);

CREATE TABLE IF NOT EXISTS finance.customers (
    customer_id UUID NOT NULL,
    customer_status VARCHAR(30) NOT NULL DEFAULT 'ACTIVE',
    customer_segment VARCHAR(50) NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMPTZ NOT NULL,
    CONSTRAINT pk_finance_customers_customer_id PRIMARY KEY (customer_id),
    CONSTRAINT ck_finance_customers_customer_status
        CHECK (BTRIM(customer_status) <> ''),
    CONSTRAINT ck_finance_customers_customer_segment_not_blank
        CHECK (BTRIM(customer_segment) <> '')
);

CREATE TABLE IF NOT EXISTS finance.accounts (
    account_id UUID NOT NULL,
    customer_id UUID NOT NULL,
    account_type VARCHAR(50) NOT NULL,
    account_status VARCHAR(30) NOT NULL DEFAULT 'ACTIVE',
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMPTZ NOT NULL,
    CONSTRAINT pk_finance_accounts_account_id PRIMARY KEY (account_id),
    CONSTRAINT fk_finance_accounts_customer_id
        FOREIGN KEY (customer_id) REFERENCES finance.customers(customer_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT ck_finance_accounts_account_type
        CHECK (BTRIM(account_type) <> ''),
    CONSTRAINT ck_finance_accounts_account_status
        CHECK (BTRIM(account_status) <> '')
);

CREATE TABLE IF NOT EXISTS finance.transactions (
    transaction_id UUID NOT NULL,
    source_system VARCHAR(50) NOT NULL DEFAULT 'FINANCE_SOURCE',
    account_id UUID NOT NULL,
    destination_account_id UUID,
    transaction_type VARCHAR(30) NOT NULL,
    amount NUMERIC(38,2) NOT NULL,
    currency_code CHAR(3) NOT NULL,
    transaction_status VARCHAR(30) NOT NULL DEFAULT 'COMPLETED',
    transaction_timestamp TIMESTAMPTZ NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL,
    source_revision BIGINT NOT NULL,
    CONSTRAINT pk_finance_transactions_transaction_id PRIMARY KEY (transaction_id),
    CONSTRAINT uq_finance_transactions_source_system_transaction_id
        UNIQUE (source_system, transaction_id),
    CONSTRAINT fk_finance_transactions_account_id
        FOREIGN KEY (account_id) REFERENCES finance.accounts(account_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT fk_finance_transactions_destination_account_id
        FOREIGN KEY (destination_account_id) REFERENCES finance.accounts(account_id)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    CONSTRAINT ck_finance_transactions_transaction_type
        CHECK (transaction_type IN ('DEPOSIT', 'WITHDRAWAL', 'TRANSFER', 'PAYMENT')),
    CONSTRAINT ck_finance_transactions_amount
        CHECK (amount >= 0 AND amount::text NOT IN ('NaN', 'Infinity', '-Infinity')),
    CONSTRAINT ck_finance_transactions_currency_code
        CHECK (currency_code ~ '^[A-Z]{3}$'),
    CONSTRAINT ck_finance_transactions_status
        CHECK (BTRIM(transaction_status) <> ''),
    CONSTRAINT ck_finance_transactions_source_revision
        CHECK (source_revision > 0),
    CONSTRAINT ck_finance_transactions_transfer_accounts
        CHECK (
            (transaction_type = 'TRANSFER'
             AND destination_account_id IS NOT NULL
             AND destination_account_id <> account_id)
            OR
            (transaction_type <> 'TRANSFER'
             AND destination_account_id IS NULL)
        )
);

-- Create maintenance functions only when the associated table is fresh.
-- Existing functions are source-validated and are never replaced.
DO $$
DECLARE
    fn_oid OID;
    fn_source TEXT;
    table_existing BOOLEAN;
BEGIN
    SELECT p.oid, p.prosrc INTO fn_oid, fn_source
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'finance'
      AND p.proname = 'maintain_customer_updated_at';

    IF fn_oid IS NULL THEN
        SELECT existed_before INTO table_existing
        FROM finance_init_state WHERE table_name = 'customers';
        IF table_existing THEN
            RAISE EXCEPTION 'Schema drift: maintain_customer_updated_at is missing.';
        END IF;
        EXECUTE $sql$
            CREATE FUNCTION finance.maintain_customer_updated_at()
            RETURNS trigger LANGUAGE plpgsql AS $body$
            BEGIN
                IF TG_OP = 'INSERT' THEN
                    NEW.updated_at := GREATEST(CURRENT_TIMESTAMP, NEW.created_at);
                ELSE
                    IF NEW.customer_id IS DISTINCT FROM OLD.customer_id THEN
                        RAISE EXCEPTION 'customer_id is immutable.';
                    END IF;
                    NEW.updated_at := GREATEST(CURRENT_TIMESTAMP, OLD.updated_at + INTERVAL '1 microsecond');
                END IF;
                RETURN NEW;
            END;
            $body$
        $sql$;
    ELSE
        IF pg_get_function_identity_arguments(fn_oid) <> '' THEN
            RAISE EXCEPTION 'Schema drift: customer update function signature is incompatible.';
        END IF;
        IF btrim(regexp_replace(fn_source, '[[:space:]]+', ' ', 'g')) <>
           btrim('BEGIN IF TG_OP = ''INSERT'' THEN NEW.updated_at := GREATEST(CURRENT_TIMESTAMP, NEW.created_at); ELSE IF NEW.customer_id IS DISTINCT FROM OLD.customer_id THEN RAISE EXCEPTION ''customer_id is immutable.''; END IF; NEW.updated_at := GREATEST(CURRENT_TIMESTAMP, OLD.updated_at + INTERVAL ''1 microsecond''); END IF; RETURN NEW; END;') THEN
            RAISE EXCEPTION 'Schema drift: customer update function definition is incompatible.';
        END IF;
    END IF;

    SELECT p.oid, p.prosrc INTO fn_oid, fn_source
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'finance'
      AND p.proname = 'maintain_account_updated_at';

    IF fn_oid IS NULL THEN
        SELECT existed_before INTO table_existing
        FROM finance_init_state WHERE table_name = 'accounts';
        IF table_existing THEN
            RAISE EXCEPTION 'Schema drift: maintain_account_updated_at is missing.';
        END IF;
        EXECUTE $sql$
            CREATE FUNCTION finance.maintain_account_updated_at()
            RETURNS trigger LANGUAGE plpgsql AS $body$
            BEGIN
                IF TG_OP = 'INSERT' THEN
                    NEW.updated_at := GREATEST(CURRENT_TIMESTAMP, NEW.created_at);
                ELSE
                    IF NEW.account_id IS DISTINCT FROM OLD.account_id
                       OR NEW.customer_id IS DISTINCT FROM OLD.customer_id THEN
                        RAISE EXCEPTION 'account_id and customer_id are immutable.';
                    END IF;
                    NEW.updated_at := GREATEST(CURRENT_TIMESTAMP, OLD.updated_at + INTERVAL '1 microsecond');
                END IF;
                RETURN NEW;
            END;
            $body$
        $sql$;
    ELSE
        IF pg_get_function_identity_arguments(fn_oid) <> '' THEN
            RAISE EXCEPTION 'Schema drift: account update function signature is incompatible.';
        END IF;
        IF btrim(regexp_replace(fn_source, '[[:space:]]+', ' ', 'g')) <>
           btrim('BEGIN IF TG_OP = ''INSERT'' THEN NEW.updated_at := GREATEST(CURRENT_TIMESTAMP, NEW.created_at); ELSE IF NEW.account_id IS DISTINCT FROM OLD.account_id OR NEW.customer_id IS DISTINCT FROM OLD.customer_id THEN RAISE EXCEPTION ''account_id and customer_id are immutable.''; END IF; NEW.updated_at := GREATEST(CURRENT_TIMESTAMP, OLD.updated_at + INTERVAL ''1 microsecond''); END IF; RETURN NEW; END;') THEN
            RAISE EXCEPTION 'Schema drift: account update function definition is incompatible.';
        END IF;
    END IF;

    SELECT p.oid, p.prosrc INTO fn_oid, fn_source
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'finance'
      AND p.proname = 'maintain_transaction_revision';

    IF fn_oid IS NULL THEN
        SELECT existed_before INTO table_existing
        FROM finance_init_state WHERE table_name = 'transactions';
        IF table_existing THEN
            RAISE EXCEPTION 'Schema drift: maintain_transaction_revision is missing.';
        END IF;
        EXECUTE $sql$
            CREATE FUNCTION finance.maintain_transaction_revision()
            RETURNS trigger LANGUAGE plpgsql AS $body$
            BEGIN
                IF TG_OP = 'INSERT' THEN
                    IF NEW.source_revision <= 0 THEN
                        RAISE EXCEPTION 'Source revision must be greater than zero.';
                    END IF;
                    NEW.updated_at := GREATEST(CURRENT_TIMESTAMP, NEW.transaction_timestamp);
                    RETURN NEW;
                END IF;
                IF NEW.transaction_id IS DISTINCT FROM OLD.transaction_id
                   OR NEW.source_system IS DISTINCT FROM OLD.source_system THEN
                    RAISE EXCEPTION 'transaction_id and source_system are immutable.';
                END IF;
                IF NEW.account_id IS DISTINCT FROM OLD.account_id
                   OR NEW.destination_account_id IS DISTINCT FROM OLD.destination_account_id
                   OR NEW.transaction_type IS DISTINCT FROM OLD.transaction_type
                   OR NEW.amount IS DISTINCT FROM OLD.amount
                   OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
                   OR NEW.transaction_status IS DISTINCT FROM OLD.transaction_status
                   OR NEW.transaction_timestamp IS DISTINCT FROM OLD.transaction_timestamp THEN
                    NEW.source_revision := OLD.source_revision + 1;
                ELSE
                    NEW.source_revision := OLD.source_revision;
                END IF;
                NEW.updated_at := GREATEST(CURRENT_TIMESTAMP, OLD.updated_at + INTERVAL '1 microsecond');
                RETURN NEW;
            END;
            $body$
        $sql$;
    ELSE
        IF pg_get_function_identity_arguments(fn_oid) <> '' THEN
            RAISE EXCEPTION 'Schema drift: transaction revision function signature is incompatible.';
        END IF;
        IF btrim(regexp_replace(fn_source, '[[:space:]]+', ' ', 'g')) <>
           btrim('BEGIN IF TG_OP = ''INSERT'' THEN IF NEW.source_revision <= 0 THEN RAISE EXCEPTION ''Source revision must be greater than zero.''; END IF; NEW.updated_at := GREATEST(CURRENT_TIMESTAMP, NEW.transaction_timestamp); RETURN NEW; END IF; IF NEW.transaction_id IS DISTINCT FROM OLD.transaction_id OR NEW.source_system IS DISTINCT FROM OLD.source_system THEN RAISE EXCEPTION ''transaction_id and source_system are immutable.''; END IF; IF NEW.account_id IS DISTINCT FROM OLD.account_id OR NEW.destination_account_id IS DISTINCT FROM OLD.destination_account_id OR NEW.transaction_type IS DISTINCT FROM OLD.transaction_type OR NEW.amount IS DISTINCT FROM OLD.amount OR NEW.currency_code IS DISTINCT FROM OLD.currency_code OR NEW.transaction_status IS DISTINCT FROM OLD.transaction_status OR NEW.transaction_timestamp IS DISTINCT FROM OLD.transaction_timestamp THEN NEW.source_revision := OLD.source_revision + 1; ELSE NEW.source_revision := OLD.source_revision; END IF; NEW.updated_at := GREATEST(CURRENT_TIMESTAMP, OLD.updated_at + INTERVAL ''1 microsecond''); RETURN NEW; END;') THEN
            RAISE EXCEPTION 'Schema drift: transaction revision function definition is incompatible.';
        END IF;
    END IF;
END;
$$;

-- Triggers are created only for fresh tables and validated for existing tables.
DO $$
DECLARE
    rec RECORD;
BEGIN
    FOR rec IN
        SELECT *
        FROM (
            VALUES
                ('customers', 'tr_finance_customers_updated_at', 'maintain_customer_updated_at'),
                ('accounts', 'tr_finance_accounts_updated_at', 'maintain_account_updated_at'),
                ('transactions', 'tr_finance_transactions_revision', 'maintain_transaction_revision')
        ) AS expected(table_name, trigger_name, function_name)
    LOOP
        IF EXISTS (
            SELECT 1 FROM pg_trigger t
            WHERE t.tgrelid = ('finance.' || rec.table_name)::regclass
              AND t.tgname = rec.trigger_name
              AND NOT t.tgisinternal
        ) THEN
            IF NOT EXISTS (
                SELECT 1
                FROM pg_trigger t
                JOIN pg_proc p ON p.oid = t.tgfoid
                JOIN pg_namespace n ON n.oid = p.pronamespace
                WHERE t.tgrelid = ('finance.' || rec.table_name)::regclass
                  AND t.tgname = rec.trigger_name
                  AND NOT t.tgisinternal
                  AND t.tgconstraint = 0
                  AND t.tgenabled = 'O'
                  AND t.tgtype = 23
                  AND octet_length(t.tgargs) = 0
                  AND n.nspname = 'finance'
                  AND p.proname = rec.function_name
            ) THEN
                RAISE EXCEPTION 'Schema drift: trigger %.% is incompatible.',
                    rec.table_name, rec.trigger_name;
            END IF;
        ELSE
            IF EXISTS (
                SELECT 1 FROM finance_init_state s
                WHERE s.table_name = rec.table_name
                  AND s.existed_before
            ) THEN
                RAISE EXCEPTION 'Schema drift: required trigger %.% is missing.',
                    rec.table_name, rec.trigger_name;
            END IF;
            EXECUTE format(
                'CREATE TRIGGER %I BEFORE INSERT OR UPDATE ON finance.%I '
                'FOR EACH ROW EXECUTE FUNCTION finance.%I()',
                rec.trigger_name, rec.table_name, rec.function_name
            );
        END IF;
    END LOOP;
END;
$$;

CREATE TEMP TABLE finance_expected_indexes (
    table_name TEXT NOT NULL,
    index_name TEXT NOT NULL,
    index_columns TEXT[] NOT NULL,
    is_unique BOOLEAN NOT NULL,
    PRIMARY KEY (table_name, index_name)
) ON COMMIT DROP;

INSERT INTO finance_expected_indexes
VALUES
    ('customers', 'ix_finance_customers_updated_at_customer_id',
     ARRAY['updated_at', 'customer_id'], FALSE),
    ('accounts', 'ix_finance_accounts_updated_at_account_id',
     ARRAY['updated_at', 'account_id'], FALSE),
    ('accounts', 'ix_finance_accounts_customer_updated_at',
     ARRAY['customer_id', 'updated_at'], FALSE),
    ('transactions', 'ix_finance_transactions_updated_at_transaction_id',
     ARRAY['updated_at', 'transaction_id'], FALSE),
    ('transactions', 'ix_finance_transactions_account_updated_at',
     ARRAY['account_id', 'updated_at'], FALSE),
    ('transactions', 'ix_finance_transactions_destination_updated_at',
     ARRAY['destination_account_id', 'updated_at'], FALSE),
    ('transactions', 'ix_finance_transactions_source_revision',
     ARRAY['source_revision'], FALSE);

DO $$
DECLARE
    rec RECORD;
BEGIN
    FOR rec IN SELECT * FROM finance_expected_indexes
    LOOP
        IF NOT EXISTS (
            SELECT 1 FROM finance_init_state s
            WHERE s.table_name = rec.table_name
              AND s.existed_before
        ) THEN
            EXECUTE format(
                'CREATE INDEX IF NOT EXISTS %I ON finance.%I (%s)',
                rec.index_name,
                rec.table_name,
                (
                    SELECT string_agg(format('%I ASC', column_name), ', ')
                    FROM unnest(rec.index_columns) AS column_name
                )
            );
        END IF;
    END LOOP;
END;
$$;

DO $$
DECLARE
    rec RECORD;
    actual_columns TEXT[];
    actual_unique BOOLEAN;
    actual_valid BOOLEAN;
    actual_ready BOOLEAN;
    actual_live BOOLEAN;
    actual_pred TEXT;
BEGIN
    FOR rec IN SELECT * FROM finance_expected_indexes
    LOOP
        SELECT
            ARRAY(
                SELECT a.attname
                FROM unnest(i.indkey) WITH ORDINALITY AS k(attnum, ordinality)
                JOIN pg_attribute a
                  ON a.attrelid = i.indrelid
                 AND a.attnum = k.attnum
                ORDER BY k.ordinality
            ),
            i.indisunique,
            i.indisvalid,
            i.indisready,
            i.indislive,
            pg_get_expr(i.indpred, i.indrelid)
        INTO actual_columns, actual_unique, actual_valid,
             actual_ready, actual_live, actual_pred
        FROM pg_class ic
        JOIN pg_namespace n ON n.oid = ic.relnamespace
        JOIN pg_index i ON i.indexrelid = ic.oid
        JOIN pg_class tc ON tc.oid = i.indrelid
        JOIN pg_namespace tn ON tn.oid = tc.relnamespace
        WHERE n.nspname = 'finance'
          AND ic.relname = rec.index_name
          AND ic.relkind = 'i'
          AND tn.nspname = 'finance';

        IF actual_columns IS NULL THEN
            RAISE EXCEPTION 'Schema drift: required index % is missing.', rec.index_name;
        END IF;
        IF actual_columns <> rec.index_columns
           OR actual_unique IS DISTINCT FROM rec.is_unique
           OR NOT actual_valid
           OR NOT actual_ready
           OR NOT actual_live
           OR actual_pred IS NOT NULL THEN
            RAISE EXCEPTION 'Schema drift: index % is incompatible.', rec.index_name;
        END IF;
        IF NOT EXISTS (
            SELECT 1
            FROM pg_index i
            JOIN pg_class ic ON ic.oid = i.indexrelid
            JOIN pg_class tc ON tc.oid = i.indrelid
            JOIN pg_namespace tn ON tn.oid = tc.relnamespace
            WHERE ic.relname = rec.index_name
              AND tn.nspname = 'finance'
              AND tc.relname = rec.table_name
        ) THEN
            RAISE EXCEPTION 'Schema drift: index % has the wrong table owner.', rec.index_name;
        END IF;
    END LOOP;
END;
$$;

DO $$
DECLARE
    mismatch TEXT;
BEGIN
    WITH expected(table_name, column_name, udt_name, data_type,
                   char_length, numeric_precision, numeric_scale, is_nullable) AS (
        VALUES
            ('customers', 'customer_id', 'uuid', 'uuid', NULL, NULL, NULL, 'NO'),
            ('customers', 'customer_status', 'varchar', 'character varying', 30, NULL, NULL, 'NO'),
            ('customers', 'customer_segment', 'varchar', 'character varying', 50, NULL, NULL, 'NO'),
            ('customers', 'created_at', 'timestamptz', 'timestamp with time zone', NULL, NULL, NULL, 'NO'),
            ('customers', 'updated_at', 'timestamptz', 'timestamp with time zone', NULL, NULL, NULL, 'NO'),
            ('accounts', 'account_id', 'uuid', 'uuid', NULL, NULL, NULL, 'NO'),
            ('accounts', 'customer_id', 'uuid', 'uuid', NULL, NULL, NULL, 'NO'),
            ('accounts', 'account_type', 'varchar', 'character varying', 50, NULL, NULL, 'NO'),
            ('accounts', 'account_status', 'varchar', 'character varying', 30, NULL, NULL, 'NO'),
            ('accounts', 'created_at', 'timestamptz', 'timestamp with time zone', NULL, NULL, NULL, 'NO'),
            ('accounts', 'updated_at', 'timestamptz', 'timestamp with time zone', NULL, NULL, NULL, 'NO'),
            ('transactions', 'transaction_id', 'uuid', 'uuid', NULL, NULL, NULL, 'NO'),
            ('transactions', 'source_system', 'varchar', 'character varying', 50, NULL, NULL, 'NO'),
            ('transactions', 'account_id', 'uuid', 'uuid', NULL, NULL, NULL, 'NO'),
            ('transactions', 'destination_account_id', 'uuid', 'uuid', NULL, NULL, NULL, 'YES'),
            ('transactions', 'transaction_type', 'varchar', 'character varying', 30, NULL, NULL, 'NO'),
            ('transactions', 'amount', 'numeric', 'numeric', NULL, 38, 2, 'NO'),
            ('transactions', 'currency_code', 'bpchar', 'character', 3, NULL, NULL, 'NO'),
            ('transactions', 'transaction_status', 'varchar', 'character varying', 30, NULL, NULL, 'NO'),
            ('transactions', 'transaction_timestamp', 'timestamptz', 'timestamp with time zone', NULL, NULL, NULL, 'NO'),
            ('transactions', 'updated_at', 'timestamptz', 'timestamp with time zone', NULL, NULL, NULL, 'NO'),
            ('transactions', 'source_revision', 'int8', 'bigint', NULL, 64, 0, 'NO')
    ),
    actual AS (
        SELECT c.table_name, c.column_name, c.udt_name, c.data_type,
               c.character_maximum_length AS char_length, c.numeric_precision,
               c.numeric_scale, c.is_nullable
        FROM information_schema.columns c
        WHERE c.table_schema = 'finance'
          AND c.table_name IN ('customers', 'accounts', 'transactions')
    )
    SELECT string_agg(table_name || '.' || column_name, ', ')
    INTO mismatch
    FROM (
        SELECT table_name, column_name
        FROM (
            SELECT table_name, column_name, udt_name, data_type,
                   char_length, numeric_precision, numeric_scale, is_nullable
            FROM expected
            EXCEPT
            SELECT table_name, column_name, udt_name, data_type,
                   char_length, numeric_precision, numeric_scale, is_nullable
            FROM actual
        ) missing
        UNION ALL
        SELECT table_name, column_name
        FROM (
            SELECT table_name, column_name, udt_name, data_type,
                   char_length, numeric_precision, numeric_scale, is_nullable
            FROM actual
            EXCEPT
            SELECT table_name, column_name, udt_name, data_type,
                   char_length, numeric_precision, numeric_scale, is_nullable
            FROM expected
        ) extra
    ) differences;

    IF mismatch IS NOT NULL THEN
        RAISE EXCEPTION 'Schema drift: column inventory/type mismatch: %', mismatch;
    END IF;
END;
$$;

DO $$
DECLARE
    mismatch TEXT;
BEGIN
    WITH expected(table_name, column_name, column_default) AS (
        VALUES
            ('customers', 'customer_status', '''ACTIVE''::character varying'),
            ('customers', 'created_at', 'CURRENT_TIMESTAMP'),
            ('accounts', 'account_status', '''ACTIVE''::character varying'),
            ('accounts', 'created_at', 'CURRENT_TIMESTAMP'),
            ('transactions', 'source_system', '''FINANCE_SOURCE''::character varying'),
            ('transactions', 'transaction_status', '''COMPLETED''::character varying')
    ),
    actual AS (
        SELECT c.table_name, c.column_name,
               pg_get_expr(d.adbin, d.adrelid) AS column_default
        FROM information_schema.columns c
        JOIN pg_attribute a
          ON a.attrelid = (
              CASE c.table_name
                  WHEN 'customers' THEN 'finance.customers'::regclass
                  WHEN 'accounts' THEN 'finance.accounts'::regclass
                  WHEN 'transactions' THEN 'finance.transactions'::regclass
              END
          )
         AND a.attname = c.column_name
        JOIN pg_attrdef d
          ON d.adrelid = a.attrelid
         AND d.adnum = a.attnum
        WHERE c.table_schema = 'finance'
          AND (c.table_name, c.column_name) IN (
              SELECT table_name, column_name FROM expected
          )
    )
    SELECT string_agg(table_name || '.' || column_name, ', ')
    INTO mismatch
    FROM (
        SELECT * FROM expected EXCEPT SELECT * FROM actual
    ) missing;

    IF mismatch IS NOT NULL THEN
        RAISE EXCEPTION 'Schema drift: incompatible default for %', mismatch;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_attrdef d
        JOIN pg_attribute a ON d.adrelid = a.attrelid AND d.adnum = a.attnum
        WHERE a.attrelid IN (
            'finance.customers'::regclass,
            'finance.accounts'::regclass,
            'finance.transactions'::regclass
        )
        AND (
            (a.attrelid = 'finance.customers'::regclass AND a.attname = 'updated_at')
            OR (a.attrelid = 'finance.accounts'::regclass AND a.attname = 'updated_at')
            OR (
                a.attrelid = 'finance.transactions'::regclass
                AND a.attname IN (
                    'destination_account_id',
                    'updated_at',
                    'transaction_timestamp',
                    'source_revision'
                )
            )
        )
    ) THEN
        RAISE EXCEPTION 'Schema drift: approved no-default column has a default.';
    END IF;
END;
$$;

DO $$
DECLARE
    mismatch TEXT;
BEGIN
    IF (
        SELECT COUNT(*)
        FROM pg_constraint
        WHERE conrelid IN (
            'finance.customers'::regclass,
            'finance.accounts'::regclass,
            'finance.transactions'::regclass
        )
    ) <> 17 THEN
        RAISE EXCEPTION 'Schema drift: source constraint count mismatch; expected 17 constraints.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_constraint
        WHERE conrelid IN (
            'finance.customers'::regclass,
            'finance.accounts'::regclass,
            'finance.transactions'::regclass
        )
        AND NOT convalidated
    ) THEN
        RAISE EXCEPTION 'Schema drift: an approved source constraint is not validated.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conname = 'pk_finance_customers_customer_id'
          AND conrelid = 'finance.customers'::regclass
          AND contype = 'p'
          AND conkey = ARRAY[(SELECT attnum FROM pg_attribute
                              WHERE attrelid = 'finance.customers'::regclass
                                AND attname = 'customer_id')]
    ) THEN
        RAISE EXCEPTION 'Schema drift: customer primary key is incompatible.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conname = 'pk_finance_accounts_account_id'
          AND conrelid = 'finance.accounts'::regclass
          AND contype = 'p'
          AND conkey = ARRAY[(SELECT attnum FROM pg_attribute
                              WHERE attrelid = 'finance.accounts'::regclass
                                AND attname = 'account_id')]
    ) THEN
        RAISE EXCEPTION 'Schema drift: account primary key is incompatible.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conname = 'fk_finance_accounts_customer_id'
          AND conrelid = 'finance.accounts'::regclass
          AND contype = 'f'
          AND confrelid = 'finance.customers'::regclass
          AND conkey = ARRAY[(SELECT attnum FROM pg_attribute
                              WHERE attrelid = 'finance.accounts'::regclass
                                AND attname = 'customer_id')]
          AND confkey = ARRAY[(SELECT attnum FROM pg_attribute
                               WHERE attrelid = 'finance.customers'::regclass
                                 AND attname = 'customer_id')]
          AND confupdtype = 'r'
          AND confdeltype = 'r'
    ) THEN
        RAISE EXCEPTION 'Schema drift: accounts-to-customers foreign key is incompatible.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conname = 'pk_finance_transactions_transaction_id'
          AND conrelid = 'finance.transactions'::regclass
          AND contype = 'p'
          AND conkey = ARRAY[(SELECT attnum FROM pg_attribute
                              WHERE attrelid = 'finance.transactions'::regclass
                                AND attname = 'transaction_id')]
    ) THEN
        RAISE EXCEPTION 'Schema drift: transaction primary key is incompatible.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conname = 'uq_finance_transactions_source_system_transaction_id'
          AND conrelid = 'finance.transactions'::regclass
          AND contype = 'u'
          AND conkey = ARRAY[
              (SELECT attnum FROM pg_attribute
               WHERE attrelid = 'finance.transactions'::regclass
                 AND attname = 'source_system'),
              (SELECT attnum FROM pg_attribute
               WHERE attrelid = 'finance.transactions'::regclass
                 AND attname = 'transaction_id')
          ]
    ) THEN
        RAISE EXCEPTION 'Schema drift: transaction source unique key is incompatible.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conname = 'fk_finance_transactions_account_id'
          AND conrelid = 'finance.transactions'::regclass
          AND contype = 'f'
          AND confrelid = 'finance.accounts'::regclass
          AND conkey = ARRAY[(SELECT attnum FROM pg_attribute
                              WHERE attrelid = 'finance.transactions'::regclass
                                AND attname = 'account_id')]
          AND confkey = ARRAY[(SELECT attnum FROM pg_attribute
                               WHERE attrelid = 'finance.accounts'::regclass
                                 AND attname = 'account_id')]
          AND confupdtype = 'r'
          AND confdeltype = 'r'
    ) THEN
        RAISE EXCEPTION 'Schema drift: transaction account foreign key is incompatible.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conname = 'fk_finance_transactions_destination_account_id'
          AND conrelid = 'finance.transactions'::regclass
          AND contype = 'f'
          AND confrelid = 'finance.accounts'::regclass
          AND conkey = ARRAY[(SELECT attnum FROM pg_attribute
                              WHERE attrelid = 'finance.transactions'::regclass
                                AND attname = 'destination_account_id')]
          AND confkey = ARRAY[(SELECT attnum FROM pg_attribute
                               WHERE attrelid = 'finance.accounts'::regclass
                                 AND attname = 'account_id')]
          AND confupdtype = 'r'
          AND confdeltype = 'r'
    ) THEN
        RAISE EXCEPTION 'Schema drift: destination account foreign key is incompatible.';
    END IF;

    WITH expected_check(conname, conrelid) AS (
        VALUES
            ('ck_finance_customers_customer_status', 'finance.customers'::regclass),
            ('ck_finance_customers_customer_segment_not_blank', 'finance.customers'::regclass),
            ('ck_finance_accounts_account_type', 'finance.accounts'::regclass),
            ('ck_finance_accounts_account_status', 'finance.accounts'::regclass),
            ('ck_finance_transactions_transaction_type', 'finance.transactions'::regclass),
            ('ck_finance_transactions_amount', 'finance.transactions'::regclass),
            ('ck_finance_transactions_currency_code', 'finance.transactions'::regclass),
            ('ck_finance_transactions_status', 'finance.transactions'::regclass),
            ('ck_finance_transactions_source_revision', 'finance.transactions'::regclass),
            ('ck_finance_transactions_transfer_accounts', 'finance.transactions'::regclass)
    )
    SELECT string_agg(conname, ', ')
    INTO mismatch
    FROM expected_check e
    WHERE NOT EXISTS (
        SELECT 1
        FROM pg_constraint c
        WHERE c.conname = e.conname
          AND c.conrelid = e.conrelid
          AND c.contype = 'c'
          AND c.convalidated
    );

    IF mismatch IS NOT NULL THEN
        RAISE EXCEPTION 'Schema drift: missing or unvalidated check constraint: %', mismatch;
    END IF;
END;
$$;

COMMENT ON SCHEMA finance IS
    'Synthetic operational Finance source entities.';
COMMENT ON TABLE finance.customers IS
    'Synthetic Finance customers; normal updates maintain UTC updated_at.';
COMMENT ON TABLE finance.accounts IS
    'Synthetic Finance accounts; normal updates maintain UTC updated_at.';
COMMENT ON TABLE finance.transactions IS
    'Synthetic Finance transactions; source_revision and updated_at are maintained independently.';
COMMENT ON COLUMN finance.transactions.source_revision IS
    'Database-managed incrementing business revision for changed transaction payloads.';
COMMENT ON COLUMN finance.transactions.updated_at IS
    'UTC CURRENT_TIMESTAMP transaction-time cursor used with transaction_id.';
COMMENT ON COLUMN finance.transactions.transaction_timestamp IS
    'UTC business event timestamp; transaction commit visibility is not guaranteed.';
COMMENT ON COLUMN finance.transactions.amount IS
    'Approved NUMERIC(38,2) amount. Zero remains permitted unless future approved rules change.';
COMMENT ON COLUMN finance.transactions.currency_code IS
    'Uppercase three-letter format; supported-currency membership belongs to ETL validation.';

-- CURRENT_TIMESTAMP is fixed at transaction start, not commit time.
-- Incremental overlap extraction must account for late commits and cursor collisions.
-- Source revision precedence remains independent of updated_at/transaction_id ordering.
-- Conflicting revision fixtures are tested through controlled raw ingestion paths.

COMMIT;
