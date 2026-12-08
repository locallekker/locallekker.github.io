BEGIN;

ALTER TABLE public.subscription_billing_cycles
  ADD COLUMN promotion_period_start timestamptz;

CREATE FUNCTION public.snapshot_promotion_period_start()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.purpose = 'promotion_intro' AND NEW.state = 'paid' AND OLD.state <> 'paid' THEN
    SELECT GREATEST(s.current_period_end, NEW.paid_at)
      INTO NEW.promotion_period_start FROM public.subscriptions s WHERE s.id = NEW.subscription_id;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER snapshot_promotion_period_start BEFORE UPDATE OF state ON public.subscription_billing_cycles
FOR EACH ROW EXECUTE FUNCTION public.snapshot_promotion_period_start();

CREATE TABLE public.subscription_promotion_reviews (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  subscription_id uuid NOT NULL REFERENCES public.subscriptions(id) ON DELETE CASCADE,
  period_start timestamptz NOT NULL,
  period_end timestamptz,
  free_months integer,
  lifetime boolean NOT NULL,
  evidence text NOT NULL,
  reviewed_by uuid NOT NULL REFERENCES auth.users(id),
  reviewed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (length(btrim(evidence)) BETWEEN 12 AND 500),
  CHECK ((lifetime AND free_months IS NULL AND period_end IS NULL)
    OR (NOT lifetime AND free_months BETWEEN 1 AND 1200 AND period_end > period_start))
);
ALTER TABLE public.subscription_promotion_reviews ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.subscription_promotion_reviews FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT ON public.subscription_promotion_reviews TO service_role;

-- Only paid billing-cycle snapshots prove the original introductory offer.
-- Older promotions require reconciliation rather than guessing from an
-- administrator-editable promotion or an unverified end date.
CREATE FUNCTION public.subscription_promotion_progress(p_subscription_id uuid, p_at timestamptz)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public SET timezone = 'UTC' AS $$
DECLARE
  v_sub public.subscriptions%ROWTYPE;
  v_intro public.subscription_billing_cycles%ROWTYPE;
  v_review public.subscription_promotion_reviews%ROWTYPE;
  v_months integer;
  v_elapsed integer;
  v_period_start timestamptz;
  v_period_end timestamptz;
  v_start timestamp;
  v_now timestamp;
