$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$container = 'local-lekker-referral-tests'
$volume = 'local-lekker-referral-tests-data'
$label = 'locallekker.test-purpose=sales-rep-referrals'
$image = 'public.ecr.aws/supabase/postgres:17.6.1.106'
$authImage = 'public.ecr.aws/supabase/gotrue:v2.189.0'

function Invoke-Docker {
    param([string[]]$Arguments)
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & docker @Arguments
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousPreference
    }
    if ($code -ne 0) { throw "Docker command failed: $($Arguments[0])" }
}

function Invoke-Sql {
    param([string]$Sql)
    $command = 'export PGPASSWORD=$POSTGRES_PASSWORD; exec psql -w -X -U supabase_admin -d ' +
        $script:database + ' -q -v ON_ERROR_STOP=1'
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $Sql | & docker exec -i $container sh -c $command
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousPreference
    }
    if ($code -ne 0) { throw 'Isolated database SQL failed' }
}

function Invoke-SqlFile {
    param([string]$RelativePath)
    Invoke-Sql ([IO.File]::ReadAllText((Join-Path $root $RelativePath)))
}

function Get-TableDefinition {
    param([string]$Migration, [string]$Table)
    $sql = [IO.File]::ReadAllText((Join-Path $root "supabase\migrations\$Migration"))
    $pattern = '(?ms)^CREATE TABLE (?:IF NOT EXISTS )?public\.' + [regex]::Escape($Table) + ' \([\s\S]*?^\);'
    $matches = [regex]::Matches($sql, $pattern)
    if ($matches.Count -ne 1) { throw "Expected one canonical definition for $Table" }
    return $matches[0].Value
}

function Test-ConcurrentCallbacks {
    Invoke-Sql @'
INSERT INTO auth.users (id, email, raw_user_meta_data)
VALUES ('ab000000-0000-0000-0000-000000000009', 'concurrent@example.test', '{"user_type":"member"}');
SELECT set_config('request.jwt.claim.sub', 'ab000000-0000-0000-0000-000000000009', false);
SELECT public.record_member_referral((SELECT referral_code FROM public.sales_reps WHERE email = 'rep-one@example.test'));
INSERT INTO public.subscriptions (user_id, plan_type, status, current_period_end)
VALUES ('ab000000-0000-0000-0000-000000000009', 'subscription', 'active', now() + interval '30 days');
INSERT INTO public.user_qr_codes (user_id, qr_code, is_active, expires_at)
VALUES ('ab000000-0000-0000-0000-000000000009', 'synthetic-concurrent', true, now() + interval '30 days');
'@
    $application = 'referral_overlap_' + [guid]::NewGuid().ToString('N').Substring(0, 12)
    $sql = @"
SET application_name = '$application';
BEGIN;
SET LOCAL statement_timeout = '10s';
INSERT INTO public.paystack_subscription_events
  (paystack_reference, user_id, event_type, amount_cents, occurred_at, outcome)
VALUES ('offline-concurrent', 'ab000000-0000-0000-0000-000000000009', 'charge.success', 9900, now(), 'applied');
SELECT pg_sleep(4);
UPDATE public.user_qr_codes SET expires_at = now() + interval '30 days'
WHERE user_id = 'ab000000-0000-0000-0000-000000000009';
COMMIT;
"@
    $job = Start-Job -ArgumentList $container, $database, $sql -ScriptBlock {
        param($containerName, $databaseName, $sql)
        $command = 'export PGPASSWORD=$POSTGRES_PASSWORD; exec psql -w -X -U supabase_admin -d ' +
            $databaseName + ' -q -v ON_ERROR_STOP=1'
        $sql | & docker exec -i $containerName sh -c $command
        if ($LASTEXITCODE -ne 0) { throw 'Concurrent payment transaction failed' }
    }
    try {
        $sleeping = $false
        for ($i = 0; $i -lt 30; $i++) {
            $activity = Invoke-Sql "SELECT wait_event FROM pg_stat_activity WHERE application_name = '$application';"
            if (($activity -join '') -match 'PgSleep') { $sleeping = $true; break }
            Start-Sleep -Milliseconds 100
        }
        if (-not $sleeping) { throw 'Could not synchronize the overlapping payment and QR test' }
        Invoke-Sql @'
SET statement_timeout = '10s';
UPDATE public.user_qr_codes SET qr_code = 'synthetic-concurrent-refresh'
WHERE user_id = 'ab000000-0000-0000-0000-000000000009';
'@
        if (-not (Wait-Job $job -Timeout 20)) { throw 'Concurrent payment test timed out' }
        Receive-Job $job -ErrorAction Stop | Out-Null
        Invoke-Sql @'
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.member_referrals
      WHERE referred_user_id = 'ab000000-0000-0000-0000-000000000009' AND status = 'converted')
     OR (SELECT count(*) FROM public.referral_commissions WHERE payment_reference = 'offline-concurrent') <> 1 THEN
    RAISE EXCEPTION 'Concurrent callbacks lost or duplicated the referral payment';
  END IF;
END;
$$;
INSERT INTO referral_test.results VALUES ('Overlapping payment and QR transactions convert without deadlock', true);
'@
        Write-Output 'PASS: overlapping payment and QR transactions completed without deadlock.'
    } finally {
        if ($job.State -eq 'Running') { Stop-Job $job }
        Remove-Job $job
    }
}

