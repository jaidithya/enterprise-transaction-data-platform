[CmdletBinding()]
param(
    [switch]$ConfirmFinanceSourcePersistenceTest
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

# Run during a quiet window so unrelated source writes do not alter the baseline fingerprint.
if (-not $ConfirmFinanceSourcePersistenceTest) {
    throw 'Pass -ConfirmFinanceSourcePersistenceTest only after approving committed synthetic fixtures and a finance-source restart.'
}

function Invoke-Docker {
    param([Parameter(Mandatory = $true)][string[]]$Arguments)

    if (-not (Get-Command docker -CommandType Application -ErrorAction SilentlyContinue)) {
        throw 'Docker CLI executable was not found on PATH.'
    }

    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = @(& docker @Arguments 2>&1)
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }

    $text = ($output | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine
    return [PSCustomObject]@{
        ExitCode = $exitCode
        Text = $text
    }
}

function Assert-DockerSuccess {
    param(
        [Parameter(Mandatory = $true)]$Result,
        [Parameter(Mandatory = $true)][string]$Action
    )

    if ($Result.ExitCode -ne 0) {
        $failure = "$Action failed (exit $($Result.ExitCode)): $($Result.Text)"
        if ($Result.PSObject.Properties['TempFileCleanupExitCode'] -and
            $Result.TempFileCleanupExitCode -ne 0) {
            $failure += " Temporary SQL cleanup also failed (exit $($Result.TempFileCleanupExitCode)): $($Result.TempFileCleanupText)"
        }
        throw $failure
    }
    if ($Result.PSObject.Properties['TempFileCleanupExitCode'] -and
        $Result.TempFileCleanupExitCode -ne 0) {
        throw "$Action succeeded, but its temporary SQL file could not be removed (exit $($Result.TempFileCleanupExitCode)): $($Result.TempFileCleanupText)"
    }
    if ($Result.PSObject.Properties['HostFileCleanupError'] -and
        $Result.HostFileCleanupError) {
        throw "$Action succeeded, but its host-side temporary SQL file could not be removed: $($Result.HostFileCleanupError)"
    }
}

function Get-ContainerPostgresCredentials {
    param([Parameter(Mandatory = $true)][string]$ContainerId)

    $inspection = Invoke-Docker -Arguments @(
        'inspect', '--format', '{{json .Config.Env}}', $ContainerId
    )
    if ($inspection.ExitCode -ne 0) {
        throw "Could not inspect finance-source PostgreSQL configuration (exit $($inspection.ExitCode))."
    }

    try {
        $environmentEntries = ConvertFrom-Json -InputObject $inspection.Text -ErrorAction Stop
    }
    catch {
        throw 'Could not parse finance-source PostgreSQL environment configuration.'
    }

    $values = @{}
    foreach ($entry in $environmentEntries) {
        $separator = ([string]$entry).IndexOf('=')
        if ($separator -lt 1) {
            continue
        }

        $name = ([string]$entry).Substring(0, $separator)
        if ($name -in @('POSTGRES_DB', 'POSTGRES_USER', 'POSTGRES_PASSWORD')) {
            if ($values.ContainsKey($name)) {
                throw "Finance-source container has duplicate $name environment entries."
            }
            $values[$name] = ([string]$entry).Substring($separator + 1)
        }
    }

    foreach ($name in @('POSTGRES_DB', 'POSTGRES_USER', 'POSTGRES_PASSWORD')) {
        if (-not $values.ContainsKey($name) -or [string]::IsNullOrWhiteSpace($values[$name])) {
            throw "Finance-source container is missing a non-empty $name environment value."
        }
    }

    return [PSCustomObject]@{
        Database = $values['POSTGRES_DB']
        User = $values['POSTGRES_USER']
        Password = $values['POSTGRES_PASSWORD']
    }
}

function Invoke-ContainerSql {
    param(
        [Parameter(Mandatory = $true)][string]$ContainerId,
        [Parameter(Mandatory = $true)][string]$Sql,
        [switch]$Scalar
    )

    $hostFile = Join-Path ([IO.Path]::GetTempPath()) (
        'finance-persistence-' + [Guid]::NewGuid().ToString('N') + '.sql'
    )
    $containerFile = '/tmp/finance-persistence-' + [Guid]::NewGuid().ToString('N') + '.sql'
    $containerFileMayExist = $false
    $executionResult = $null
    $cleanupResult = [PSCustomObject]@{ ExitCode = 0; Text = '' }
    $hostCleanupError = $null

    try {
        $databaseGuard = @'
DO $$
BEGIN
    IF current_database() IS DISTINCT FROM 'finance_source' THEN
        RAISE EXCEPTION 'Refusing SQL execution in database %; expected finance_source.',
            current_database();
    END IF;
END;
$$;
'@
        [IO.File]::WriteAllText(
            $hostFile,
            $databaseGuard + [Environment]::NewLine + $Sql,
            [Text.Encoding]::ASCII
        )
        $credentials = $script:financeSourceCredentials
        $containerFileMayExist = $true
        try {
            $copyResult = Invoke-Docker -Arguments @(
                'cp', $hostFile, "${ContainerId}:$containerFile"
            )
            if ($copyResult.ExitCode -ne 0) {
                $executionResult = $copyResult
            }
            else {
                $psqlArguments = @(
                    'exec',
                    '--env', "PGPASSWORD=$($credentials.Password)",
                    '--env', 'PGCONNECT_TIMEOUT=2',
                    $ContainerId,
                    'psql', '-X', '-w',
                    '-v', 'ON_ERROR_STOP=1',
                    '-h', '127.0.0.1',
                    '-p', '5432',
                    '-U', $credentials.User,
                    '-d', $credentials.Database
                )
                if ($Scalar) {
                    $psqlArguments += @('-q', '-A', '-t')
                }
                $psqlArguments += @('-f', $containerFile)

                $executionResult = Invoke-Docker -Arguments $psqlArguments
                if ($credentials.Password.Length -gt 0) {
                    $executionResult.Text = $executionResult.Text.Replace(
                        $credentials.Password, '[REDACTED]'
                    )
                }
            }
        }
        finally {
            if ($containerFileMayExist) {
                $cleanupResult = Invoke-Docker -Arguments @(
                    'exec', $ContainerId, 'rm', '-f', '--', $containerFile
                )
            }
        }

    }
    finally {
        if (Test-Path -LiteralPath $hostFile) {
            try {
                Remove-Item -LiteralPath $hostFile -Force -ErrorAction Stop
            }
            catch {
                $hostCleanupError = $_.Exception.Message
            }
        }
    }

    return [PSCustomObject]@{
        ExitCode = $executionResult.ExitCode
        Text = $executionResult.Text
        TempFileCleanupExitCode = $cleanupResult.ExitCode
        TempFileCleanupText = $cleanupResult.Text
        HostFileCleanupError = $hostCleanupError
    }
}

function Wait-ForFinanceSource {
    param(
        [Parameter(Mandatory = $true)][string]$ContainerId,
        [ValidateRange(1, 300)][int]$TimeoutSeconds = 120
    )

    $credentials = $script:financeSourceCredentials
    $readinessSql = 'SELECT current_database(), current_user, 1;'
    $deadline = [System.Diagnostics.Stopwatch]::StartNew()
    $lastResult = $null

    while ($deadline.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        $ready = Invoke-Docker -Arguments @(
            'exec',
            '--env', "PGPASSWORD=$($credentials.Password)",
            '--env', 'PGCONNECT_TIMEOUT=2',
            $ContainerId,
            'psql', '-X', '-q', '-A', '-t', '-w',
            '-v', 'ON_ERROR_STOP=1',
            '-h', '127.0.0.1',
            '-p', '5432',
            '-U', $credentials.User,
            '-d', $credentials.Database,
            '-F', '|',
            '-c', $readinessSql
        )
        if ($credentials.Password.Length -gt 0) {
            $ready.Text = $ready.Text.Replace($credentials.Password, '[REDACTED]')
        }
        $lastResult = $ready

        if ($ready.ExitCode -eq 0) {
            $readinessRows = @(
                $ready.Text -split '\r?\n' |
                    ForEach-Object { $_.Trim() } |
                    Where-Object { $_ -ne '' }
            )
            if ($readinessRows.Count -ne 1 -or
                $readinessRows[0] -cne "$($credentials.Database)|$($credentials.User)|1") {
                throw "Authenticated readiness did not confirm the configured database, user, and SELECT 1: $($ready.Text)"
            }
            return
        }

        if ($ready.Text -match '(?i)(no such (object|container)|cannot connect to the Docker daemon|error during connect|error response from daemon|OCI runtime exec failed|executable file not found|container .* is not running)') {
            throw "Docker could not check finance-source readiness: $($ready.Text)"
        }

        if ($ready.Text -notmatch '(?i)(could not connect to server|connection refused|server closed the connection unexpectedly|database system is starting up|database system is shutting down|database system is in recovery mode|the database system is not yet accepting connections)') {
            throw "Authenticated PostgreSQL readiness failed unexpectedly: $($ready.Text)"
        }

        Start-Sleep -Milliseconds 500
    }

    $lastOutput = if ($null -ne $lastResult) { $lastResult.Text } else { 'No readiness result was returned.' }
    throw "finance-source did not authenticate against finance_source within $TimeoutSeconds seconds. Last result: $lastOutput"
}

function Get-ContainerRunningState {
    param([Parameter(Mandatory = $true)][string]$ContainerId)

    $result = Invoke-Docker -Arguments @(
        'inspect', '--format', '{{.State.Running}}', $ContainerId
    )
    Assert-DockerSuccess -Result $result -Action 'Inspect finance-source container state'
    return $result.Text.Trim()
}

function Invoke-FinanceSql {
    param(
        [Parameter(Mandatory = $true)][string]$ContainerId,
        [Parameter(Mandatory = $true)][string]$Sql,
        [Parameter(Mandatory = $true)][string]$Action
    )

    $result = Invoke-ContainerSql -ContainerId $ContainerId -Sql $Sql
    Assert-DockerSuccess -Result $result -Action $Action
    return $result
}

function Get-SourceFingerprint {
    param([Parameter(Mandatory = $true)][string]$ContainerId)

    $fingerprintSql = @'
SET TIME ZONE 'UTC';
SELECT 'accounts|' || COUNT(*)::TEXT || '|' ||
       MD5(COALESCE(STRING_AGG(MD5(ROW_TO_JSON(a)::TEXT), '' ORDER BY a.account_id), ''))
FROM finance.accounts AS a
UNION ALL
SELECT 'customers|' || COUNT(*)::TEXT || '|' ||
       MD5(COALESCE(STRING_AGG(MD5(ROW_TO_JSON(c)::TEXT), '' ORDER BY c.customer_id), ''))
FROM finance.customers AS c
UNION ALL
SELECT 'transactions|' || COUNT(*)::TEXT || '|' ||
       MD5(COALESCE(STRING_AGG(MD5(ROW_TO_JSON(t)::TEXT), '' ORDER BY t.transaction_id), ''))
FROM finance.transactions AS t
ORDER BY 1;
'@

    $result = Invoke-ContainerSql -ContainerId $ContainerId -Sql $fingerprintSql -Scalar
    Assert-DockerSuccess -Result $result -Action 'Fingerprint Finance source records'
    $fingerprint = $result.Text.Trim()
    if ($fingerprint -notmatch '\Aaccounts\|\d+\|[0-9a-f]{32}\r?\ncustomers\|\d+\|[0-9a-f]{32}\r?\ntransactions\|\d+\|[0-9a-f]{32}\z') {
        throw "Unexpected Finance source fingerprint output: $fingerprint"
    }
    return $fingerprint
}

function Get-FixtureSignature {
    param([Parameter(Mandatory = $true)][string]$ContainerId)

    $result = Invoke-ContainerSql -ContainerId $ContainerId `
        -Sql $fixtureSignatureSql -Scalar
    Assert-DockerSuccess -Result $result -Action 'Read persistence fixture signature'
    $signature = $result.Text.Trim()
    if ($signature -notmatch '\A[0-9a-f]{32}\z') {
        throw "Unexpected persistence fixture signature output: $signature"
    }
    return $signature
}

$containerList = Invoke-Docker -Arguments @(
    'ps',
    '--filter', 'label=com.docker.compose.project=enterprise_transaction_platform',
    '--filter', 'label=com.docker.compose.service=finance-source',
    '--format', '{{.ID}}'
)
Assert-DockerSuccess -Result $containerList -Action 'Locate the running finance-source service'

$containerIds = @(
    $containerList.Text -split '\r?\n' |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -ne '' }
)
if ($containerIds.Count -ne 1) {
    throw "Expected exactly one running finance-source service container; found $($containerIds.Count)."
}
$containerId = $containerIds[0]

$script:financeSourceCredentials = Get-ContainerPostgresCredentials -ContainerId $containerId
if ($script:financeSourceCredentials.Database -cne 'finance_source') {
    throw "Refusing persistence test because finance-source is configured for database '$($script:financeSourceCredentials.Database)', not finance_source."
}

$health = Invoke-Docker -Arguments @(
    'inspect', '--format', '{{.State.Health.Status}}', $containerId
)
Assert-DockerSuccess -Result $health -Action 'Check finance-source health'
if ($health.Text.Trim() -notin @('healthy', 'starting')) {
    throw "Refusing persistence test because finance-source is not healthy (state: $($health.Text.Trim()))."
}
Wait-ForFinanceSource -ContainerId $containerId

$fixtureCustomerId = '51000000-0000-4000-8000-000000000001'
$fixtureAccountId = '52000000-0000-4000-8000-000000000001'
$fixtureTransactionId = '53000000-0000-4000-8000-000000000001'
$fixtureMarker = 'PERSISTENCE_TEST_' + [Guid]::NewGuid().ToString('N')
$baselineFingerprint = $null
$fixturesCommitted = $false
$stopAttempted = $false
$mainError = $null
$recoveryError = $null
$cleanupError = $null

$prepareSql = @'
DO $$
BEGIN
    IF current_database() IS DISTINCT FROM 'finance_source' THEN
        RAISE EXCEPTION 'Refusing persistence test in database %; expected finance_source.',
            current_database();
    END IF;
END;
$$;

BEGIN ISOLATION LEVEL READ COMMITTED;
SET LOCAL TIME ZONE 'UTC';
SELECT pg_advisory_xact_lock(1209915732, 2);

DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM finance.customers
        WHERE customer_id = ANY (ARRAY[
            '51000000-0000-4000-8000-000000000001',
            '52000000-0000-4000-8000-000000000001',
            '53000000-0000-4000-8000-000000000001'
        ]::UUID[])
    ) OR EXISTS (
        SELECT 1 FROM finance.accounts
        WHERE account_id = ANY (ARRAY[
            '51000000-0000-4000-8000-000000000001',
            '52000000-0000-4000-8000-000000000001',
            '53000000-0000-4000-8000-000000000001'
        ]::UUID[])
    ) OR EXISTS (
        SELECT 1 FROM finance.transactions
        WHERE transaction_id = ANY (ARRAY[
            '51000000-0000-4000-8000-000000000001',
            '52000000-0000-4000-8000-000000000001',
            '53000000-0000-4000-8000-000000000001'
        ]::UUID[])
    ) THEN
        RAISE EXCEPTION 'Persistence fixture UUID collision; no fixture was inserted.';
    END IF;
    RAISE NOTICE 'PASS: deterministic persistence fixture UUID collision check';
END;
$$;

INSERT INTO finance.customers (customer_id, customer_segment)
VALUES ('51000000-0000-4000-8000-000000000001', '__FIXTURE_MARKER__');

INSERT INTO finance.accounts (account_id, customer_id, account_type)
VALUES (
    '52000000-0000-4000-8000-000000000001',
    '51000000-0000-4000-8000-000000000001',
    '__FIXTURE_MARKER__'
);

INSERT INTO finance.transactions (
    transaction_id, account_id, transaction_type, amount, currency_code,
    transaction_timestamp, source_revision
)
VALUES (
    '53000000-0000-4000-8000-000000000001',
    '52000000-0000-4000-8000-000000000001',
    'DEPOSIT', 123.45, 'USD',
    TIMESTAMPTZ '2026-01-15 12:34:56+00', 7
);
COMMIT;
'@
$prepareSql = $prepareSql.Replace('__FIXTURE_MARKER__', $fixtureMarker)

$verifySql = @'
DO $$
BEGIN
    IF current_database() IS DISTINCT FROM 'finance_source' THEN
        RAISE EXCEPTION 'Refusing verification in database %; expected finance_source.',
            current_database();
    END IF;

    IF (SELECT COUNT(*) FROM finance.customers
        WHERE customer_id = '51000000-0000-4000-8000-000000000001'
          AND customer_status = 'ACTIVE'
          AND customer_segment = '__FIXTURE_MARKER__'
          AND created_at IS NOT NULL AND updated_at IS NOT NULL) <> 1 THEN
        RAISE EXCEPTION 'Persistence customer is missing or has unexpected values.';
    END IF;

    IF (SELECT COUNT(*) FROM finance.accounts
        WHERE account_id = '52000000-0000-4000-8000-000000000001'
          AND customer_id = '51000000-0000-4000-8000-000000000001'
          AND account_type = '__FIXTURE_MARKER__'
          AND account_status = 'ACTIVE'
          AND created_at IS NOT NULL AND updated_at IS NOT NULL) <> 1 THEN
        RAISE EXCEPTION 'Persistence account is missing or has unexpected values.';
    END IF;

    IF (SELECT COUNT(*) FROM finance.transactions
        WHERE transaction_id = '53000000-0000-4000-8000-000000000001'
          AND source_system = 'FINANCE_SOURCE'
          AND account_id = '52000000-0000-4000-8000-000000000001'
          AND destination_account_id IS NULL
          AND transaction_type = 'DEPOSIT'
          AND amount = 123.45
          AND currency_code = 'USD'
          AND transaction_status = 'COMPLETED'
          AND transaction_timestamp = TIMESTAMPTZ '2026-01-15 12:34:56+00'
          AND source_revision = 7
          AND updated_at IS NOT NULL) <> 1 THEN
        RAISE EXCEPTION 'Persistence transaction is missing or has unexpected values/revision.';
    END IF;

    RAISE NOTICE 'PASS: committed Finance persistence fixtures and revision verified';
END;
$$;
'@
$verifySql = $verifySql.Replace('__FIXTURE_MARKER__', $fixtureMarker)

$commitOutcomeSql = @'
SELECT CASE WHEN
    (SELECT COUNT(*) FROM finance.customers
     WHERE customer_id = '51000000-0000-4000-8000-000000000001'
       AND customer_status = 'ACTIVE'
       AND customer_segment = '__FIXTURE_MARKER__'
       AND created_at IS NOT NULL AND updated_at IS NOT NULL) = 1
    AND
    (SELECT COUNT(*) FROM finance.accounts
     WHERE account_id = '52000000-0000-4000-8000-000000000001'
       AND customer_id = '51000000-0000-4000-8000-000000000001'
       AND account_type = '__FIXTURE_MARKER__'
       AND account_status = 'ACTIVE'
       AND created_at IS NOT NULL AND updated_at IS NOT NULL) = 1
    AND
    (SELECT COUNT(*) FROM finance.transactions
     WHERE transaction_id = '53000000-0000-4000-8000-000000000001'
       AND source_system = 'FINANCE_SOURCE'
       AND account_id = '52000000-0000-4000-8000-000000000001'
       AND destination_account_id IS NULL
       AND transaction_type = 'DEPOSIT'
       AND amount = 123.45
       AND currency_code = 'USD'
       AND transaction_status = 'COMPLETED'
       AND transaction_timestamp = TIMESTAMPTZ '2026-01-15 12:34:56+00'
       AND source_revision = 7
       AND updated_at IS NOT NULL) = 1
    THEN 't' ELSE 'f' END;
'@
$commitOutcomeSql = $commitOutcomeSql.Replace('__FIXTURE_MARKER__', $fixtureMarker)

$cleanupSql = @'
DO $$
BEGIN
    IF current_database() IS DISTINCT FROM 'finance_source' THEN
        RAISE EXCEPTION 'Refusing fixture cleanup in database %; expected finance_source.',
            current_database();
    END IF;
END;
$$;

BEGIN ISOLATION LEVEL READ COMMITTED;
SET LOCAL TIME ZONE 'UTC';
SELECT pg_advisory_xact_lock(1209915732, 2);

DO $$
DECLARE
    deleted_count INTEGER;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM finance.customers
        WHERE customer_id = '51000000-0000-4000-8000-000000000001'
          AND customer_status = 'ACTIVE'
          AND customer_segment = '__FIXTURE_MARKER__'
    ) OR NOT EXISTS (
        SELECT 1 FROM finance.accounts
        WHERE account_id = '52000000-0000-4000-8000-000000000001'
          AND customer_id = '51000000-0000-4000-8000-000000000001'
          AND account_type = '__FIXTURE_MARKER__'
          AND account_status = 'ACTIVE'
    ) OR NOT EXISTS (
        SELECT 1 FROM finance.transactions
        WHERE transaction_id = '53000000-0000-4000-8000-000000000001'
          AND source_system = 'FINANCE_SOURCE'
          AND account_id = '52000000-0000-4000-8000-000000000001'
          AND destination_account_id IS NULL
          AND transaction_type = 'DEPOSIT'
          AND amount = 123.45
          AND currency_code = 'USD'
          AND transaction_status = 'COMPLETED'
          AND transaction_timestamp = TIMESTAMPTZ '2026-01-15 12:34:56+00'
          AND source_revision = 7
          AND updated_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'Fixture changed or is incomplete; refusing cleanup.';
    END IF;

    DELETE FROM finance.transactions
    WHERE transaction_id = '53000000-0000-4000-8000-000000000001';
    GET DIAGNOSTICS deleted_count = ROW_COUNT;
    IF deleted_count <> 1 THEN
        RAISE EXCEPTION 'Expected to delete one persistence transaction; deleted %.',
            deleted_count;
    END IF;

    DELETE FROM finance.accounts
    WHERE account_id = '52000000-0000-4000-8000-000000000001';
    GET DIAGNOSTICS deleted_count = ROW_COUNT;
    IF deleted_count <> 1 THEN
        RAISE EXCEPTION 'Expected to delete one persistence account; deleted %.',
            deleted_count;
    END IF;

    DELETE FROM finance.customers
    WHERE customer_id = '51000000-0000-4000-8000-000000000001';
    GET DIAGNOSTICS deleted_count = ROW_COUNT;
    IF deleted_count <> 1 THEN
        RAISE EXCEPTION 'Expected to delete one persistence customer; deleted %.',
            deleted_count;
    END IF;
END;
$$;
COMMIT;
'@
$cleanupSql = $cleanupSql.Replace('__FIXTURE_MARKER__', $fixtureMarker)

$cleanupVerifySql = @'
DO $$
BEGIN
    IF current_database() IS DISTINCT FROM 'finance_source' THEN
        RAISE EXCEPTION 'Refusing cleanup verification in database %; expected finance_source.',
            current_database();
    END IF;

    IF EXISTS (SELECT 1 FROM finance.customers
               WHERE customer_id = '51000000-0000-4000-8000-000000000001')
       OR EXISTS (SELECT 1 FROM finance.accounts
                  WHERE account_id = '52000000-0000-4000-8000-000000000001')
       OR EXISTS (SELECT 1 FROM finance.transactions
                  WHERE transaction_id = '53000000-0000-4000-8000-000000000001') THEN
        RAISE EXCEPTION 'One or more persistence fixtures remain after cleanup.';
    END IF;
    RAISE NOTICE 'PASS: explicit persistence fixture cleanup verified';
END;
$$;
'@

$fixtureSignatureSql = @"
SET TIME ZONE 'UTC';
SELECT MD5(
    COALESCE((SELECT ROW_TO_JSON(c)::TEXT FROM finance.customers c
              WHERE c.customer_id = '$fixtureCustomerId'), '<missing>') || '|' ||
    COALESCE((SELECT ROW_TO_JSON(a)::TEXT FROM finance.accounts a
              WHERE a.account_id = '$fixtureAccountId'), '<missing>') || '|' ||
    COALESCE((SELECT ROW_TO_JSON(t)::TEXT FROM finance.transactions t
              WHERE t.transaction_id = '$fixtureTransactionId'), '<missing>')
);
"@

try {
    $baselineFingerprint = Get-SourceFingerprint -ContainerId $containerId

    $prepareResult = Invoke-ContainerSql -ContainerId $containerId -Sql $prepareSql
    if ($prepareResult.ExitCode -eq 0) {
        $fixturesCommitted = $true
    }
    else {
        $commitOutcome = Invoke-ContainerSql -ContainerId $containerId `
            -Sql $commitOutcomeSql -Scalar
        if ($commitOutcome.ExitCode -eq 0 -and $commitOutcome.Text.Trim() -eq 't') {
            $fixturesCommitted = $true
            throw "Fixture SQL returned exit $($prepareResult.ExitCode), but the complete run-specific fixture set is present; cleanup will be attempted. SQL output: $($prepareResult.Text)"
        }
        throw "Fixture SQL returned exit $($prepareResult.ExitCode), and its commit could not be confirmed. No fixture rows will be deleted automatically. SQL output: $($prepareResult.Text) Commit check: $($commitOutcome.Text)"
    }
    Assert-DockerSuccess -Result $prepareResult -Action 'Commit synthetic persistence fixtures'

    Invoke-FinanceSql -ContainerId $containerId -Sql $verifySql `
        -Action 'Verify committed persistence fixtures before restart' | Out-Null
    $beforeRestartSignature = Get-FixtureSignature -ContainerId $containerId

    $stopAttempted = $true
    $stopResult = Invoke-Docker -Arguments @('stop', '--time', '30', $containerId)
    Assert-DockerSuccess -Result $stopResult -Action 'Stop only finance-source'

    $startResult = Invoke-Docker -Arguments @('start', $containerId)
    Assert-DockerSuccess -Result $startResult -Action 'Restart only finance-source'
    Wait-ForFinanceSource -ContainerId $containerId

    Invoke-FinanceSql -ContainerId $containerId -Sql $verifySql `
        -Action 'Verify persisted fixtures and revision after restart' | Out-Null
    $afterRestartSignature = Get-FixtureSignature -ContainerId $containerId

    if ($beforeRestartSignature -cne $afterRestartSignature) {
        throw 'Fixture values, timestamps, or revisions changed across the finance-source restart.'
    }
    Write-Host 'PASS: committed Finance fixtures and complete row signatures survived finance-source restart.'
}
catch {
    $mainError = $_
}
finally {
    if ($stopAttempted) {
        try {
            if ((Get-ContainerRunningState -ContainerId $containerId) -ne 'true') {
                $recoveryStart = Invoke-Docker -Arguments @('start', $containerId)
                Assert-DockerSuccess -Result $recoveryStart -Action 'Restore finance-source after interrupted restart test'
            }
            Wait-ForFinanceSource -ContainerId $containerId
        }
        catch {
            $recoveryError = $_
        }
    }

    if ($fixturesCommitted -and -not $recoveryError) {
        try {
            Invoke-FinanceSql -ContainerId $containerId -Sql $cleanupSql `
                -Action 'Remove only the three identified persistence fixtures' | Out-Null
            Invoke-FinanceSql -ContainerId $containerId -Sql $cleanupVerifySql `
                -Action 'Verify persistence fixture cleanup' | Out-Null

            $afterCleanupFingerprint = Get-SourceFingerprint -ContainerId $containerId
            if ($afterCleanupFingerprint -ne $baselineFingerprint) {
                throw 'Pre-existing Finance source data fingerprint changed after fixture cleanup.'
            }
            Write-Host 'PASS: fixture cleanup completed in FK order; pre-existing row fingerprints are unchanged.'
        }
        catch {
            $cleanupError = $_
        }
    }
}

if ($recoveryError) {
    throw "Finance-source restart recovery failed: $($recoveryError.Exception.Message)"
}
if ($cleanupError) {
    throw "Persistence fixture cleanup or baseline verification failed: $($cleanupError.Exception.Message)"
}
if ($mainError) {
    throw $mainError
}

Write-Host 'SUMMARY: Finance source persistence, restart, and cleanup checks passed.'
