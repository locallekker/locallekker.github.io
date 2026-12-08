-- Disposable database only. No provider requests are made.
BEGIN;
SELECT '1..1' AS tap;
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);
INSERT INTO auth.users(id, email, raw_user_meta_data)
VALUES ('bc200000-0000-0000-0000-000000000001', 'renewal-safety@example.test', '{"role":"member"}'),
       ('bc200000-0000-0000-0000-000000000002', 'renewal-admin@example.test', '{"role":"admin"}');
INSERT INTO public.profiles(id, email, name, surname, role, is_deactivated)
VALUES ('bc200000-0000-0000-0000-000000000001', 'renewal-safety@example.test', 'Safety', 'Fixture', 'member', false),
       ('bc200000-0000-0000-0000-000000000002', 'renewal-admin@example.test', 'Admin', 'Fixture', 'admin', false)
ON CONFLICT (id) DO UPDATE SET is_deactivated = false;

DO $$
DECLARE
  v_user uuid := 'bc200000-0000-0000-0000-000000000001';
  v_sub uuid;
  v_promo uuid := gen_random_uuid();
  v_participant uuid := gen_random_uuid();
  v_cycle uuid := gen_random_uuid();
  v_intro uuid := gen_random_uuid();
  v_progress jsonb;
BEGIN
  INSERT INTO public.promotions(id, name, free_months, is_intro_campaign, is_active)
  VALUES (v_promo, 'Safety fixture', 2, true, true);
  INSERT INTO public.promotion_participant_emails(id, promotion_id, email, is_claimed, claimed_by)
  VALUES (v_participant, v_promo, 'renewal-safety@example.test', true, v_user);
  INSERT INTO public.subscriptions(user_id, plan_type, status, auto_renew,
    current_period_start, current_period_end, renewal_charge_cents, billing_owner, billing_cycle_number)
  VALUES (v_user, 'subscription', 'active', true, now() - INTERVAL '1 month',
    now() - INTERVAL '1 minute', 9900, 'migration_pending', 1)
  RETURNING id INTO v_sub;

  UPDATE public.profiles SET is_deactivated = true WHERE id = v_user;
  IF public.claim_subscription_renewal(v_sub) THEN RAISE EXCEPTION 'Deactivated member passed legacy claim'; END IF;
  UPDATE public.profiles SET is_deactivated = false WHERE id = v_user;
  IF NOT public.claim_subscription_renewal(v_sub) THEN RAISE EXCEPTION 'Active legacy renewal was blocked'; END IF;
  UPDATE public.subscriptions SET renewal_in_progress_at = NULL, plan_type = 'promotion_intro' WHERE id = v_sub;
  IF public.claim_subscription_renewal(v_sub) THEN RAISE EXCEPTION 'Unverified legacy promotion was charged'; END IF;
  IF has_function_privilege('authenticated', 'public.subscription_promotion_progress(uuid,timestamptz)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Member can inspect arbitrary promotion progress';
  END IF;
  BEGIN
    PERFORM public.get_admin_member_promotion_progress();
    RAISE EXCEPTION 'Non-admin accessed promotion progress';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'Not authorized' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM public.review_subscription_promotion(v_sub, now() - INTERVAL '3 months',
      now() - INTERVAL '1 month', 2, false, 'Verified fixture evidence');
    RAISE EXCEPTION 'Non-admin reviewed promotion';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'Not authorized' THEN RAISE; END IF;
  END;
  PERFORM set_config('request.jwt.claims', '{"role":"authenticated","sub":"bc200000-0000-0000-0000-000000000002"}', true);
  BEGIN
    PERFORM public.review_subscription_promotion(v_sub, now() - INTERVAL '1 month',
      now(), 2, false, 'Verified fixture evidence');
    RAISE EXCEPTION 'Shortened review accepted';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'Verified free period cannot be shorter than the recorded entitlement' THEN RAISE; END IF;
  END;
  PERFORM public.review_subscription_promotion(v_sub, now() - INTERVAL '1 month',
    now() + INTERVAL '1 month', 2, false, 'Verified fixture evidence');
  IF NOT EXISTS (SELECT 1 FROM public.subscription_promotion_reviews WHERE subscription_id = v_sub
    AND reviewed_by = 'bc200000-0000-0000-0000-000000000002') THEN
    RAISE EXCEPTION 'Promotion review was not audited';
  END IF;
  BEGIN
    PERFORM public.review_subscription_promotion(v_sub, now() - INTERVAL '3 months',
      now() - INTERVAL '1 month', 2, false, 'Verified fixture evidence');
    RAISE EXCEPTION 'Verified review overwritten';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'Promotion does not require review' THEN RAISE; END IF;
  END;
  PERFORM set_config('request.jwt.claims', '{"role":"service_role"}', true);
  IF public.claim_subscription_renewal(v_sub) THEN RAISE EXCEPTION 'Reviewed free period was charged'; END IF;
  UPDATE public.subscription_promotion_reviews
    SET period_start = now() - INTERVAL '3 months', period_end = now() - INTERVAL '1 month'
    WHERE subscription_id = v_sub;
  IF public.claim_subscription_renewal(v_sub) THEN
    RAISE EXCEPTION 'Reviewed legacy promotion charged without provider reconciliation';
  END IF;
  DELETE FROM public.subscription_promotion_reviews WHERE subscription_id = v_sub;

  UPDATE public.subscriptions SET billing_owner = 'server', plan_type = 'subscription' WHERE id = v_sub;
  INSERT INTO public.subscription_billing_cycles(id, subscription_id, user_id, cycle_number, reference,
    amount_cents, purpose, state)
  VALUES (v_cycle, v_sub, v_user, 1, 'll-sub-safety-ready', 9900, 'subscription_renewal', 'ready');
  UPDATE public.profiles SET is_deactivated = true WHERE id = v_user;
  IF public.claim_subscription_billing(v_cycle, true) THEN RAISE EXCEPTION 'Deactivated member passed server claim'; END IF;
  UPDATE public.profiles SET is_deactivated = false WHERE id = v_user;
  UPDATE public.subscriptions SET current_period_end = now() + INTERVAL '30 minutes' WHERE id = v_sub;
  IF public.claim_subscription_billing(v_cycle, true) THEN RAISE EXCEPTION 'Renewal charged before due'; END IF;

  UPDATE public.subscriptions SET plan_type = 'promotion_intro', promotion_id = v_promo,
    promo_participant_id = v_participant, intro_charge_reference = 'll-sub-safety-intro',
    current_period_end = now() - INTERVAL '1 month',
    free_period_end = now() + INTERVAL '1 month' WHERE id = v_sub;
  INSERT INTO public.subscription_billing_cycles(id, subscription_id, user_id, cycle_number, reference,
    amount_cents, purpose, state, free_months, lifetime, promotion_id, participant_id, paid_at)
  VALUES (v_intro, v_sub, v_user, 0, 'll-sub-safety-intro', 100, 'promotion_intro', 'submitting', 2,
    false, v_promo, v_participant, now() - INTERVAL '2 months');
  UPDATE public.subscription_billing_cycles SET state = 'paid' WHERE id = v_intro;
  UPDATE public.subscriptions SET current_period_end = now() - INTERVAL '1 minute' WHERE id = v_sub;
  v_progress := public.subscription_promotion_progress(v_sub, now());
  IF v_progress->>'state' <> 'free_period' OR (v_progress->>'months_elapsed')::integer <> 1
     OR (v_progress->>'months_total')::integer <> 2 THEN
    RAISE EXCEPTION 'Incorrect free month progress: %', v_progress;
  END IF;
  PERFORM set_config('request.jwt.claims', '{"role":"authenticated","sub":"bc200000-0000-0000-0000-000000000002"}', true);
  IF NOT EXISTS (
    SELECT 1 FROM public.get_admin_member_promotion_progress() p
    WHERE p.user_id = v_user AND p.progress->>'state' = 'free_period'
      AND (p.progress->>'months_elapsed')::integer = 1
  ) THEN RAISE EXCEPTION 'Administrator cannot see promotion progress'; END IF;
  PERFORM set_config('request.jwt.claims', '{"role":"service_role"}', true);
  IF public.claim_subscription_billing(v_cycle, true) THEN RAISE EXCEPTION 'Free period was charged'; END IF;
  UPDATE public.subscriptions SET billing_owner = 'migration_pending' WHERE id = v_sub;
  IF public.claim_subscription_renewal(v_sub) THEN RAISE EXCEPTION 'Legacy renewal charged during free period'; END IF;
  UPDATE public.subscriptions SET billing_owner = 'server' WHERE id = v_sub;
  UPDATE public.subscriptions SET free_period_end = now() - INTERVAL '1 day' WHERE id = v_sub;
  IF public.claim_subscription_billing(v_cycle, true) THEN RAISE EXCEPTION 'Shortened free period was charged'; END IF;
  UPDATE public.subscription_billing_cycles SET paid_at = '2024-01-31 10:00:00+00',
    promotion_period_start = '2024-01-31 10:00:00+00', free_months = 3 WHERE id = v_intro;
  UPDATE public.subscriptions SET free_period_end = '2024-04-30 10:00:00+00' WHERE id = v_sub;
  v_progress := public.subscription_promotion_progress(v_sub, '2024-02-28 10:00:00+00');
  IF (v_progress->>'months_elapsed')::integer <> 0 THEN RAISE EXCEPTION 'Month counted too early'; END IF;
  v_progress := public.subscription_promotion_progress(v_sub, '2024-02-29 10:00:00+00');
  IF (v_progress->>'months_elapsed')::integer <> 1 THEN RAISE EXCEPTION 'Month-end anniversary was missed'; END IF;
  v_progress := public.subscription_promotion_progress(v_sub, '2024-04-30 10:00:00+00');
  IF v_progress->>'state' <> 'complete' OR (v_progress->>'months_elapsed')::integer <> 3 THEN
    RAISE EXCEPTION 'Completed free period was not counted';
  END IF;
  UPDATE public.subscription_billing_cycles SET lifetime = true, free_months = NULL WHERE id = v_intro;
  IF public.claim_subscription_billing(v_cycle, true) THEN RAISE EXCEPTION 'Lifetime promotion was charged'; END IF;
  UPDATE public.subscription_billing_cycles SET lifetime = false, free_months = 3 WHERE id = v_intro;
  IF NOT public.claim_subscription_billing(v_cycle, true) THEN RAISE EXCEPTION 'Completed promotion could not renew'; END IF;
END;
$$;
SELECT 'ok 1 - deactivation and promotional renewal safeguards' AS tap;
ROLLBACK;