function Test-RepSignIn {
    $previousUrl = $env:GOTRUE_DB_DATABASE_URL
    $previousSecret = $env:GOTRUE_JWT_SECRET
    $authContainer = $null
    try {
        $env:GOTRUE_DB_DATABASE_URL = "postgres://supabase_auth_admin:${localPassword}@127.0.0.1:5432/${database}?sslmode=disable"
        $env:GOTRUE_JWT_SECRET = [guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')
        $authContainer = Invoke-Docker @('run', '-d', '--label', $label,
            '--network', "container:$container", '-e', 'GOTRUE_DB_DATABASE_URL',
            '-e', 'GOTRUE_DB_DRIVER=postgres', '-e', 'GOTRUE_JWT_SECRET',
            '-e', 'API_EXTERNAL_URL=http://127.0.0.1:9999', '-e', 'GOTRUE_SITE_URL=http://127.0.0.1',
            '-e', 'GOTRUE_API_HOST=127.0.0.1', '-e', 'GOTRUE_API_PORT=9999',
            '-e', 'GOTRUE_JWT_AUD=authenticated', '-e', 'GOTRUE_JWT_DEFAULT_GROUP_NAME=authenticated',
            '-e', 'GOTRUE_EXTERNAL_EMAIL_ENABLED=true', '-e', 'GOTRUE_DISABLE_SIGNUP=true',
            $authImage)
        $healthy = $false
        for ($i = 0; $i -lt 30; $i++) {
            $previousPreference = $ErrorActionPreference
            try {
                $ErrorActionPreference = 'Continue'
                & docker exec $container curl -fsS --max-time 2 http://127.0.0.1:9999/health 2>$null | Out-Null
                $healthCode = $LASTEXITCODE
            } finally {
                $ErrorActionPreference = $previousPreference
            }
            if ($healthCode -eq 0) { $healthy = $true; break }
            $running = Invoke-Docker @('inspect', $authContainer, '--format', '{{.State.Running}}')
            if ($running -ne 'true') { break }
            Start-Sleep -Seconds 1
        }
        if (-not $healthy) {
            Invoke-Docker @('logs', '--tail', '8', $authContainer)
            throw 'Offline Auth service did not become ready'
        }
        # Never print the response: even synthetic sign-ins produce access tokens.
        $payload = '{"email":"rep-one@example.test","password":"Offline-only-123!"}'
        $response = $payload | & docker exec -i $container curl -fsS --max-time 10 `
            -H 'Content-Type: application/json' --data-binary '@-' `
            'http://127.0.0.1:9999/token?grant_type=password'
        if ($LASTEXITCODE -ne 0) { throw 'Synthetic rep password sign-in failed' }
        $login = ($response -join "`n") | ConvertFrom-Json
        if ($login.user.email -ne 'rep-one@example.test' -or -not $login.access_token) {
            throw 'Synthetic rep sign-in returned an unexpected account or no access token'
        }
        Invoke-Sql "INSERT INTO referral_test.results VALUES ('Created rep can sign in through Supabase Auth', true);"
        Write-Output 'PASS: created sales rep signed in through the offline Supabase Auth service.'
    } finally {
        if ($authContainer) {
            Invoke-Docker @('stop', $authContainer) | Out-Null
            Invoke-Docker @('rm', $authContainer) | Out-Null
        }
        $env:GOTRUE_DB_DATABASE_URL = $previousUrl
        $env:GOTRUE_JWT_SECRET = $previousSecret
    }
}

Invoke-Docker @('image', 'inspect', $image, '--format', '{{.Id}}') | Out-Null
Invoke-Docker @('image', 'inspect', $authImage, '--format', '{{.Id}}') | Out-Null
$existing = & docker container ls -a --filter "name=^/$container$" --format '{{.Names}}'
if ($LASTEXITCODE -ne 0) { throw 'Could not inspect Docker containers' }
if ($existing) {
    $labels = (Invoke-Docker @('inspect', $container, '--format', '{{json .Config.Labels}}')) | ConvertFrom-Json
    $owner = $labels.'locallekker.test-purpose'
    if ($owner -ne 'sales-rep-referrals') { throw 'Existing container is not owned by this test runner' }
    $mode = Invoke-Docker @('inspect', $container, '--format', '{{.HostConfig.NetworkMode}}')
    $ports = Invoke-Docker @('inspect', $container, '--format', '{{json .HostConfig.PortBindings}}')
    $mount = Invoke-Docker @('inspect', $container, '--format', '{{range .Mounts}}{{.Name}}{{end}}')
    if ($mode -ne 'none' -or $ports -notin @('null', '{}') -or $mount -ne $volume) {
        throw 'Existing test container does not match the offline isolation settings'
    }
    Invoke-Docker @('start', $container) | Out-Null
} else {
    $existingVolume = & docker volume ls --filter "name=^$volume$" --format '{{.Name}}'
    if ($LASTEXITCODE -ne 0) { throw 'Could not inspect Docker volumes' }
    if ($existingVolume) {
        $labels = (Invoke-Docker @('volume', 'inspect', $volume, '--format', '{{json .Labels}}')) | ConvertFrom-Json
        $owner = $labels.'locallekker.test-purpose'
        if ($owner -ne 'sales-rep-referrals') { throw 'Existing volume is not owned by this test runner' }
    } else {
        Invoke-Docker @('volume', 'create', '--label', $label, $volume) | Out-Null
    }
    $previousPostgresPassword = $env:POSTGRES_PASSWORD
    $env:POSTGRES_PASSWORD = [guid]::NewGuid().ToString('N')
    try {
        Invoke-Docker @('run', '-d', '--name', $container, '--label', $label,
            '--network', 'none', '--mount', "type=volume,source=$volume,target=/var/lib/postgresql/data",
            '-e', 'POSTGRES_PASSWORD', $image) | Out-Null
    } finally {
        $env:POSTGRES_PASSWORD = $previousPostgresPassword
    }
}

$ready = $false
for ($i = 0; $i -lt 90; $i++) {
    & docker exec $container pg_isready -h 127.0.0.1 -U postgres 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) {
        $ready = $true
        break
    }
    Start-Sleep -Seconds 2
}
if (-not $ready) { throw 'Offline database did not become ready' }

