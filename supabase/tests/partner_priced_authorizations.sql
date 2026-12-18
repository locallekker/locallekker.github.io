-- Run against a disposable migrated Supabase database.
BEGIN;

SELECT set_config('request.jwt.claim.role', 'service_role', true);
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);

INSERT INTO auth.users(id, email, raw_user_meta_data) VALUES
  ('cf200000-0000-0000-0000-000000000001', 'pricing-owner@example.test', '{}'),
  ('cf200000-0000-0000-0000-000000000002', 'pricing-member@example.test', '{}'),
  ('cf200000-0000-0000-0000-000000000003', 'pricing-other@example.test', '{}');
INSERT INTO public.profiles(id, name, surname, email, role) VALUES
  ('cf200000-0000-0000-0000-000000000001', 'Test', 'Owner', 'pricing-owner@example.test', 'trusted_partner'),
  ('cf200000-0000-0000-0000-000000000002', 'Test', 'Member', 'pricing-member@example.test', 'member'),
  ('cf200000-0000-0000-0000-000000000003', 'Test', 'Other', 'pricing-other@example.test', 'member')
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.businesses(id, owner_member_id, name, category) VALUES
  ('cf200000-0000-0000-0000-000000000004', 'cf200000-0000-0000-0000-000000000001', 'Pricing fixture', 'Retail');
INSERT INTO public.trusted_partner_bank_accounts(
  user_id, account_holder_name, account_type, branch_code, subaccount_code, is_active, subaccount_active
) VALUES (
  'cf200000-0000-0000-0000-000000000001', 'Fixture', 'checking', '000000', 'fixture_subaccount', true, true
);
INSERT INTO public.trusted_partner_discounts(
  id, business_id, trusted_partner_id, name, description, item_name,
  item_price, percentage, deal_type, deal_category, requires_manual_price, terms_revision
) VALUES (
  'cf200000-0000-0000-0000-000000000005',
  'cf200000-0000-0000-0000-000000000004',
  'cf200000-0000-0000-0000-000000000001',
  'Partner priced', 'Partner priced', 'Item', 0, 10, 'percent_item', 'Retail', true,
  'cf200000-0000-0000-0000-000000000006'
);
INSERT INTO public.trusted_partner_discounts(
  id, business_id, trusted_partner_id, name, description, item_name,
  item_price, percentage, deal_type, deal_category, requires_manual_price, terms_revision, is_once_off
) VALUES (
  'cf200000-0000-0000-0000-000000000007',
  'cf200000-0000-0000-0000-000000000004',
  'cf200000-0000-0000-0000-000000000001',
  'Free item', 'Free item', 'Item', 0, 100, 'percent_item', 'Retail', true,
  'cf200000-0000-0000-0000-000000000008', true
);
INSERT INTO public.trusted_partner_discounts(
  id, business_id, trusted_partner_id, name, description, item_name,
  item_price, percentage, deal_type, deal_category, custom_data, terms_revision
) VALUES (
  'cf200000-0000-0000-0000-000000000009',
  'cf200000-0000-0000-0000-000000000004',
  'cf200000-0000-0000-0000-000000000001',
  'Spend and receive a gift', 'Spend and receive a gift', 'Purchase',
  0, 0, 'buy_get', 'Retail',
  '{"pricing_model":"qualifying_gift_v1","minimum_spend":5000,"free_item_name":"Board"}',
  'cf200000-0000-0000-0000-000000000010'
);
INSERT INTO public.trusted_partner_discounts(
  id, business_id, trusted_partner_id, name, description, item_name,
  item_price, percentage, deal_type, deal_category, custom_data, terms_revision
) VALUES (
  'cf200000-0000-0000-0000-000000000011',
  'cf200000-0000-0000-0000-000000000004',
  'cf200000-0000-0000-0000-000000000001',
  'Fixed purchase and gift', 'Fixed purchase and gift', 'Purchase',
  100, 0, 'buy_get', 'Retail',
  '{"pricing_model":"qualifying_gift_v1","buy_item_name":"Purchase","buy_item_price":100,"free_item_name":"Gift"}',
  'cf200000-0000-0000-0000-000000000012'
);
INSERT INTO public.trusted_partner_discounts(
  id, business_id, trusted_partner_id, name, description, item_name,
  item_price, percentage, deal_type, deal_category, terms_revision
) VALUES (
  'cf200000-0000-0000-0000-000000000013',
  'cf200000-0000-0000-0000-000000000004',
  'cf200000-0000-0000-0000-000000000001',
  'Standard deal', 'Standard deal', 'Item', 100, 10, 'standard', 'Retail',
  'cf200000-0000-0000-0000-000000000014'
);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.role', 'authenticated', true);
SELECT set_config('request.jwt.claim.sub', 'cf200000-0000-0000-0000-000000000002', true);
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"cf200000-0000-0000-0000-000000000002"}', true);

