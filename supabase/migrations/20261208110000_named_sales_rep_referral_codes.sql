BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

CREATE SEQUENCE public.sales_rep_referral_number_seq AS bigint START WITH 1 NO CYCLE;
REVOKE ALL ON SEQUENCE public.sales_rep_referral_number_seq FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.generate_sales_rep_referral_code(p_name text)
RETURNS text
LANGUAGE plpgsql
VOLATILE
SET search_path = public
AS $$
DECLARE
  v_name text := left(regexp_replace(
    upper(replace(normalize(trim(coalesce(p_name, '')), NFKD), U&'\00DF', 'SS')),
    '[^[:alnum:]]', '', 'g'), 20);
  v_number text;
BEGIN
  IF v_name = '' THEN
    RAISE EXCEPTION 'Sales rep name must contain a letter or number';
  END IF;
  v_number := nextval('public.sales_rep_referral_number_seq')::text;
  RETURN 'LL-' || v_name || '-' || lpad(v_number, greatest(6, length(v_number)), '0');
END;
$$;

REVOKE ALL ON FUNCTION public.generate_sales_rep_referral_code(text) FROM PUBLIC, anon, authenticated;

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

  v_code := public.generate_sales_rep_referral_code(p_name);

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

  INSERT INTO public.profiles (id, email, name, surname, contact, role, admin_created, password_set)
  VALUES (v_user_id, p_email, p_name, p_surname, p_contact, 'sales_rep', true, true)
  ON CONFLICT (id) DO UPDATE
    SET role = 'sales_rep', email = EXCLUDED.email, name = EXCLUDED.name,
        surname = EXCLUDED.surname, contact = EXCLUDED.contact,
        admin_created = true, password_set = true, updated_at = now();

  INSERT INTO public.memberships (user_id, role, gateway)
  VALUES (v_user_id, 'sales_rep', 'admin_created')
  ON CONFLICT (user_id) DO UPDATE SET role = 'sales_rep', updated_at = now();

  INSERT INTO public.sales_reps (user_id, full_name, email, contact_number, referral_code)
  VALUES (v_user_id, trim(p_name || ' ' || p_surname), p_email, p_contact, v_code)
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

COMMIT;