BEGIN
  SELECT * INTO v_sub FROM public.subscriptions WHERE id = p_subscription_id;
  IF NOT FOUND THEN RETURN jsonb_build_object('state', 'review'); END IF;
  IF COALESCE(v_sub.plan_type, '') NOT ILIKE '%promo%'
     AND v_sub.promotion_id IS NULL AND v_sub.free_period_end IS NULL THEN
    RETURN jsonb_build_object('state', 'not_promotional');
  END IF;
  SELECT * INTO v_review FROM public.subscription_promotion_reviews
    WHERE subscription_id = v_sub.id ORDER BY reviewed_at DESC, id DESC LIMIT 1;
  IF FOUND THEN
    IF v_review.lifetime THEN RETURN jsonb_build_object('state', 'lifetime'); END IF;
    v_months := v_review.free_months;
    v_period_start := v_review.period_start;
    v_period_end := v_review.period_end;
    IF v_sub.free_period_end IS NOT NULL AND v_sub.free_period_end > v_period_end THEN
      RETURN jsonb_build_object('state', 'review');
    END IF;
  ELSE
    SELECT * INTO v_intro FROM public.subscription_billing_cycles
    WHERE subscription_id = v_sub.id AND purpose = 'promotion_intro' AND state = 'paid'
    ORDER BY paid_at DESC NULLS LAST LIMIT 1;
    IF NOT FOUND OR v_intro.paid_at IS NULL OR v_intro.promotion_period_start IS NULL
       OR v_intro.promotion_period_start < v_intro.paid_at OR v_intro.promotion_id IS NULL
       OR v_sub.promotion_id IS DISTINCT FROM v_intro.promotion_id
       OR v_intro.participant_id IS NULL
       OR v_sub.promo_participant_id IS DISTINCT FROM v_intro.participant_id
       OR v_sub.intro_charge_reference IS DISTINCT FROM v_intro.reference
       OR v_sub.free_period_end IS NULL OR v_sub.free_period_end <= v_intro.promotion_period_start THEN
      RETURN jsonb_build_object('state', 'review');
    END IF;
    IF v_intro.lifetime THEN
      RETURN jsonb_build_object('state', 'lifetime', 'free_period_end', v_sub.free_period_end);
    END IF;
    IF v_intro.free_months IS NULL OR v_intro.free_months < 0 OR v_intro.free_months > 1200 THEN
      RETURN jsonb_build_object('state', 'review');
    END IF;
    v_months := GREATEST(v_intro.free_months, 1);
    v_period_start := v_intro.promotion_period_start;
    v_period_end := v_sub.free_period_end;
  END IF;
  IF v_months IS NULL OR v_period_start IS NULL OR v_period_end IS NULL
     OR v_period_end < v_period_start + make_interval(months => v_months) THEN
    RETURN jsonb_build_object('state', 'review');
  END IF;
  v_start := v_period_start AT TIME ZONE 'UTC';
  v_now := GREATEST(p_at, v_period_start) AT TIME ZONE 'UTC';
  v_elapsed := GREATEST(0, (EXTRACT(year FROM v_now)::integer - EXTRACT(year FROM v_start)::integer) * 12
    + EXTRACT(month FROM v_now)::integer - EXTRACT(month FROM v_start)::integer);
  IF v_elapsed > 0 AND v_now < v_start + make_interval(months => v_elapsed) THEN
    v_elapsed := v_elapsed - 1;
  END IF;
  v_elapsed := LEAST(v_months, v_elapsed);
  IF p_at >= v_period_end THEN v_elapsed := v_months; END IF;
  RETURN jsonb_build_object(
    'state', CASE WHEN p_at < v_period_end THEN 'free_period' ELSE 'complete' END,
    'months_elapsed', v_elapsed, 'months_total', v_months,
    'free_period_end', v_period_end
  );
END;
$$;

REVOKE ALL ON FUNCTION public.subscription_promotion_progress(uuid, timestamptz) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.subscription_promotion_progress(uuid, timestamptz) TO service_role;