DO $$
DECLARE
  v_result jsonb;
  v_id uuid;
  v_blocked boolean;
BEGIN
  v_blocked := false;
  BEGIN
    INSERT INTO public.deal_authorizations (
      member_id, discount_id, trusted_partner_id, business_id,
      payment_method, amount, quantity, member_entered_price,
      applied_discount_amount, deal_type, deal_snapshot, status
    ) VALUES (
      'cf200000-0000-0000-0000-000000000002',
      'cf200000-0000-0000-0000-000000000005',
      'cf200000-0000-0000-0000-000000000001',
      'cf200000-0000-0000-0000-000000000004',
      'pos', 90, 1, 100, 10, 'percent_item',
      '{"terms_revision":"cf200000-0000-0000-0000-000000000006"}',
      'pending'
    );
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'PARTNER_PRICE_REQUIRED:%Update the app%' THEN RAISE; END IF;
    v_blocked := true;
  END;
  IF NOT v_blocked THEN
    RAISE EXCEPTION 'A legacy member-priced request was accepted';
  END IF;

  INSERT INTO public.deal_authorizations (
    member_id, discount_id, trusted_partner_id, business_id,
    payment_method, amount, quantity, applied_discount_amount, deal_type,
    deal_snapshot, status
  ) VALUES (
    'cf200000-0000-0000-0000-000000000002',
    'cf200000-0000-0000-0000-000000000013',
    'cf200000-0000-0000-0000-000000000001',
    'cf200000-0000-0000-0000-000000000004',
    'pos', 90, 1, 10, 'standard',
    '{"terms_revision":"cf200000-0000-0000-0000-000000000014"}', 'pending'
  );

  v_blocked := false;
  BEGIN
    PERFORM public.request_partner_priced_deal(
      'cf200000-0000-0000-0000-000000000005', 'pos', 1,
      'cf200000-0000-0000-0000-000000000099', NULL
    );
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'DEAL_TERMS_CHANGED:%' THEN RAISE; END IF;
    v_blocked := true;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'Stale terms were accepted'; END IF;

  v_result := public.request_partner_priced_deal(
    'cf200000-0000-0000-0000-000000000005', 'in_app', 3,
    'cf200000-0000-0000-0000-000000000006', NULL
  );
  v_id := (v_result->>'id')::uuid;
  PERFORM set_config('test.partner_priced_authorization_id', v_id::text, true);
  IF v_result->'amount' <> 'null'::jsonb OR v_result->>'requires_partner_price' <> 'true' THEN
    RAISE EXCEPTION 'Request should have no price until partner approval';
  END IF;

  v_blocked := false;
  BEGIN
    UPDATE public.deal_authorizations SET status = 'approved', amount = 0.01 WHERE id = v_id;
  EXCEPTION WHEN raise_exception THEN
    v_blocked := true;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'Member directly approved or repriced a request'; END IF;

  v_blocked := false;
  BEGIN
    PERFORM public.approve_partner_priced_deal(v_id, 1.45);
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'PARTNER_PRICE_UNAVAILABLE:%' THEN RAISE; END IF;
    v_blocked := true;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'Non-owner approved a request'; END IF;

  PERFORM set_config('request.jwt.claim.sub', 'cf200000-0000-0000-0000-000000000001', true);
  PERFORM set_config('request.jwt.claims', '{"role":"authenticated","sub":"cf200000-0000-0000-0000-000000000001"}', true);
  PERFORM public.approve_partner_priced_deal(v_id, 1.45);
  IF NOT EXISTS (
    SELECT 1 FROM public.deal_authorizations
    WHERE id = v_id AND status = 'approved' AND amount = 3.91
      AND applied_discount_amount = 0.44 AND member_entered_price = 1.45
  ) THEN RAISE EXCEPTION 'Approved quantity and rounded total are incorrect'; END IF;

  v_blocked := false;
  BEGIN
    UPDATE public.deal_authorizations SET amount = 0.01 WHERE id = v_id;
  EXCEPTION WHEN raise_exception THEN
    v_blocked := true;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'Approved price was changed'; END IF;

  PERFORM set_config('request.jwt.claim.sub', 'cf200000-0000-0000-0000-000000000002', true);
  PERFORM set_config('request.jwt.claims', '{"role":"authenticated","sub":"cf200000-0000-0000-0000-000000000002"}', true);
  v_blocked := false;
  BEGIN
    UPDATE public.deal_authorizations SET status = 'completed' WHERE id = v_id;
  EXCEPTION WHEN raise_exception THEN
    v_blocked := true;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'Member completed an in-app payment without a verified charge'; END IF;
