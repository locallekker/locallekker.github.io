-- Sales rep referral programme.
--
-- Admin creates sales reps (new role 'sales_rep'). Each rep gets a unique
-- referral code + QR (QR encodes the referral-redirect edge function URL,
-- which forwards to the Play Store with an install-referrer carrying the
-- code). Members attach a code at signup; the referral only counts as
-- "converted" once the member's first subscription payment succeeded AND
-- their membership QR is live. Every successful subscription payment
-- (initial + renewals, both legacy Paystack and server-owned billing)
-- accrues a commission row against the rep.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

-- ─────────────────────────────────────────────────────────────────────────
-- 1. Allow the 'sales_rep' role on profiles + memberships.
--    Constraint names differ across environments (valid_role /
--    profiles_role_check / memberships_role_check). Only replace known
--    role-only constraints, preserving unrelated checks.
-- ─────────────────────────────────────────────────────────────────────────
DO $$
DECLARE
  v_con record;
BEGIN
  FOR v_con IN
    SELECT c.conname, c.conrelid::regclass::text AS tbl
    FROM pg_constraint c
    JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attname = 'role'
    WHERE c.contype = 'c'
      AND c.conrelid IN ('public.profiles'::regclass, 'public.memberships'::regclass)
      AND c.conkey = ARRAY[a.attnum]
      AND c.conname IN ('valid_role', 'valid_membership_role',
        'profiles_role_check', 'memberships_role_check')
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', v_con.tbl, v_con.conname);
  END LOOP;
END;
$$;

ALTER TABLE public.profiles
  ADD CONSTRAINT profiles_role_check
  CHECK (role IN ('member', 'trusted_partner', 'admin', 'sales_rep'));

ALTER TABLE public.memberships
  ADD CONSTRAINT memberships_role_check
  CHECK (role IN ('member', 'trusted_partner', 'admin', 'sales_rep'));

-- ─────────────────────────────────────────────────────────────────────────
-- 2. Tables
-- ─────────────────────────────────────────────────────────────────────────
CREATE TABLE public.sales_reps (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL UNIQUE REFERENCES public.profiles(id) ON DELETE CASCADE,
  full_name text NOT NULL,
  email text NOT NULL,
  contact_number text,
  referral_code text NOT NULL UNIQUE,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.member_referrals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  sales_rep_id uuid NOT NULL REFERENCES public.sales_reps(id) ON DELETE CASCADE,
  -- One referral per member, forever: the unique constraint is the
  -- anti-double-attribution guarantee.
  referred_user_id uuid NOT NULL UNIQUE REFERENCES public.profiles(id) ON DELETE CASCADE,
  code_used text NOT NULL,
  source text NOT NULL DEFAULT 'manual' CHECK (source IN ('manual', 'qr_install')),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'converted')),
  converted_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX idx_member_referrals_rep_status
  ON public.member_referrals (sales_rep_id, status);

-- One row per successful subscription payment by a referred member.
-- Both ledgers can observe the same provider reference.
CREATE TABLE public.referral_commissions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  referral_id uuid NOT NULL REFERENCES public.member_referrals(id) ON DELETE CASCADE,
  sales_rep_id uuid NOT NULL REFERENCES public.sales_reps(id) ON DELETE CASCADE,
  referred_user_id uuid NOT NULL,
  payment_source text NOT NULL CHECK (payment_source IN ('paystack_event', 'billing_cycle')),
  payment_reference text NOT NULL,
  purpose text,
  amount_cents bigint NOT NULL CHECK (amount_cents > 0),
  paid_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (payment_reference)
);

CREATE INDEX idx_referral_commissions_rep
  ON public.referral_commissions (sales_rep_id, created_at DESC);

CREATE INDEX idx_paystack_events_referral_payments
  ON public.paystack_subscription_events (user_id, occurred_at)
  WHERE outcome IN ('applied', 'applied_before_cancellation') AND amount_cents > 0;