CREATE FUNCTION public.review_subscription_promotion(
  p_subscription_id uuid, p_period_start timestamptz, p_period_end timestamptz,
  p_free_months integer, p_lifetime boolean, p_evidence text
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public SET timezone = 'UTC' AS $$
DECLARE
  v_sub public.subscriptions%ROWTYPE;
  v_user_id uuid;
BEGIN
  IF NOT public.is_admin() OR auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authorized'; END IF;
  SELECT user_id INTO v_user_id FROM public.subscriptions WHERE id = p_subscription_id;
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'Subscription not found'; END IF;
  PERFORM 1 FROM public.profiles WHERE id = v_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Member not found'; END IF;
  SELECT * INTO STRICT v_sub FROM public.subscriptions WHERE id = p_subscription_id FOR UPDATE;
  IF public.subscription_promotion_progress(v_sub.id, clock_timestamp())->>'state' <> 'review' THEN
    RAISE EXCEPTION 'Promotion does not require review';
  END IF;
  IF v_sub.renewal_in_progress_at IS NOT NULL OR EXISTS (
    SELECT 1 FROM public.subscription_billing_cycles
    WHERE subscription_id = v_sub.id AND state IN ('submitting', 'pending', 'unknown')
  ) THEN RAISE EXCEPTION 'Resolve in-flight payments before review'; END IF;
  IF p_period_start IS NULL OR p_period_start > clock_timestamp()
     OR p_lifetime IS NULL OR length(btrim(coalesce(p_evidence, ''))) NOT BETWEEN 12 AND 500 THEN
    RAISE EXCEPTION 'Verified start and evidence are required';
  END IF;
  IF p_lifetime THEN
    IF p_period_end IS NOT NULL OR p_free_months IS NOT NULL THEN
      RAISE EXCEPTION 'Lifetime promotion cannot have a free-period end or month count';
    END IF;
  ELSIF p_free_months IS NULL OR p_free_months NOT BETWEEN 1 AND 1200
     OR p_period_end IS NULL OR p_period_end < p_period_start + make_interval(months => p_free_months)
     OR (v_sub.free_period_end IS NOT NULL AND p_period_end < v_sub.free_period_end) THEN
    RAISE EXCEPTION 'Verified free period cannot be shorter than the recorded entitlement';
  END IF;
  INSERT INTO public.subscription_promotion_reviews(subscription_id, period_start, period_end,
    free_months, lifetime, evidence, reviewed_by)
  VALUES (v_sub.id, p_period_start, p_period_end, p_free_months, p_lifetime, btrim(p_evidence), auth.uid());
END;
$$;
REVOKE ALL ON FUNCTION public.review_subscription_promotion(uuid, timestamptz, timestamptz, integer, boolean, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.review_subscription_promotion(uuid, timestamptz, timestamptz, integer, boolean, text)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.claim_subscription_renewal(p_subscription_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_user_id uuid;
BEGIN
  SELECT user_id INTO v_user_id FROM public.subscriptions WHERE id = p_subscription_id;
  IF v_user_id IS NULL OR (v_user_id IS DISTINCT FROM auth.uid() AND auth.role() IS DISTINCT FROM 'service_role') THEN
    RETURN false;
  END IF;
  PERFORM 1 FROM public.profiles WHERE id = v_user_id AND is_deactivated IS NOT TRUE FOR UPDATE;
  IF NOT FOUND THEN RETURN false; END IF;
  UPDATE public.subscriptions s
  SET renewal_in_progress_at = clock_timestamp(), updated_at = clock_timestamp()
  WHERE s.id = p_subscription_id
    AND s.billing_owner = 'migration_pending'
    AND NULLIF(BTRIM(s.paystack_subscription_code), '') IS NULL
    AND s.status = 'active' AND s.auto_renew IS TRUE
    AND s.cancellation_requested_at IS NULL AND s.cancelled_at IS NULL
    AND s.current_period_end <= clock_timestamp()
    AND public.subscription_promotion_progress(s.id, clock_timestamp())->>'state' IN ('not_promotional', 'complete')
    AND NOT EXISTS (
      SELECT 1 FROM public.subscription_promotion_reviews r WHERE r.subscription_id = s.id
    )
    AND (s.renewal_in_progress_at IS NULL
      OR s.renewal_in_progress_at < clock_timestamp() - INTERVAL '24 hours')
    AND NOT EXISTS (
      SELECT 1 FROM public.subscription_renewals sr
      WHERE sr.subscription_id = s.id AND sr.status = 'success'
        AND sr.renewal_date >= s.current_period_end - INTERVAL '1 hour'
        AND sr.renewal_date <= s.current_period_end + INTERVAL '25 hours'
    )
    AND (auth.role() = 'service_role' OR NOT EXISTS (
      SELECT 1 FROM public.subscription_renewals sr
      WHERE sr.subscription_id = s.id
        AND sr.payment_method = ('renewal_' || s.id::text || '_' ||
          floor(extract(epoch FROM s.current_period_end) * 1000)::bigint::text)
        AND sr.error_message ILIKE 'Duplicate Transaction Reference%'
    ));
  RETURN FOUND;
END;
$$;

CREATE OR REPLACE FUNCTION public.claim_subscription_billing(p_cycle_id uuid, p_automatic boolean)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_sub public.subscriptions%ROWTYPE;
  v_cycle public.subscription_billing_cycles%ROWTYPE;
  v_deactivated boolean;
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'Service role required'; END IF;
  SELECT p.is_deactivated INTO v_deactivated FROM public.profiles p
  JOIN public.subscription_billing_cycles c ON c.user_id = p.id
  WHERE c.id = p_cycle_id FOR UPDATE OF p;
  IF NOT FOUND THEN RETURN false; END IF;
  SELECT s.* INTO STRICT v_sub FROM public.subscriptions s
  JOIN public.subscription_billing_cycles c ON c.subscription_id = s.id
  WHERE c.id = p_cycle_id FOR UPDATE OF s;
  SELECT * INTO STRICT v_cycle FROM public.subscription_billing_cycles WHERE id = p_cycle_id FOR UPDATE;
  IF v_sub.billing_owner <> 'server' OR NULLIF(BTRIM(v_sub.paystack_subscription_code), '') IS NOT NULL
     OR v_sub.billing_cycle_number <> v_cycle.cycle_number
     OR v_cycle.state <> 'ready'
     OR v_sub.current_period_end > clock_timestamp() + INTERVAL '1 hour'
     OR (p_automatic AND (v_deactivated IS TRUE OR v_sub.auto_renew IS NOT TRUE OR v_sub.status <> 'active'
        OR v_sub.cancellation_requested_at IS NOT NULL OR v_sub.cancelled_at IS NOT NULL
        OR v_sub.current_period_end IS NULL OR v_sub.current_period_end > clock_timestamp()
        OR public.subscription_promotion_progress(v_sub.id, clock_timestamp())->>'state'
          NOT IN ('not_promotional', 'complete'))) THEN
    INSERT INTO public.subscription_billing_audit(cycle_id, subscription_id, action)
    VALUES (v_cycle.id, v_sub.id, 'submission_blocked');
    RETURN false;
  END IF;
  IF NOT p_automatic THEN
    UPDATE public.subscriptions SET auto_renew = true,
      cancellation_requested_at = NULL, cancelled_at = NULL WHERE id = v_sub.id;
  END IF;
  UPDATE public.subscription_billing_cycles SET state = 'submitting',
    submitted_at = clock_timestamp(), updated_at = clock_timestamp() WHERE id = v_cycle.id;
  INSERT INTO public.subscription_billing_audit(cycle_id, subscription_id, action)
  VALUES (v_cycle.id, v_sub.id, 'submission_started');
  RETURN true;
END;
$$;

CREATE FUNCTION public.get_admin_member_promotion_progress()
RETURNS TABLE(user_id uuid, progress jsonb)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Not authorized'; END IF;
  RETURN QUERY
    SELECT s.user_id, public.subscription_promotion_progress(s.id, now())
      || jsonb_build_object(
        'subscription_id', s.id,
        'provider_managed', s.billing_owner = 'paystack' OR NULLIF(BTRIM(s.paystack_subscription_code), '') IS NOT NULL,
        'provider_code_present', NULLIF(BTRIM(s.paystack_subscription_code), '') IS NOT NULL,
        'provider_reconciliation_required', s.billing_owner = 'migration_pending' AND EXISTS (
          SELECT 1 FROM public.subscription_promotion_reviews r WHERE r.subscription_id = s.id
        )
      )
    FROM (
      SELECT DISTINCT ON (sub.user_id) sub.*
      FROM public.subscriptions sub ORDER BY sub.user_id, sub.created_at DESC NULLS LAST, sub.id
    ) s
    WHERE COALESCE(s.plan_type, '') ILIKE '%promo%'
      OR s.promotion_id IS NOT NULL OR s.free_period_end IS NOT NULL
      OR s.billing_owner = 'paystack' OR NULLIF(BTRIM(s.paystack_subscription_code), '') IS NOT NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.get_admin_member_promotion_progress() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_admin_member_promotion_progress() TO authenticated;

COMMIT;