END;
$$;

DO $$
DECLARE
  v_result jsonb;
  v_id uuid;
  v_blocked boolean;
BEGIN
  v_blocked := false;
  BEGIN
    PERFORM public.request_partner_priced_deal(
      'cf200000-0000-0000-0000-000000000007', NULL, 1,
      'cf200000-0000-0000-0000-000000000008', NULL
    );
  EXCEPTION WHEN raise_exception THEN
    v_blocked := true;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'A null payment method was accepted'; END IF;

  v_blocked := false;
  BEGIN
    PERFORM public.request_partner_priced_deal(
      'cf200000-0000-0000-0000-000000000007', 'pos', 2,
      'cf200000-0000-0000-0000-000000000008', NULL
    );
  EXCEPTION WHEN raise_exception THEN
    v_blocked := true;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'A once-off request accepted multiple items'; END IF;

  v_blocked := false;
  BEGIN
    PERFORM public.request_partner_priced_deal(
      'cf200000-0000-0000-0000-000000000007', 'in_app', 1,
      'cf200000-0000-0000-0000-000000000008', NULL
    );
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE '%Free deals must be redeemed in store%' THEN RAISE; END IF;
    v_blocked := true;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'A free in-app payment was requested'; END IF;

  v_result := public.request_partner_priced_deal(
    'cf200000-0000-0000-0000-000000000007', 'pos', 1,
    'cf200000-0000-0000-0000-000000000008', NULL
  );
  v_id := (v_result->>'id')::uuid;
  v_blocked := false;
  BEGIN
    PERFORM public.request_partner_priced_deal(
      'cf200000-0000-0000-0000-000000000007', 'pos', 1,
      'cf200000-0000-0000-0000-000000000008', NULL
    );
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE '%once-off deal%' THEN RAISE; END IF;
    v_blocked := true;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'A duplicate once-off request was accepted'; END IF;

  PERFORM set_config('request.jwt.claim.sub', 'cf200000-0000-0000-0000-000000000001', true);
  PERFORM set_config('request.jwt.claims', '{"role":"authenticated","sub":"cf200000-0000-0000-0000-000000000001"}', true);
  PERFORM public.approve_partner_priced_deal(v_id, 10);
  UPDATE public.deal_authorizations SET status = 'completed', completed_at = now() WHERE id = v_id;
  IF NOT EXISTS (
    SELECT 1 FROM public.deal_authorizations
    WHERE id = v_id AND status = 'completed' AND amount = 0 AND applied_discount_amount = 10
  ) THEN RAISE EXCEPTION 'The free POS deal did not complete'; END IF;
END;
$$;

DO $$
DECLARE
  v_result jsonb;
  v_id uuid;
  v_blocked boolean := false;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', 'cf200000-0000-0000-0000-000000000002', true);
  PERFORM set_config('request.jwt.claims', '{"role":"authenticated","sub":"cf200000-0000-0000-0000-000000000002"}', true);
  v_result := public.request_partner_priced_deal(
    'cf200000-0000-0000-0000-000000000009', 'in_app', 1,
    'cf200000-0000-0000-0000-000000000010', NULL
  );
  v_id := (v_result->>'id')::uuid;
  PERFORM set_config('request.jwt.claim.sub', 'cf200000-0000-0000-0000-000000000001', true);
  PERFORM set_config('request.jwt.claims', '{"role":"authenticated","sub":"cf200000-0000-0000-0000-000000000001"}', true);
  BEGIN
    UPDATE public.deal_authorizations SET status = 'approved', approved_at = now() WHERE id = v_id;
  EXCEPTION WHEN raise_exception THEN
    v_blocked := true;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'An unpriced gift request was approved directly'; END IF;
  v_blocked := false;
  BEGIN
    PERFORM public.approve_partner_priced_deal(v_id, 4999.99);
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE '%minimum spend%' THEN RAISE; END IF;
    v_blocked := true;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'A purchase below the minimum was accepted'; END IF;
  PERFORM public.approve_partner_priced_deal(v_id, 5200);
  IF NOT EXISTS (
    SELECT 1 FROM public.deal_authorizations
    WHERE id = v_id AND status = 'approved' AND amount = 5200
      AND applied_discount_amount IS NULL
  ) THEN RAISE EXCEPTION 'Gift request has an incorrect price or invented savings'; END IF;
END;
$$;