# The auth migration process shares the database's network namespace: no egress or host ports.
$localPassword = [guid]::NewGuid().ToString('N')
$script:database = 'postgres'
Invoke-Sql "ALTER ROLE supabase_auth_admin PASSWORD '$localPassword';"
$previousAuthDatabaseUrl = $env:GOTRUE_DB_DATABASE_URL
$previousAuthJwtSecret = $env:GOTRUE_JWT_SECRET
$env:GOTRUE_DB_DATABASE_URL = "postgres://supabase_auth_admin:${localPassword}@127.0.0.1:5432/postgres?sslmode=disable"
$env:GOTRUE_JWT_SECRET = [guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')
try {
    Invoke-Docker @('run', '--rm', '--network', "container:$container",
        '-e', 'GOTRUE_DB_DATABASE_URL', '-e', 'GOTRUE_DB_DRIVER=postgres',
        '-e', 'API_EXTERNAL_URL=http://127.0.0.1:9999', '-e', 'GOTRUE_SITE_URL=http://127.0.0.1',
        '-e', 'GOTRUE_JWT_SECRET',
        $authImage, 'auth', 'migrate') | Out-Null
} finally {
    $env:GOTRUE_DB_DATABASE_URL = $previousAuthDatabaseUrl
    $env:GOTRUE_JWT_SECRET = $previousAuthJwtSecret
}

$name = 'referral_test_' + [guid]::NewGuid().ToString('N')
$script:database = 'postgres'
Invoke-Sql "CREATE DATABASE $name TEMPLATE template0;"
$authSchema = Invoke-Docker @('exec', $container, 'sh', '-c',
    'export PGPASSWORD=$POSTGRES_PASSWORD; exec pg_dump -U supabase_admin -d postgres --schema-only --schema=auth')
$authHistory = Invoke-Docker @('exec', $container, 'sh', '-c',
    'export PGPASSWORD=$POSTGRES_PASSWORD; exec pg_dump -U supabase_admin -d postgres --data-only --table=auth.schema_migrations')
$script:database = $name
Write-Output "Offline test database: $database (container: $container)"
Invoke-Sql 'CREATE SCHEMA extensions; CREATE EXTENSION pgcrypto WITH SCHEMA extensions; CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA extensions;'
Invoke-Sql ($authSchema -join "`n")
Invoke-Sql ($authHistory -join "`n")
Invoke-SqlFile 'supabase\migrations\20251013223100_deploy_comprehensive_schema.sql'
Invoke-Sql 'ALTER TABLE public.profiles ADD COLUMN admin_created boolean DEFAULT false, ADD COLUMN password_set boolean DEFAULT true;'
Invoke-SqlFile 'supabase\migrations\20260105000000_fix_member_signup_trigger.sql'
Invoke-Sql 'CREATE TRIGGER trigger_automatic_role_assignment AFTER INSERT ON auth.users FOR EACH ROW EXECUTE FUNCTION public.handle_new_user_role_assignment();'
Invoke-SqlFile 'supabase\migrations\20260628000000_fix_role_resolution_rls_recursion.sql'
Invoke-Sql (Get-TableDefinition '20261103090000_idempotent_subscription_billing.sql' 'paystack_subscription_events')
Invoke-Sql (Get-TableDefinition '20261104100000_server_owned_subscription_billing.sql' 'subscription_billing_cycles')
Invoke-SqlFile 'supabase\migrations\20261207120000_sales_rep_referrals.sql'
Invoke-SqlFile 'supabase\migrations\20261208110000_named_sales_rep_referral_codes.sql'
Invoke-SqlFile 'supabase\migrations\20261208123000_short_sales_rep_referral_codes.sql'
try {
    Invoke-SqlFile 'supabase\tests\sales_rep_referrals.sql'
    Test-ConcurrentCallbacks
    Test-RepSignIn
} finally {
    Write-Output "Offline database retained for inspection: $database"
    Write-Output "No published ports or network access. Stop with: docker stop $container"
}
Write-Output "Tests passed. Offline database retained: $database"
