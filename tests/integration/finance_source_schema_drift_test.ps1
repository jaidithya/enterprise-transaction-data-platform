[CmdletBinding()]
param(
    [switch]$ConfirmDisposableEnvironment
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

if (-not $ConfirmDisposableEnvironment) {
    throw 'Pass -ConfirmDisposableEnvironment only after approving disposable PostgreSQL container creation.'
}

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$ddlPath = Join-Path $repoRoot 'sql\ddl\finance_source_schema.sql'
if (-not (Test-Path -LiteralPath $ddlPath -PathType Leaf)) {
    throw "Finance DDL was not found at $ddlPath."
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

function Test-DockerMissingResource {
    param(
        [Parameter(Mandatory = $true)]$Result,
        [Parameter(Mandatory = $true)]
        [ValidateSet('container', 'volume')]
        [string]$ResourceType
    )

    if ($Result.ExitCode -eq 0) {
        return $false
    }

    if ($ResourceType -eq 'volume') {
        return ($Result.Text -match '(?i)\bno such volume\b')
    }

    return ($Result.Text -match '(?i)\bno such (object|container)\b')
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
}

function Invoke-PsqlFile {
    param(
        [Parameter(Mandatory = $true)][string]$ContainerName,
        [Parameter(Mandatory = $true)][string]$DatabaseName,
        [Parameter(Mandatory = $true)][string]$Password,
        [Parameter(Mandatory = $true)][string]$HostFile,
        [switch]$Scalar
    )

    $combinedHostFile = Join-Path ([IO.Path]::GetTempPath()) (
        'finance-drift-ready-' + [Guid]::NewGuid().ToString('N') + '.sql'
    )
    $containerFile = '/tmp/finance-drift-' + [Guid]::NewGuid().ToString('N') + '.sql'
    $containerFileMayExist = $false
    $cleanupResult = [PSCustomObject]@{ ExitCode = 0; Text = '' }
    try {
        $databaseGuard = @'
DO $$
BEGIN
    IF current_database() IS DISTINCT FROM '__EXPECTED_DATABASE__' THEN
        RAISE EXCEPTION 'Connected to unexpected database %; expected __EXPECTED_DATABASE__.',
            current_database();
    END IF;
END;
$$;
'@
        $sourceSql = [IO.File]::ReadAllText($HostFile)
        $combinedSql = $databaseGuard.Replace('__EXPECTED_DATABASE__', $DatabaseName) +
            [Environment]::NewLine + $sourceSql
        [IO.File]::WriteAllText($combinedHostFile, $combinedSql, [Text.Encoding]::ASCII)

        $containerFileMayExist = $true
        $copyResult = Invoke-Docker -Arguments @(
            'cp', $combinedHostFile, "${ContainerName}:$containerFile"
        )
        if ($copyResult.ExitCode -ne 0) {
            $executionResult = $copyResult
        }
        else {
            $psqlArguments = @(
                'exec',
                '--env', "PGPASSWORD=$Password",
                '--env', 'PGCONNECT_TIMEOUT=2',
                $ContainerName,
                'psql', '-X', '-w',
                '-v', 'ON_ERROR_STOP=1',
                '-v', 'VERBOSITY=verbose',
                '-h', '127.0.0.1',
                '-p', '5432',
                '-U', 'drift_test',
                '-d', $DatabaseName
            )
            if ($Scalar) {
                $psqlArguments += @('-q', '-A', '-t')
            }
            $psqlArguments += @('-f', $containerFile)

            $executionResult = Invoke-Docker -Arguments $psqlArguments
        }
    }
    finally {
        if ($containerFileMayExist) {
            $cleanupResult = Invoke-Docker -Arguments @(
                'exec', $ContainerName, 'rm', '-f', '--', $containerFile
            )
        }
        if (Test-Path -LiteralPath $combinedHostFile) {
            Remove-Item -LiteralPath $combinedHostFile -Force
        }
    }

    if ($Password.Length -gt 0) {
        $executionResult.Text = $executionResult.Text.Replace($Password, '[REDACTED]')
    }

    return [PSCustomObject]@{
        ExitCode = $executionResult.ExitCode
        Text = $executionResult.Text
        TempFileCleanupExitCode = $cleanupResult.ExitCode
        TempFileCleanupText = $cleanupResult.Text
    }
}

function Invoke-PsqlText {
    param(
        [Parameter(Mandatory = $true)][string]$ContainerName,
        [Parameter(Mandatory = $true)][string]$DatabaseName,
        [Parameter(Mandatory = $true)][string]$Password,
        [Parameter(Mandatory = $true)][string]$Sql,
        [switch]$Scalar
    )

    $hostFile = Join-Path ([IO.Path]::GetTempPath()) (
        'finance-drift-' + [Guid]::NewGuid().ToString('N') + '.sql'
    )
    try {
        [IO.File]::WriteAllText($hostFile, $Sql, [Text.Encoding]::ASCII)
        return (Invoke-PsqlFile -ContainerName $ContainerName `
            -DatabaseName $DatabaseName -Password $Password `
            -HostFile $hostFile -Scalar:$Scalar)
    }
    finally {
        if (Test-Path -LiteralPath $hostFile) {
            Remove-Item -LiteralPath $hostFile -Force
        }
    }
}

function Wait-ForPostgres {
    param(
        [Parameter(Mandatory = $true)][string]$ContainerName,
        [Parameter(Mandatory = $true)][string]$DatabaseName,
        [Parameter(Mandatory = $true)][string]$Password,
        [ValidateRange(1, 300)][int]$TimeoutSeconds = 120
    )

    $deadline = [System.Diagnostics.Stopwatch]::StartNew()
    $lastResult = $null
    $readinessSql = 'SELECT current_database(), current_user, 1;'

    while ($deadline.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        $result = Invoke-Docker -Arguments @(
            'exec',
            '--env', "PGPASSWORD=$Password",
            '--env', 'PGCONNECT_TIMEOUT=2',
            $ContainerName,
            'psql', '-X', '-q', '-A', '-t', '-w',
            '-v', 'ON_ERROR_STOP=1',
            '-h', '127.0.0.1',
            '-p', '5432',
            '-U', 'drift_test',
            '-d', $DatabaseName,
            '-F', '|',
            '-c', $readinessSql
        )
        if ($Password.Length -gt 0) {
            $result.Text = $result.Text.Replace($Password, '[REDACTED]')
        }
        $lastResult = $result

        if ($result.ExitCode -eq 0) {
            $readinessRows = @(
                $result.Text -split '\r?\n' |
                    ForEach-Object { $_.Trim() } |
                    Where-Object { $_ -ne '' }
            )
            if ($readinessRows.Count -ne 1 -or
                $readinessRows[0] -cne "$DatabaseName|drift_test|1") {
                throw "Authenticated readiness did not confirm database '$DatabaseName', user drift_test, and SELECT 1: $($result.Text)"
            }
            return
        }

        if (Test-DockerMissingResource -Result $result -ResourceType 'container') {
            throw "Disposable container $ContainerName disappeared while waiting for PostgreSQL."
        }
        if ($result.Text -match '(?i)(cannot connect to the Docker daemon|error during connect|error response from daemon|OCI runtime exec failed|executable file not found|container .* is not running)') {
            throw "Docker could not check PostgreSQL readiness in ${ContainerName}: $($result.Text)"
        }

        if ($result.Text -notmatch '(?i)(could not connect to server|connection refused|server closed the connection unexpectedly|database system is starting up|database system is shutting down|database system is in recovery mode|the database system is not yet accepting connections)') {
            throw "Authenticated PostgreSQL readiness failed unexpectedly for '$DatabaseName': $($result.Text)"
        }

        Start-Sleep -Milliseconds 500
    }

    $lastOutput = if ($null -ne $lastResult) { $lastResult.Text } else { 'No readiness result was returned.' }
    throw "PostgreSQL did not authenticate against database '$DatabaseName' within $TimeoutSeconds seconds. Last result: $lastOutput"
}

function Invoke-DriftCase {
    param([Parameter(Mandatory = $true)]$Case)

    if ($Case.DatabaseName -cnotin @('finance_source', 'not_finance_source')) {
        throw "Unexpected database name configured for scenario '$($Case.Name)': $($Case.DatabaseName)"
    }

    $suffix = [Guid]::NewGuid().ToString('N')
    $containerName = "finance-drift-$suffix"
    $volumeName = "finance-drift-data-$suffix"
    $ownershipLabel = 'finance_drift_owner'
    $containerCreated = $false
    $volumeCreated = $false

    $existingContainer = Invoke-Docker -Arguments @('inspect', $containerName)
    if ($existingContainer.ExitCode -eq 0) {
        throw "Refusing to reuse unexpected Docker container $containerName."
    }
    if (-not (Test-DockerMissingResource -Result $existingContainer -ResourceType 'container')) {
        throw "Could not safely check whether disposable container $containerName exists: $($existingContainer.Text)"
    }

    $existingVolume = Invoke-Docker -Arguments @('volume', 'inspect', $volumeName)
    if ($existingVolume.ExitCode -eq 0) {
        throw "Refusing to reuse unexpected Docker volume $volumeName."
    }
    if (-not (Test-DockerMissingResource -Result $existingVolume -ResourceType 'volume')) {
        throw "Could not safely check whether isolated volume $volumeName exists: $($existingVolume.Text)"
    }

    try {
        $volumeCreated = $true
        $volumeResult = Invoke-Docker -Arguments @(
            'volume', 'create', '--label', "$ownershipLabel=$suffix", $volumeName
        )
        Assert-DockerSuccess -Result $volumeResult -Action "Create isolated volume $volumeName"
        $volumeOwnership = Invoke-Docker -Arguments @(
            'volume', 'inspect', '--format', '{{.Labels.finance_drift_owner}}',
            $volumeName
        )
        Assert-DockerSuccess -Result $volumeOwnership -Action "Verify ownership of isolated volume $volumeName"
        if ($volumeOwnership.Text.Trim() -cne $suffix) {
            throw "Refusing to use volume $volumeName because its ownership label does not match this run."
        }

        $password = [Guid]::NewGuid().ToString('N')
        $containerCreated = $true
        $runResult = Invoke-Docker -Arguments @(
            'run', '--detach',
            '--pull=never',
            '--name', $containerName,
            '--label', "$ownershipLabel=$suffix",
            '--network', 'none',
            '--mount', "type=volume,source=$volumeName,target=/var/lib/postgresql/data",
            '-e', 'POSTGRES_USER=drift_test',
            '-e', ('POSTGRES_PASSWORD=' + $password),
            '-e', ('POSTGRES_DB=' + [string]$Case.DatabaseName),
            'postgres:16-bookworm'
        )
        if ($password.Length -gt 0) {
            $runResult.Text = $runResult.Text.Replace($password, '[REDACTED]')
        }
        Assert-DockerSuccess -Result $runResult -Action "Start disposable container for $($Case.Name)"
        $containerOwnership = Invoke-Docker -Arguments @(
            'inspect', '--format', '{{.Config.Labels.finance_drift_owner}}',
            $containerName
        )
        Assert-DockerSuccess -Result $containerOwnership -Action "Verify ownership of disposable container $containerName"
        if ($containerOwnership.Text.Trim() -cne $suffix) {
            throw "Refusing to use container $containerName because its ownership label does not match this run."
        }

        Wait-ForPostgres -ContainerName $containerName `
            -DatabaseName $Case.DatabaseName -Password $password

        if ($Case.PrepareSql) {
            $prepareResult = Invoke-PsqlText -ContainerName $containerName `
                -DatabaseName $Case.DatabaseName -Password $password `
                -Sql $Case.PrepareSql
            Assert-DockerSuccess -Result $prepareResult -Action "Prepare $($Case.Name) schema"
        }

        if ($Case.InitializeSchema) {
            $initResult = Invoke-PsqlFile -ContainerName $containerName `
                -DatabaseName $Case.DatabaseName -Password $password `
                -HostFile $ddlPath
            Assert-DockerSuccess -Result $initResult -Action 'Initialize clean Finance schema'
        }

        if ($Case.DriftSql) {
            $driftResult = Invoke-PsqlText -ContainerName $containerName `
                -DatabaseName $Case.DatabaseName -Password $password `
                -Sql $Case.DriftSql
            Assert-DockerSuccess -Result $driftResult -Action "Introduce isolated $($Case.Name) drift"
        }

        $ddlResult = Invoke-PsqlFile -ContainerName $containerName `
            -DatabaseName $Case.DatabaseName -Password $password `
            -HostFile $ddlPath
        if ($ddlResult.TempFileCleanupExitCode -ne 0) {
            throw "Could not remove temporary SQL file after $($Case.Name): $($ddlResult.TempFileCleanupText)"
        }
        if ($ddlResult.ExitCode -eq 0) {
            throw "Expected DDL rejection for $($Case.Name), but initialization succeeded."
        }
        if ($ddlResult.Text -notmatch '(?i)\bERROR:\s+P0001:') {
            throw "DDL failed for $($Case.Name) without the expected PostgreSQL SQLSTATE P0001: $($ddlResult.Text)"
        }
        if ($ddlResult.Text.IndexOf($Case.ExpectedError, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw "DDL failed for $($Case.Name), but not for the expected reason '$($Case.ExpectedError)': $($ddlResult.Text)"
        }

        $verification = Invoke-PsqlText -ContainerName $containerName `
            -DatabaseName $Case.DatabaseName -Password $password `
            -Sql $Case.VerifySql -Scalar
        Assert-DockerSuccess -Result $verification -Action "Verify $($Case.Name) was not repaired"
        if ($verification.Text.Trim() -ne 't') {
            throw "Post-failure verification failed for $($Case.Name): $($verification.Text)"
        }

        Write-Host "PASS: $($Case.Name) rejected; isolated schema state remained as expected."
    }
    finally {
        $cleanupFailures = @()
        if ($containerCreated) {
            $containerOwnership = Invoke-Docker -Arguments @(
                'inspect', '--format', '{{.Config.Labels.finance_drift_owner}}',
                $containerName
            )
            if ($containerOwnership.ExitCode -eq 0 -and
                $containerOwnership.Text.Trim() -ceq $suffix) {
                $removeContainer = Invoke-Docker -Arguments @('rm', '-f', $containerName)
                if ($removeContainer.ExitCode -ne 0 -and
                    -not (Test-DockerMissingResource -Result $removeContainer -ResourceType 'container')) {
                    $cleanupFailures += "container ${containerName}: $($removeContainer.Text)"
                }
            }
            elseif (-not (Test-DockerMissingResource -Result $containerOwnership -ResourceType 'container')) {
                $cleanupFailures += "container ${containerName} ownership check: $($containerOwnership.Text)"
            }
            elseif ($containerOwnership.ExitCode -eq 0) {
                $cleanupFailures += "container ${containerName}: ownership label changed; refused removal"
            }
        }
        if ($volumeCreated) {
            $volumeOwnership = Invoke-Docker -Arguments @(
                'volume', 'inspect', '--format', '{{.Labels.finance_drift_owner}}',
                $volumeName
            )
            if ($volumeOwnership.ExitCode -eq 0 -and $volumeOwnership.Text.Trim() -ceq $suffix) {
                $removeVolume = Invoke-Docker -Arguments @('volume', 'rm', $volumeName)
                if ($removeVolume.ExitCode -ne 0 -and
                    -not (Test-DockerMissingResource -Result $removeVolume -ResourceType 'volume')) {
                    $cleanupFailures += "volume ${volumeName}: $($removeVolume.Text)"
                }
            }
            elseif (-not (Test-DockerMissingResource -Result $volumeOwnership -ResourceType 'volume')) {
                $cleanupFailures += "volume ${volumeName} ownership check: $($volumeOwnership.Text)"
            }
            elseif ($volumeOwnership.ExitCode -eq 0) {
                $cleanupFailures += "volume ${volumeName}: ownership label changed; refused removal"
            }
        }
        if ($cleanupFailures.Count -gt 0) {
            throw "Disposable drift-test cleanup failed: $($cleanupFailures -join '; ')"
        }
    }
}

$dockerInfo = Invoke-Docker -Arguments @('info', '--format', '{{.ServerVersion}}')
Assert-DockerSuccess -Result $dockerInfo -Action 'Check Docker Engine availability'

$cases = @(
    [PSCustomObject]@{
        Name = 'incorrect database name'
        DatabaseName = 'not_finance_source'
        InitializeSchema = $false
        PrepareSql = $null
        DriftSql = $null
        ExpectedError = 'expected finance_source'
        VerifySql = "SELECT CASE WHEN to_regnamespace('finance') IS NULL THEN 't' ELSE 'f' END;"
    },
    [PSCustomObject]@{
        Name = 'missing column'
        DatabaseName = 'finance_source'
        InitializeSchema = $true
        PrepareSql = $null
        DriftSql = 'ALTER TABLE finance.customers DROP COLUMN customer_status CASCADE;'
        ExpectedError = 'column inventory/type mismatch'
        VerifySql = "SELECT CASE WHEN NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='finance' AND table_name='customers' AND column_name='customer_status') THEN 't' ELSE 'f' END;"
    },
    [PSCustomObject]@{
        Name = 'unexpected extra column'
        DatabaseName = 'finance_source'
        InitializeSchema = $true
        PrepareSql = $null
        DriftSql = 'ALTER TABLE finance.customers ADD COLUMN drift_extra INTEGER;'
        ExpectedError = 'column inventory/type mismatch'
        VerifySql = "SELECT CASE WHEN EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='finance' AND table_name='customers' AND column_name='drift_extra' AND data_type='integer') THEN 't' ELSE 'f' END;"
    },
    [PSCustomObject]@{
        Name = 'incorrect column data type'
        DatabaseName = 'finance_source'
        InitializeSchema = $true
        PrepareSql = $null
        DriftSql = 'ALTER TABLE finance.transactions ALTER COLUMN amount TYPE NUMERIC(38,3);'
        ExpectedError = 'column inventory/type mismatch'
        VerifySql = "SELECT CASE WHEN (SELECT numeric_scale FROM information_schema.columns WHERE table_schema='finance' AND table_name='transactions' AND column_name='amount') = 3 THEN 't' ELSE 'f' END;"
    },
    [PSCustomObject]@{
        Name = 'incorrect default value'
        DatabaseName = 'finance_source'
        InitializeSchema = $true
        PrepareSql = $null
        DriftSql = "ALTER TABLE finance.customers ALTER COLUMN customer_status SET DEFAULT 'INACTIVE';"
        ExpectedError = 'incompatible default'
        VerifySql = "SELECT CASE WHEN POSITION('INACTIVE' IN (SELECT column_default FROM information_schema.columns WHERE table_schema='finance' AND table_name='customers' AND column_name='customer_status')) > 0 THEN 't' ELSE 'f' END;"
    },
    [PSCustomObject]@{
        Name = 'missing index'
        DatabaseName = 'finance_source'
        InitializeSchema = $true
        PrepareSql = $null
        DriftSql = 'DROP INDEX finance.ix_finance_transactions_source_revision;'
        ExpectedError = 'required index ix_finance_transactions_source_revision is missing'
        VerifySql = "SELECT CASE WHEN to_regclass('finance.ix_finance_transactions_source_revision') IS NULL THEN 't' ELSE 'f' END;"
    },
    [PSCustomObject]@{
        Name = 'disabled trigger'
        DatabaseName = 'finance_source'
        InitializeSchema = $true
        PrepareSql = $null
        DriftSql = 'ALTER TABLE finance.transactions DISABLE TRIGGER tr_finance_transactions_revision;'
        ExpectedError = 'trigger transactions.tr_finance_transactions_revision is incompatible'
        VerifySql = "SELECT CASE WHEN EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='finance.transactions'::regclass AND tgname='tr_finance_transactions_revision' AND tgenabled <> 'O') THEN 't' ELSE 'f' END;"
    },
    [PSCustomObject]@{
        Name = 'incompatible trigger definition'
        DatabaseName = 'finance_source'
        InitializeSchema = $true
        PrepareSql = $null
        DriftSql = 'DROP TRIGGER tr_finance_transactions_revision ON finance.transactions; CREATE TRIGGER tr_finance_transactions_revision BEFORE INSERT ON finance.transactions FOR EACH ROW EXECUTE FUNCTION finance.maintain_transaction_revision();'
        ExpectedError = 'trigger transactions.tr_finance_transactions_revision is incompatible'
        VerifySql = "SELECT CASE WHEN EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='finance.transactions'::regclass AND tgname='tr_finance_transactions_revision' AND tgtype <> 23 AND tgenabled='O') THEN 't' ELSE 'f' END;"
    },
    [PSCustomObject]@{
        Name = 'missing constraint'
        DatabaseName = 'finance_source'
        InitializeSchema = $true
        PrepareSql = $null
        DriftSql = 'ALTER TABLE finance.transactions DROP CONSTRAINT ck_finance_transactions_currency_code;'
        ExpectedError = 'source constraint count mismatch'
        VerifySql = "SELECT CASE WHEN NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid='finance.transactions'::regclass AND conname='ck_finance_transactions_currency_code') THEN 't' ELSE 'f' END;"
    },
    [PSCustomObject]@{
        Name = 'failed initialization rollback'
        DatabaseName = 'finance_source'
        InitializeSchema = $false
        PrepareSql = 'CREATE SCHEMA finance; CREATE TABLE finance.customers (customer_id UUID PRIMARY KEY, incompatible_marker TEXT);'
        DriftSql = $null
        ExpectedError = 'maintain_customer_updated_at is missing'
        VerifySql = "SELECT CASE WHEN to_regnamespace('finance') IS NOT NULL AND to_regclass('finance.accounts') IS NULL AND to_regclass('finance.transactions') IS NULL AND (SELECT COUNT(*) FROM information_schema.columns WHERE table_schema='finance' AND table_name='customers') = 2 AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='finance' AND table_name='customers' AND column_name='customer_id' AND data_type='uuid' AND is_nullable='NO') AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='finance' AND table_name='customers' AND column_name='incompatible_marker' AND data_type='text' AND is_nullable='YES') AND (SELECT COUNT(*) FROM pg_constraint WHERE conrelid='finance.customers'::regclass) = 1 AND EXISTS (SELECT 1 FROM pg_constraint c WHERE c.conrelid='finance.customers'::regclass AND c.contype='p' AND c.conkey=ARRAY[(SELECT attnum FROM pg_attribute WHERE attrelid='finance.customers'::regclass AND attname='customer_id')]) AND NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='finance.customers'::regclass AND NOT tgisinternal) AND NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='finance' AND p.proname IN ('maintain_customer_updated_at','maintain_account_updated_at','maintain_transaction_revision')) THEN 't' ELSE 'f' END;"
    }
)

foreach ($case in $cases) {
    Invoke-DriftCase -Case $case
}

Write-Host 'SUMMARY: all 10 isolated PostgreSQL 16 schema drift checks passed.'