DO $$
DECLARE
  v_id uuid;
  v_blocked boolean := false;
  v_snapshot jsonb;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', 'cf200000-0000-0000-0000-000000000002', true);
  PERFORM set_config('request.jwt.claims', '{"role":"authenticated","sub":"cf200000-0000-0000-0000-000000000002"}', true);
  SELECT to_jsonb(d) INTO v_snapshot FROM public.trusted_partner_discounts d
    WHERE id = 'cf200000-0000-0000-0000-000000000011';
  BEGIN
    INSERT INTO public.deal_authorizations(
      member_id, business_id, trusted_partner_id, discount_id, status,
      payment_method, amount, quantity, deal_snapshot
    ) VALUES (
      'cf200000-0000-0000-0000-000000000002',
      'cf200000-0000-0000-0000-000000000004',
      'cf200000-0000-0000-0000-000000000001',
      'cf200000-0000-0000-0000-000000000011', 'pending',
      'in_app', 1, 2, v_snapshot
    );
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'GIFT_PRICE_INVALID:%' THEN RAISE; END IF;
    v_blocked := true;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'A mismatched fixed gift price was accepted'; END IF;
  v_blocked := false;
  BEGIN
    INSERT INTO public.deal_authorizations(
      member_id, business_id, trusted_partner_id, discount_id, status,
      payment_method, amount, quantity, deal_snapshot
    ) VALUES (
      'cf200000-0000-0000-0000-000000000002',
      'cf200000-0000-0000-0000-000000000004',
      'cf200000-0000-0000-0000-000000000001',
      'cf200000-0000-0000-0000-000000000011', 'pending',
      'in_app', 200, 2, jsonb_set(v_snapshot, '{terms_revision}', '"cf200000-0000-0000-0000-000000000010"')
    );
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'GIFT_PRICE_INVALID:%'
       AND SQLERRM NOT LIKE 'DEAL_TERMS_CHANGED:%' THEN RAISE; END IF;
    v_blocked := true;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'Stale fixed gift terms were accepted'; END IF;
  INSERT INTO public.deal_authorizations(
    member_id, business_id, trusted_partner_id, discount_id, status,
    payment_method, amount, quantity, deal_snapshot, applied_discount_amount
  ) VALUES (
    'cf200000-0000-0000-0000-000000000002',
    'cf200000-0000-0000-0000-000000000004',
    'cf200000-0000-0000-0000-000000000001',
    'cf200000-0000-0000-0000-000000000011', 'pending',
    'in_app', 200, 2, v_snapshot, 1000
  ) RETURNING id INTO v_id;
  IF NOT EXISTS (
    SELECT 1 FROM public.deal_authorizations
    WHERE id = v_id AND amount = 200 AND applied_discount_amount IS NULL
  ) THEN RAISE EXCEPTION 'A gift value was invented'; END IF;
  PERFORM set_config('request.jwt.claim.sub', 'cf200000-0000-0000-0000-000000000001', true);
  PERFORM set_config('request.jwt.claims', '{"role":"authenticated","sub":"cf200000-0000-0000-0000-000000000001"}', true);
  UPDATE public.deal_authorizations SET status = 'approved', approved_at = now() WHERE id = v_id;
  v_blocked := false;
  BEGIN
    UPDATE public.deal_authorizations SET amount = 1 WHERE id = v_id;
  EXCEPTION WHEN raise_exception THEN
    v_blocked := true;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'A fixed gift price was changed after approval'; END IF;
END;
$$;

SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claim.role', 'service_role', true);
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);

DO $$
DECLARE
  v_id uuid := current_setting('test.partner_priced_authorization_id')::uuid;
  v_payment jsonb;
  v_blocked boolean := false;
BEGIN
  v_payment := public.prepare_deal_payment('cf200000-0000-0000-0000-000000000002', v_id);
  IF (v_payment->>'amount_cents')::integer <> 391 THEN
    RAISE EXCEPTION 'Payment attempt is not bound to the approved amount';
  END IF;
  IF NOT public.claim_deal_payment((v_payment->>'id')::uuid) THEN
    RAISE EXCEPTION 'Could not claim the approved payment';
  END IF;
  BEGIN
    PERFORM public.finalise_deal_payment(
      v_id, 'cf200000-0000-0000-0000-000000000002',
      v_payment->>'reference', 'test-transaction', 390, 'ZAR', now()
    );
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'Payment does not match this deal%' THEN RAISE; END IF;
    v_blocked := true;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'Mismatched payment was accepted'; END IF;
  PERFORM public.finalise_deal_payment(
    v_id, 'cf200000-0000-0000-0000-000000000002',
    v_payment->>'reference', 'test-transaction', 391, 'ZAR', now()
  );
  IF NOT EXISTS (
    SELECT 1 FROM public.deal_authorizations
    WHERE id = v_id AND status = 'completed' AND amount = 3.91
      AND payment_reference = v_payment->>'reference'
  ) THEN RAISE EXCEPTION 'Verified payment was not finalized'; END IF;
END;
$$;

ROLLBACK;