CREATE INDEX idx_billing_cycles_referral_payments
  ON public.subscription_billing_cycles (user_id, paid_at)
  WHERE state = 'paid';

-- ─────────────────────────────────────────────────────────────────────────
-- 3. Referral code generation (unambiguous alphabet, LL prefix)
-- ─────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.generate_sales_rep_referral_code()
RETURNS text
LANGUAGE plpgsql
VOLATILE
SET search_path = public
AS $$
DECLARE
  v_alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_code text;
  v_attempt integer := 0;
BEGIN
  LOOP
    v_attempt := v_attempt + 1;
    v_code := 'LL';
    FOR i IN 1..6 LOOP
      v_code := v_code || substr(v_alphabet, 1 + floor(random() * 32)::int, 1);
    END LOOP;
    EXIT WHEN NOT EXISTS (
      SELECT 1 FROM public.sales_reps WHERE referral_code = v_code
    );
    IF v_attempt >= 25 THEN
      RAISE EXCEPTION 'Could not generate a unique referral code';
    END IF;
  END LOOP;
  RETURN v_code;
END;
$$;

REVOKE ALL ON FUNCTION public.generate_sales_rep_referral_code()
  FROM PUBLIC, anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────
-- 4. Admin RPCs (mirrors admin_create_trusted_partner auth.users pattern)
-- ─────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.admin_create_sales_rep(payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  p_email text := lower(trim(coalesce(payload->>'email', '')));
  p_password text := coalesce(payload->>'password', '');
  p_name text := trim(coalesce(payload->>'name', ''));
  p_surname text := trim(coalesce(payload->>'surname', ''));
  p_contact text := NULLIF(trim(coalesce(payload->>'contact', '')), '');
  v_user_id uuid := extensions.gen_random_uuid();
  v_code text;
  v_rep_id uuid;
BEGIN
  IF NOT public.is_admin() THEN
    RETURN jsonb_build_object('ok', false, 'error', 'admin_access_required');
  END IF;

  IF p_email = '' OR p_password = '' OR p_name = '' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'missing_required_fields');
  END IF;

  IF p_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
     OR length(p_password) < 8 OR octet_length(p_password) > 72 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'invalid_email_or_password');
  END IF;

  IF EXISTS (SELECT 1 FROM auth.users WHERE lower(email) = p_email) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'email_already_exists');
  END IF;

  INSERT INTO auth.users (
      id, email, encrypted_password, email_confirmed_at, confirmation_sent_at,
      confirmation_token, recovery_token, email_change, email_change_token_new,
      email_change_token_current, reauthentication_token, phone_change,
      phone_change_token, aud, role, instance_id,
      raw_app_meta_data, raw_user_meta_data, created_at, updated_at
    )
    VALUES (
      v_user_id, p_email,
      extensions.crypt(p_password, extensions.gen_salt('bf')),
      NOW(), NOW(), '', '', '', '', '', '', '', '',
      'authenticated', 'authenticated',
      '00000000-0000-0000-0000-000000000000',
      '{"provider":"email","providers":["email"]}'::jsonb,
      jsonb_build_object(
        'user_type', 'sales_rep',
        'name', p_name,
        'surname', p_surname,
        'contact', p_contact,
        'admin_created', true,
        'password_set', true,
        'email_verified', true
      ),
      NOW(), NOW()
    );

  INSERT INTO auth.identities (provider_id, user_id, identity_data, provider, created_at, updated_at)
  VALUES (v_user_id::text, v_user_id,
    jsonb_build_object('sub', v_user_id::text, 'email', p_email, 'email_verified', true),
    'email', now(), now());

  -- Do not rely on the signup trigger, which catches profile insertion errors.
  INSERT INTO public.profiles (id, email, name, surname, contact, role, admin_created, password_set)
  VALUES (v_user_id, p_email, p_name, p_surname, p_contact, 'sales_rep', true, true)
  ON CONFLICT (id) DO UPDATE
    SET role = 'sales_rep', email = EXCLUDED.email, name = EXCLUDED.name,
        surname = EXCLUDED.surname, contact = EXCLUDED.contact,
        admin_created = true, password_set = true, updated_at = now();

  INSERT INTO public.memberships (user_id, role, gateway)
  VALUES (v_user_id, 'sales_rep', 'admin_created')
  ON CONFLICT (user_id) DO UPDATE SET role = 'sales_rep', updated_at = now();

  v_code := public.generate_sales_rep_referral_code();

  INSERT INTO public.sales_reps (user_id, full_name, email, contact_number, referral_code)
  VALUES (
    v_user_id,
    trim(p_name || ' ' || p_surname),
    p_email,
    p_contact,
    v_code
  )
  RETURNING id INTO v_rep_id;

  RETURN jsonb_build_object(
    'ok', true,
    'user_id', v_user_id,
    'sales_rep_id', v_rep_id,
    'referral_code', v_code
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_create_sales_rep(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_create_sales_rep(jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_set_sales_rep_active(
  p_sales_rep_id uuid,
  p_active boolean
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'admin_access_required';
  END IF;
  UPDATE public.sales_reps
  SET is_active = p_active, updated_at = NOW()
  WHERE id = p_sales_rep_id;
  RETURN FOUND;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_set_sales_rep_active(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_set_sales_rep_active(uuid, boolean) TO authenticated;

-- ─────────────────────────────────────────────────────────────────────────
-- 5. Member-facing RPCs
-- ─────────────────────────────────────────────────────────────────────────

-- Lightweight validation for the signup form (also callable before auth).
CREATE OR REPLACE FUNCTION public.validate_referral_code(p_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = public
AS $$
DECLARE
  v_rep public.sales_reps%ROWTYPE;
BEGIN
  SELECT * INTO v_rep
  FROM public.sales_reps
  WHERE referral_code = upper(trim(coalesce(p_code, '')))
    AND is_active = true;

  IF v_rep.id IS NULL THEN
    RETURN jsonb_build_object('valid', false);
  END IF;

  RETURN jsonb_build_object(
    'valid', true,
    'rep_name', split_part(v_rep.full_name, ' ', 1)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.validate_referral_code(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.validate_referral_code(text) TO anon, authenticated;

-- Attach a referral code to the calling (newly signed-up) member.
-- First attribution wins, including while pending. Repeating the same request
-- is safe even after payment; an existing customer cannot be claimed later.
CREATE OR REPLACE FUNCTION public.record_member_referral(
  p_code text,
  p_source text DEFAULT 'manual'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_rep public.sales_reps%ROWTYPE;
  v_existing public.member_referrals%ROWTYPE;
  v_role text;
BEGIN
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_authenticated');
  END IF;

  SELECT role INTO v_role FROM public.profiles WHERE id = v_user_id FOR UPDATE;
  SELECT * INTO v_existing FROM public.member_referrals WHERE referred_user_id = v_user_id;
  IF v_existing.id IS NOT NULL THEN
    IF v_existing.code_used <> upper(trim(coalesce(p_code, ''))) THEN
      RETURN jsonb_build_object('ok', false, 'reason', 'referral_already_recorded');
    END IF;
    RETURN jsonb_build_object('ok', true);
  END IF;

  IF p_source IS NULL OR p_source NOT IN ('manual', 'qr_install') THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'invalid_source');
  END IF;

  SELECT * INTO v_rep
  FROM public.sales_reps
  WHERE referral_code = upper(trim(coalesce(p_code, '')))
    AND is_active = true;

  IF v_rep.id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'invalid_code');
  END IF;

  IF v_rep.user_id = v_user_id THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'self_referral');
  END IF;

  IF v_role IS DISTINCT FROM 'member' THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_a_member');
  END IF;

  -- Block current access and previous successful payments, including expired members.
  IF EXISTS (
    SELECT 1 FROM public.subscriptions
    WHERE user_id = v_user_id
      AND status = 'active'
      AND current_period_end > now()
  ) OR EXISTS (
    SELECT 1 FROM public.paystack_subscription_events
    WHERE user_id = v_user_id AND outcome IN ('applied', 'applied_before_cancellation')
      AND amount_cents > 0
  ) OR EXISTS (
    SELECT 1 FROM public.subscription_billing_cycles
    WHERE user_id = v_user_id AND state = 'paid'
  ) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'existing_member');
  END IF;

  INSERT INTO public.member_referrals (
    sales_rep_id, referred_user_id, code_used, source
  )
  VALUES (v_rep.id, v_user_id, v_rep.referral_code, p_source);

  RETURN jsonb_build_object('ok', true, 'rep_name', split_part(v_rep.full_name, ' ', 1));
END;
$$;

REVOKE ALL ON FUNCTION public.record_member_referral(text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_member_referral(text, text) TO authenticated;

-- ─────────────────────────────────────────────────────────────────────────
-- 6. Reconcile from trusted payment ledgers only when paid access and QR
--    are live. All three inputs can arrive in any order.
-- ─────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.reconcile_member_referral(p_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_referral public.member_referrals%ROWTYPE;
BEGIN
  -- Serialize callbacks for this member before reading the other inputs.
  SELECT * INTO v_referral FROM public.member_referrals
  WHERE referred_user_id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.subscriptions
    WHERE user_id = p_user_id AND status = 'active' AND current_period_end > now()
  ) OR NOT EXISTS (
    SELECT 1 FROM public.user_qr_codes
    WHERE user_id = p_user_id AND is_active IS TRUE AND expires_at > now()
  ) THEN
    RETURN;
  END IF;

  INSERT INTO public.referral_commissions (
    referral_id, sales_rep_id, referred_user_id,
    payment_source, payment_reference, purpose, amount_cents, paid_at
  )
  SELECT DISTINCT ON (payment.reference)
    v_referral.id, v_referral.sales_rep_id, p_user_id,
    payment.source, payment.reference, payment.purpose, payment.amount_cents, payment.paid_at
  FROM (
    SELECT 'billing_cycle'::text AS source, btrim(reference) AS reference,
      purpose, amount_cents::bigint, paid_at, 0 AS priority
    FROM public.subscription_billing_cycles
    WHERE user_id = p_user_id AND state = 'paid' AND amount_cents > 0
      AND paid_at >= v_referral.created_at AND NULLIF(btrim(reference), '') IS NOT NULL
    UNION ALL
    SELECT 'paystack_event', btrim(paystack_reference), event_type, amount_cents, occurred_at, 1
    FROM public.paystack_subscription_events
    WHERE user_id = p_user_id AND outcome IN ('applied', 'applied_before_cancellation')
      AND event_type IN ('charge.success', 'subscription.charge')
      AND amount_cents > 0 AND occurred_at >= v_referral.created_at
      AND NULLIF(btrim(paystack_reference), '') IS NOT NULL
  ) payment
  ORDER BY payment.reference, payment.priority
  ON CONFLICT (payment_reference) DO NOTHING;

  IF EXISTS (SELECT 1 FROM public.referral_commissions WHERE referral_id = v_referral.id) THEN
    UPDATE public.member_referrals
    SET status = 'converted', converted_at = now(), updated_at = now()
    WHERE id = v_referral.id AND status = 'pending';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.reconcile_member_referral(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.sync_member_referral()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public.reconcile_member_referral(NEW.user_id);
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.sync_member_referral() FROM PUBLIC, anon, authenticated;

-- Payment finalizers can update subscription and QR rows after their ledger.
-- Reconcile at commit to avoid holding a referral lock while waiting for a QR refresh.
CREATE CONSTRAINT TRIGGER sync_member_referral AFTER INSERT OR UPDATE
  ON public.user_qr_codes DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.sync_member_referral();
CREATE CONSTRAINT TRIGGER sync_member_referral AFTER INSERT OR UPDATE
  ON public.subscriptions DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.sync_member_referral();
CREATE CONSTRAINT TRIGGER sync_member_referral AFTER INSERT OR UPDATE
  ON public.paystack_subscription_events DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.sync_member_referral();
CREATE CONSTRAINT TRIGGER sync_member_referral AFTER INSERT OR UPDATE
  ON public.subscription_billing_cycles DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.sync_member_referral();

-- ─────────────────────────────────────────────────────────────────────────
-- 8. Sales rep self-service summary
-- ─────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.get_my_sales_rep_summary()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = public
AS $$
DECLARE
  v_rep public.sales_reps%ROWTYPE;
BEGIN
  SELECT * INTO v_rep
  FROM public.sales_reps
  WHERE user_id = auth.uid();

  IF v_rep.id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_a_sales_rep');
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'sales_rep_id', v_rep.id,
    'full_name', v_rep.full_name,
    'referral_code', v_rep.referral_code,
    'is_active', v_rep.is_active,
    'pending_count', (
      SELECT COUNT(*) FROM public.member_referrals
      WHERE sales_rep_id = v_rep.id AND status = 'pending'
    ),
    'converted_count', (
      SELECT COUNT(*) FROM public.member_referrals
      WHERE sales_rep_id = v_rep.id AND status = 'converted'
    ),
    'payments_count', (
      SELECT COUNT(*) FROM public.referral_commissions
      WHERE sales_rep_id = v_rep.id
    ),
    'payments_total_cents', (
      SELECT COALESCE(SUM(amount_cents), 0) FROM public.referral_commissions
      WHERE sales_rep_id = v_rep.id
    ),
    'recent_conversions', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'name', COALESCE(NULLIF(p.name, ''), 'Member'),
        'converted_at', mr.converted_at
      ) ORDER BY mr.converted_at DESC), '[]'::jsonb)
      FROM public.member_referrals mr
      JOIN public.profiles p ON p.id = mr.referred_user_id
      WHERE mr.sales_rep_id = v_rep.id AND mr.status = 'converted'
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION public.get_my_sales_rep_summary() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_sales_rep_summary() TO authenticated;

-- ─────────────────────────────────────────────────────────────────────────
-- 9. RLS: admin reads everything, reps read their own rows, all writes go
--    through the SECURITY DEFINER RPCs / triggers above.
-- ─────────────────────────────────────────────────────────────────────────
ALTER TABLE public.sales_reps ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.member_referrals ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.referral_commissions ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.sales_reps, public.member_referrals, public.referral_commissions
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.sales_reps, public.member_referrals, public.referral_commissions
  TO authenticated;
GRANT ALL ON public.sales_reps, public.member_referrals, public.referral_commissions
  TO service_role;

CREATE POLICY admin_read_sales_reps ON public.sales_reps
  FOR SELECT TO authenticated USING (public.is_admin());
CREATE POLICY rep_read_own_sales_rep ON public.sales_reps
  FOR SELECT TO authenticated USING (user_id = auth.uid());

CREATE POLICY admin_read_member_referrals ON public.member_referrals
  FOR SELECT TO authenticated USING (public.is_admin());
CREATE POLICY rep_read_own_referrals ON public.member_referrals
  FOR SELECT TO authenticated USING (
    sales_rep_id IN (SELECT id FROM public.sales_reps WHERE user_id = auth.uid())
  );

CREATE POLICY admin_read_referral_commissions ON public.referral_commissions
  FOR SELECT TO authenticated USING (public.is_admin());
CREATE POLICY rep_read_own_commissions ON public.referral_commissions
  FOR SELECT TO authenticated USING (
    sales_rep_id IN (SELECT id FROM public.sales_reps WHERE user_id = auth.uid())
  );

COMMIT;
