-- Offline fixture runner only; not a migration or a live-database test.
\set ON_ERROR_STOP on
DO $$
BEGIN
  IF current_database() !~ '^referral_test_[0-9a-f]{32}$' THEN
    RAISE EXCEPTION 'This test must only run in a database created by run_referral_tests.ps1';
  END IF;
END;
$$;
BEGIN;
-- Flush callbacks immediately for intermediate-state assertions in this fixture.
-- The runner separately tests overlapping transactions with deferred callbacks.
SET CONSTRAINTS ALL IMMEDIATE;
CREATE SCHEMA referral_test;
CREATE TABLE referral_test.results (name text NOT NULL, passed boolean NOT NULL);
GRANT USAGE ON SCHEMA referral_test TO authenticated, anon;
GRANT INSERT, SELECT ON referral_test.results TO authenticated, anon;
CREATE FUNCTION pg_temp.check_referral(p_name text, p_passed boolean)
RETURNS void LANGUAGE sql AS $$
  INSERT INTO referral_test.results VALUES (p_name, COALESCE(p_passed, false));
$$;

INSERT INTO auth.users (id, email, raw_user_meta_data)
SELECT ('ab000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid,
       'referral-member-' || n || '@example.test',
       jsonb_build_object('user_type', 'member', 'name', 'Synthetic', 'surname', 'Member ' || n)
FROM generate_series(1, 8) n;
UPDATE public.memberships SET role = 'admin'
WHERE user_id = 'ab000000-0000-0000-0000-000000000001';
UPDATE public.profiles SET role = 'admin'
WHERE id = 'ab000000-0000-0000-0000-000000000001';

SELECT set_config('request.jwt.claim.sub', 'ab000000-0000-0000-0000-000000000002', true);
SET LOCAL ROLE authenticated;
SELECT pg_temp.check_referral('A member cannot create a sales rep',
  public.admin_create_sales_rep('{"email":"forbidden@example.test","password":"Offline-only-123!","name":"Forbidden"}')->>'error' = 'admin_access_required');
RESET ROLE;

SELECT set_config('request.jwt.claim.sub', 'ab000000-0000-0000-0000-000000000001', true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE
  result jsonb;
BEGIN
  result := public.admin_create_sales_rep('{"email":"rep-one@example.test","password":"Offline-only-123!","name":"Synthetic","surname":"Rep One"}');
  IF result->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Cannot continue: admin rep creation failed: %', result;
  END IF;
  PERFORM pg_temp.check_referral('Admin receives the exact compact code without hyphens or padded digits',
    result->>'referral_code' = 'LLCSYNTHETIC1'
    AND EXISTS (SELECT 1 FROM public.sales_reps WHERE email = 'rep-one@example.test'
                AND referral_code = result->>'referral_code'));
  result := public.admin_create_sales_rep('{"email":"rep-two@example.test","password":"Offline-only-123!","name":"Synthetic","surname":"Rep Two"}');
  IF result->>'ok' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Cannot continue: second rep creation failed: %', result;
  END IF;
END;
$$;
SELECT pg_temp.check_referral('Admin creates two active reps with distinct codes',
  (SELECT count(*) = 2 AND count(DISTINCT referral_code) = 2 AND bool_and(is_active)
   FROM public.sales_reps));
RESET ROLE;
SELECT pg_temp.check_referral('Created reps have both profile and membership roles',
  (SELECT count(*) = 2 FROM public.sales_reps r
   JOIN public.profiles p ON p.id = r.user_id AND p.role = 'sales_rep'
   JOIN public.memberships m ON m.user_id = r.user_id AND m.role = 'sales_rep'));
SELECT pg_temp.check_referral('Reps with the same name get different numeric suffixes',
  (SELECT count(DISTINCT substring(referral_code FROM '[0-9]+$')) = 2
          AND bool_and(referral_code ~ '^LLCSYNTHETIC[1-9][0-9]{0,18}$')
   FROM public.sales_reps));
SELECT pg_temp.check_referral('The requested Thabo format has no separators or leading zeros',
  public.generate_sales_rep_referral_code(' Thabo ') = 'LLCTHABO3');
SELECT pg_temp.check_referral('Name codes handle punctuation and accented letters',
  public.generate_sales_rep_referral_code(' Anne-Marie ') ~ '^LLCANNEMARIE[1-9][0-9]{0,18}$'
  AND public.generate_sales_rep_referral_code(U&'Jos\00E9') ~ '^LLCJOSE[1-9][0-9]{0,18}$'
  AND public.generate_sales_rep_referral_code(U&'Stra\00DFe') ~ '^LLCSTRASSE[1-9][0-9]{0,18}$');
SELECT pg_temp.check_referral('Digits in names cannot collide with another reps numeric suffix',
  public.generate_sales_rep_referral_code('Thabo1') ~ '^LLCTHABO[1-9][0-9]{0,18}$');
SELECT pg_temp.check_referral('Non-Latin names retain their letters in referral codes',
  public.generate_sales_rep_referral_code(U&'\674E') ~ U&'^LLC\674E[1-9][0-9]{0,18}$');
DO $$
DECLARE
  rejected boolean := false;
BEGIN
  BEGIN
    PERFORM public.generate_sales_rep_referral_code('---123');
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'Sales rep name must contain a letter' THEN RAISE; END IF;
    rejected := true;
  END;
  PERFORM pg_temp.check_referral('Names without letters are rejected explicitly', rejected);
END;
$$;
SELECT pg_temp.check_referral('Created rep has an email login identity',
  EXISTS (SELECT 1 FROM auth.identities i JOIN public.sales_reps r ON r.user_id = i.user_id
          WHERE r.email = 'rep-one@example.test' AND i.provider = 'email'));

SELECT pg_temp.check_referral('Duplicate email does not create another account',
  public.admin_create_sales_rep('{"email":"REP-ONE@example.test","password":"Offline-only-123!","name":"Duplicate"}')->>'error' = 'email_already_exists'
  AND (SELECT count(*) = 2 FROM public.sales_reps));

ALTER TABLE public.profiles ADD CONSTRAINT referral_fixture_reject_name CHECK (name <> 'ForceRollback');
DO $$
DECLARE
  rejected boolean := false;
BEGIN
  BEGIN
    PERFORM public.admin_create_sales_rep('{"email":"rollback@example.test","password":"Offline-only-123!","name":"ForceRollback"}');
  EXCEPTION WHEN check_violation THEN
    rejected := true;
  END;
  PERFORM pg_temp.check_referral('Profile creation failure rolls back the entire auth account',
    rejected AND NOT EXISTS (SELECT 1 FROM auth.users WHERE email = 'rollback@example.test'));
END;
$$;
ALTER TABLE public.profiles DROP CONSTRAINT referral_fixture_reject_name;

SELECT set_config('request.jwt.claim.sub', (SELECT user_id::text FROM public.sales_reps WHERE email = 'rep-one@example.test'), true);
SET LOCAL ROLE authenticated;
SELECT pg_temp.check_referral('Rep sees only its own rep row',
  (SELECT count(*) = 1 AND min(email) = 'rep-one@example.test' FROM public.sales_reps));
SELECT pg_temp.check_referral('Rep cannot execute the internal commission helper',
  NOT has_function_privilege(current_user,
    'public.reconcile_member_referral(uuid)', 'EXECUTE'));
SELECT pg_temp.check_referral('Rep cannot write commission rows directly',
  NOT has_table_privilege(current_user, 'public.referral_commissions', 'INSERT'));
RESET ROLE;

SELECT set_config('request.jwt.claim.sub', 'ab000000-0000-0000-0000-000000000002', true);
-- Capture the code before switching to a member who cannot read the rep table.
SELECT set_config('referral_test.code', (SELECT referral_code FROM public.sales_reps WHERE email = 'rep-one@example.test'), true);
SELECT set_config('referral_test.other_code', (SELECT referral_code FROM public.sales_reps WHERE email = 'rep-two@example.test'), true);
SET LOCAL ROLE authenticated;
SELECT pg_temp.check_referral('Member can attach a valid referral',
  public.record_member_referral(current_setting('referral_test.code'))->>'ok' = 'true');
SELECT public.record_member_referral(current_setting('referral_test.other_code'));
RESET ROLE;
SELECT pg_temp.check_referral('A pending attribution cannot be reassigned to another rep',
  (SELECT code_used = current_setting('referral_test.code') FROM public.member_referrals
   WHERE referred_user_id = 'ab000000-0000-0000-0000-000000000002'));

-- Active access alone must never establish that money was received.
INSERT INTO public.subscriptions (user_id, plan_type, status, current_period_end)
VALUES ('ab000000-0000-0000-0000-000000000002', 'subscription', 'active', now() + interval '30 days');
INSERT INTO public.user_qr_codes (user_id, qr_code, is_active, expires_at)
VALUES ('ab000000-0000-0000-0000-000000000002', 'synthetic-unpaid', true, now() + interval '30 days');
SELECT pg_temp.check_referral('Active subscription and QR without verified payment stay pending',
  (SELECT status = 'pending' FROM public.member_referrals
   WHERE referred_user_id = 'ab000000-0000-0000-0000-000000000002'));

-- Payment before QR: no commission is visible until access is live.
SELECT set_config('request.jwt.claim.sub', 'ab000000-0000-0000-0000-000000000003', true);
SET LOCAL ROLE authenticated;
SELECT public.record_member_referral(current_setting('referral_test.code'));
RESET ROLE;
INSERT INTO public.subscriptions (user_id, plan_type, status, current_period_end)
VALUES ('ab000000-0000-0000-0000-000000000003', 'subscription', 'active', now() + interval '30 days');
INSERT INTO public.paystack_subscription_events
  (paystack_reference, user_id, event_type, amount_cents, occurred_at, outcome)
VALUES ('offline-legacy-one', 'ab000000-0000-0000-0000-000000000003', 'charge.success', 9900, now(), 'applied');
SELECT pg_temp.check_referral('Successful payment without a live QR has no commission row',
  NOT EXISTS (SELECT 1 FROM public.referral_commissions WHERE payment_reference = 'offline-legacy-one'));
INSERT INTO public.user_qr_codes (user_id, qr_code, is_active, expires_at)
VALUES ('ab000000-0000-0000-0000-000000000003', 'synthetic-paid', true, now() + interval '30 days');
SELECT pg_temp.check_referral('Payment followed by live QR converts the referral',
  (SELECT status = 'converted' FROM public.member_referrals
   WHERE referred_user_id = 'ab000000-0000-0000-0000-000000000003'));
UPDATE public.paystack_subscription_events SET outcome = 'applied' WHERE paystack_reference = 'offline-legacy-one';
SELECT pg_temp.check_referral('Legacy payment retries produce exactly one commission',
  (SELECT count(*) = 1 FROM public.referral_commissions WHERE payment_reference = 'offline-legacy-one'));
SELECT set_config('referral_test.converted_at',
  (SELECT converted_at::text FROM public.member_referrals
   WHERE referred_user_id = 'ab000000-0000-0000-0000-000000000003'), true);
INSERT INTO public.paystack_subscription_events
  (paystack_reference, user_id, event_type, amount_cents, occurred_at, outcome)
VALUES ('offline-legacy-renewal', 'ab000000-0000-0000-0000-000000000003', 'subscription.charge', 9900, now(), 'applied');
SELECT pg_temp.check_referral('Renewal counts once without changing the original conversion',
  (SELECT count(*) = 2 FROM public.referral_commissions
   WHERE referred_user_id = 'ab000000-0000-0000-0000-000000000003')
  AND (SELECT converted_at = current_setting('referral_test.converted_at')::timestamptz
       FROM public.member_referrals WHERE referred_user_id = 'ab000000-0000-0000-0000-000000000003'));
SET LOCAL ROLE authenticated;
SELECT pg_temp.check_referral('Attribution retry succeeds after payment and conversion',
  public.record_member_referral(current_setting('referral_test.code'))->>'ok' = 'true');
RESET ROLE;

-- QR before final payment: conversion must also work in this event order.
SELECT set_config('request.jwt.claim.sub', 'ab000000-0000-0000-0000-000000000004', true);
SET LOCAL ROLE authenticated;
SELECT public.record_member_referral(current_setting('referral_test.code'));
RESET ROLE;
INSERT INTO public.subscriptions (user_id, plan_type, status, current_period_end)
VALUES ('ab000000-0000-0000-0000-000000000004', 'subscription', 'inactive', now() + interval '30 days');
INSERT INTO public.user_qr_codes (user_id, qr_code, is_active, expires_at)
VALUES ('ab000000-0000-0000-0000-000000000004', 'synthetic-server', true, now() + interval '30 days');
UPDATE public.subscriptions SET status = 'active'
WHERE user_id = 'ab000000-0000-0000-0000-000000000004';
INSERT INTO public.subscription_billing_cycles
  (subscription_id, user_id, cycle_number, reference, amount_cents, purpose, state, paid_at)
SELECT id, user_id, 0, 'offline-server-one', 9900, 'subscription', 'paid', now()
FROM public.subscriptions WHERE user_id = 'ab000000-0000-0000-0000-000000000004';
SELECT pg_temp.check_referral('QR followed by verified server payment converts the referral',
  (SELECT status = 'converted' FROM public.member_referrals
   WHERE referred_user_id = 'ab000000-0000-0000-0000-000000000004'));
UPDATE public.subscription_billing_cycles SET state = 'paid' WHERE reference = 'offline-server-one';
SELECT pg_temp.check_referral('Server payment retries produce exactly one commission',
  (SELECT count(*) = 1 FROM public.referral_commissions WHERE payment_reference = 'offline-server-one'));
INSERT INTO public.paystack_subscription_events
  (paystack_reference, user_id, event_type, amount_cents, occurred_at, outcome)
VALUES ('offline-server-one', 'ab000000-0000-0000-0000-000000000004', 'charge.success', 9900, now(), 'applied');
SELECT pg_temp.check_referral('A payment observed by both ledgers is not counted twice',
  (SELECT count(*) = 1 FROM public.referral_commissions WHERE payment_reference = 'offline-server-one'));

-- Failed provider events must not count.
SELECT set_config('request.jwt.claim.sub', 'ab000000-0000-0000-0000-000000000005', true);
SET LOCAL ROLE authenticated;
SELECT public.record_member_referral(current_setting('referral_test.code'));
RESET ROLE;
INSERT INTO public.paystack_subscription_events
  (paystack_reference, user_id, event_type, amount_cents, outcome)
VALUES ('offline-failed', 'ab000000-0000-0000-0000-000000000005', 'charge.failed', 9900, 'ignored');
SELECT pg_temp.check_referral('Failed payment stays pending and creates no commission',
  (SELECT status = 'pending' FROM public.member_referrals
   WHERE referred_user_id = 'ab000000-0000-0000-0000-000000000005')
  AND NOT EXISTS (SELECT 1 FROM public.referral_commissions WHERE payment_reference = 'offline-failed'));

SELECT set_config('request.jwt.claim.sub', 'ab000000-0000-0000-0000-000000000006', true);
SET LOCAL ROLE authenticated;
SELECT public.record_member_referral(current_setting('referral_test.code'));
RESET ROLE;
INSERT INTO public.subscriptions (user_id, plan_type, status, current_period_end)
VALUES ('ab000000-0000-0000-0000-000000000006', 'subscription', 'inactive', now() + interval '30 days');
INSERT INTO public.paystack_subscription_events
  (paystack_reference, user_id, event_type, amount_cents, occurred_at, outcome)
VALUES ('offline-subscription-last', 'ab000000-0000-0000-0000-000000000006', 'charge.success', 9900, now(), 'applied');
INSERT INTO public.user_qr_codes (user_id, qr_code, is_active, expires_at)
VALUES ('ab000000-0000-0000-0000-000000000006', 'synthetic-expired', false, now() - interval '1 day');
UPDATE public.subscriptions SET status = 'active'
WHERE user_id = 'ab000000-0000-0000-0000-000000000006';
SELECT pg_temp.check_referral('Inactive QR blocks conversion even after verified payment',
  (SELECT status = 'pending' FROM public.member_referrals
   WHERE referred_user_id = 'ab000000-0000-0000-0000-000000000006'));
UPDATE public.user_qr_codes SET is_active = true
WHERE user_id = 'ab000000-0000-0000-0000-000000000006';
SELECT pg_temp.check_referral('Expired QR blocks conversion even after verified payment',
  (SELECT status = 'pending' FROM public.member_referrals
   WHERE referred_user_id = 'ab000000-0000-0000-0000-000000000006'));
UPDATE public.subscriptions SET status = 'inactive'
WHERE user_id = 'ab000000-0000-0000-0000-000000000006';
UPDATE public.user_qr_codes SET expires_at = now() + interval '30 days'
WHERE user_id = 'ab000000-0000-0000-0000-000000000006';
SELECT pg_temp.check_referral('Inactive subscription blocks conversion despite payment and live QR',
  (SELECT status = 'pending' FROM public.member_referrals
   WHERE referred_user_id = 'ab000000-0000-0000-0000-000000000006'));
UPDATE public.subscriptions SET status = 'active'
WHERE user_id = 'ab000000-0000-0000-0000-000000000006';
SELECT pg_temp.check_referral('Subscription activation arriving last completes conversion',
  (SELECT status = 'converted' FROM public.member_referrals
   WHERE referred_user_id = 'ab000000-0000-0000-0000-000000000006'));

SELECT set_config('request.jwt.claim.sub', 'ab000000-0000-0000-0000-000000000007', true);
SET LOCAL ROLE authenticated;
SELECT public.record_member_referral(current_setting('referral_test.code'));
RESET ROLE;
INSERT INTO public.subscriptions (user_id, plan_type, status, current_period_end)
VALUES ('ab000000-0000-0000-0000-000000000007', 'subscription', 'active', now() + interval '30 days');
INSERT INTO public.user_qr_codes (user_id, qr_code, is_active, expires_at)
VALUES ('ab000000-0000-0000-0000-000000000007', 'synthetic-invalid-payments', true, now() + interval '30 days');
INSERT INTO public.paystack_subscription_events
  (paystack_reference, user_id, event_type, amount_cents, occurred_at, outcome)
VALUES
  ('offline-zero', 'ab000000-0000-0000-0000-000000000007', 'charge.success', 0, now(), 'applied'),
  ('offline-undated', 'ab000000-0000-0000-0000-000000000007', 'charge.success', 9900, NULL, 'applied'),
  ('offline-historical', 'ab000000-0000-0000-0000-000000000007', 'charge.success', 9900, now() - interval '1 day', 'applied');
SELECT pg_temp.check_referral('Zero, undated and pre-attribution payments cannot convert or earn commission',
  (SELECT status = 'pending' FROM public.member_referrals
   WHERE referred_user_id = 'ab000000-0000-0000-0000-000000000007')
  AND NOT EXISTS (SELECT 1 FROM public.referral_commissions
                  WHERE referred_user_id = 'ab000000-0000-0000-0000-000000000007'));

INSERT INTO public.subscriptions (user_id, plan_type, status, current_period_end)
VALUES ('ab000000-0000-0000-0000-000000000008', 'subscription', 'expired', now() - interval '1 day');
INSERT INTO public.paystack_subscription_events
  (paystack_reference, user_id, event_type, amount_cents, occurred_at, outcome)
VALUES ('offline-existing-member', 'ab000000-0000-0000-0000-000000000008',
        'charge.success', 9900, now() - interval '31 days', 'applied');
SELECT set_config('request.jwt.claim.sub', 'ab000000-0000-0000-0000-000000000008', true);
SET LOCAL ROLE authenticated;
SELECT pg_temp.check_referral('Previously paid expired members cannot be claimed as new referrals',
  public.record_member_referral(current_setting('referral_test.code'))->>'reason' = 'existing_member');
RESET ROLE;
INSERT INTO auth.users (id, email, raw_user_meta_data)
VALUES ('ab000000-0000-0000-0000-000000000010', 'legacy-rep@example.test', '{"user_type":"member"}'),
       ('ab000000-0000-0000-0000-000000000011', 'named-rep@example.test', '{"user_type":"member"}'),
       ('ab000000-0000-0000-0000-000000000012', 'overlap-rep@example.test', '{"user_type":"member"}');
UPDATE public.profiles SET role = 'sales_rep'
WHERE id IN ('ab000000-0000-0000-0000-000000000010', 'ab000000-0000-0000-0000-000000000011', 'ab000000-0000-0000-0000-000000000012');
UPDATE public.memberships SET role = 'sales_rep'
WHERE user_id IN ('ab000000-0000-0000-0000-000000000010', 'ab000000-0000-0000-0000-000000000011', 'ab000000-0000-0000-0000-000000000012');
INSERT INTO public.sales_reps (user_id, full_name, email, referral_code)
VALUES ('ab000000-0000-0000-0000-000000000010', 'Legacy Rep', 'legacy-rep@example.test', 'LL234ABC'),
       ('ab000000-0000-0000-0000-000000000011', 'Named Rep', 'named-rep@example.test', 'LL-NAMED-000123'),
       ('ab000000-0000-0000-0000-000000000012', 'Overlap Rep', 'overlap-rep@example.test', 'LLCABC23');
SELECT setval('public.sales_rep_referral_number_seq', 22, true);
SELECT pg_temp.check_referral('Compact generation skips existing legacy codes without renaming them',
  public.generate_sales_rep_referral_code('ABC') = 'LLCABC24'
  AND EXISTS (SELECT 1 FROM public.sales_reps WHERE email = 'overlap-rep@example.test' AND referral_code = 'LLCABC23'));
SELECT setval('public.sales_rep_referral_number_seq', 999999, true);
SELECT pg_temp.check_referral('Numbers grow beyond six digits without truncation',
  public.generate_sales_rep_referral_code('Thabo') = 'LLCTHABO1000000');
SET LOCAL ROLE anon;
SELECT pg_temp.check_referral('Legacy random, hyphenated and compact codes remain valid for signup',
  public.validate_referral_code('ll234abc')->>'valid' = 'true'
  AND public.validate_referral_code('ll-named-000123')->>'valid' = 'true'
  AND public.validate_referral_code(lower(current_setting('referral_test.code')))->>'valid' = 'true');
RESET ROLE;
COMMIT;

SELECT CASE WHEN passed THEN 'PASS' ELSE 'FAIL' END AS result, name
FROM referral_test.results;
SELECT count(*) FILTER (WHERE passed) AS passed, count(*) FILTER (WHERE NOT passed) AS failed
FROM referral_test.results;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM referral_test.results WHERE NOT passed) THEN
    RAISE EXCEPTION 'Referral behavior tests failed; see FAIL rows above. Do not deploy.';
  END IF;
END;
$$;
