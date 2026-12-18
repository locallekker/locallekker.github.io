-- Run against a disposable migrated Supabase database.
BEGIN;
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);
INSERT INTO auth.users(id, email, raw_user_meta_data) VALUES
  ('cf100000-0000-0000-0000-000000000001', 'pricing-partner@example.test', '{}'),
  ('cf100000-0000-0000-0000-000000000002', 'pricing-member@example.test', '{}');
INSERT INTO public.profiles(id, email, name, surname, role, subscription, date_of_birth) VALUES
  ('cf100000-0000-0000-0000-000000000001', 'pricing-partner@example.test', 'Pricing', 'Partner', 'trusted_partner', 'active', NULL),
  ('cf100000-0000-0000-0000-000000000002', 'pricing-member@example.test', 'Pricing', 'Member', 'member', 'active', now() - INTERVAL '20 years')
ON CONFLICT(id) DO UPDATE SET subscription = 'active', date_of_birth = excluded.date_of_birth;
SELECT set_config('request.jwt.claim.sub', 'cf100000-0000-0000-0000-000000000001', true);
SELECT set_config('request.jwt.claims', '{"sub":"cf100000-0000-0000-0000-000000000001","role":"authenticated"}', true);

DO $$
DECLARE
  v_partner UUID := 'cf100000-0000-0000-0000-000000000001';
  v_member UUID := 'cf100000-0000-0000-0000-000000000002';
  v_business UUID := gen_random_uuid();
  v_deal UUID := gen_random_uuid();
  v_birthday_deal UUID := gen_random_uuid();
  v_session UUID := gen_random_uuid();
  v_redemption UUID;
  v_retry UUID;
  v_key UUID := gen_random_uuid();
  v_rejected BOOLEAN := FALSE;
BEGIN
  INSERT INTO public.businesses(id, owner_member_id, name, category)
    VALUES (v_business, v_partner, 'Pricing fixture', 'Retail');
  INSERT INTO public.trusted_partner_discounts(
    id, business_id, trusted_partner_id, name, description, item_name,
    item_price, percentage, deal_type, deal_category, custom_data
  ) VALUES (
    v_deal, v_business, v_partner, 'Bundle', 'Bundle', 'Bundle',
    95, 0, 'buy_get', 'Retail',
    '{"buy_item_price":95,"free_item_value":30,"total_price":95}'
  );
  INSERT INTO public.partner_qr_redemption_sessions(id, business_id, partner_user_id, member_id)
    VALUES (v_session, v_business, v_partner, v_member);

  v_redemption := public.redeem_deal_via_redemption_session(
    v_business, v_session, v_deal,
    jsonb_build_object('original_bill_amount', 250, 'tip_amount', 0,
      'redemption_session_id', v_session, 'checkout', '{"quantity":2}'::JSONB),
    190, v_key
  );
  IF NOT EXISTS (
    SELECT 1 FROM public.deal_authorizations
    WHERE id = v_redemption AND amount = 190 AND applied_discount_amount = 60
  ) OR NOT EXISTS (
    SELECT 1 FROM public.partner_qr_redemption_sessions
    WHERE id = v_session AND redemption_id = v_redemption AND redeemed_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'Bundle redemption did not save R60 on a R250 regular total';
  END IF;
  IF (SELECT count(*) FROM public.deal_receipts
      WHERE deal_authorization_id = v_redemption
        AND member_id = v_member AND trusted_partner_id = v_partner
        AND amount = 190 AND payment_method = 'pos') <> 1
     OR (SELECT count(*) FROM public.virtual_receipts
         WHERE deal_authorization_id = v_redemption) <> 1
     OR (SELECT count(*) FROM public.member_receipts mr
         JOIN public.virtual_receipts vr ON vr.id = mr.virtual_receipt_id
         WHERE vr.deal_authorization_id = v_redemption AND mr.member_id = v_member
           AND mr.amount = 190) <> 1 THEN
    RAISE EXCEPTION 'QR redemption did not issue all receipts';
  END IF;
  v_retry := public.redeem_deal_via_redemption_session(
    v_business, v_session, v_deal,
    jsonb_build_object('original_bill_amount', 250, 'tip_amount', 0,
      'redemption_session_id', v_session, 'checkout', '{"quantity":2}'::JSONB),
    190, v_key
  );
  IF v_retry <> v_redemption OR
     (SELECT count(*) FROM public.deal_receipts WHERE deal_authorization_id = v_redemption) <> 1 OR
     (SELECT count(*) FROM public.virtual_receipts WHERE deal_authorization_id = v_redemption) <> 1 THEN
    RAISE EXCEPTION 'Retry created duplicate QR redemption receipts';
  END IF;

  UPDATE public.trusted_partner_discounts
    SET custom_data = '{"buy_item_price":95,"free_item_value":30}', fixed_amount = 30
    WHERE id = v_deal;
  v_session := gen_random_uuid();
  INSERT INTO public.partner_qr_redemption_sessions(id, business_id, partner_user_id, member_id)
    VALUES (v_session, v_business, v_partner, v_member);
  v_redemption := public.redeem_deal_via_redemption_session(
    v_business, v_session, v_deal,
    jsonb_build_object('original_bill_amount', 125, 'tip_amount', 0,
      'redemption_session_id', v_session, 'checkout', '{"quantity":1}'::JSONB),
    95, gen_random_uuid()
  );
  IF NOT EXISTS (
    SELECT 1 FROM public.deal_authorizations
    WHERE id = v_redemption AND amount = 95 AND applied_discount_amount = 30
  ) THEN
    RAISE EXCEPTION 'Edited bundle without total_price was not priced correctly';
  END IF;

  UPDATE public.trusted_partner_discounts
    SET item_price = 0, fixed_amount = NULL,
        custom_data = '{"pricing_model":"qualifying_gift_v1","minimum_spend":5000,"free_item_name":"Board"}'
    WHERE id = v_deal;
  v_session := gen_random_uuid();
  INSERT INTO public.partner_qr_redemption_sessions(id, business_id, partner_user_id, member_id)
    VALUES (v_session, v_business, v_partner, v_member);
  v_rejected := FALSE;
  BEGIN
    PERFORM public.redeem_deal_via_redemption_session(
      v_business, v_session, v_deal,
      jsonb_build_object('original_bill_amount', 4999, 'tip_amount', 0,
        'redemption_session_id', v_session, 'checkout', '{"quantity":1,"unit_price":4999}'::jsonb),
      4999, gen_random_uuid()
    );
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE '%minimum spend%' THEN RAISE; END IF;
    v_rejected := TRUE;
  END;
  IF NOT v_rejected THEN RAISE EXCEPTION 'A purchase below the minimum was accepted'; END IF;
  v_redemption := public.redeem_deal_via_redemption_session(
    v_business, v_session, v_deal,
    jsonb_build_object('original_bill_amount', 5200, 'tip_amount', 0,
      'redemption_session_id', v_session, 'checkout', '{"quantity":1,"unit_price":5200}'::jsonb),
    5200, gen_random_uuid()
  );
  IF NOT EXISTS (
    SELECT 1 FROM public.deal_authorizations
    WHERE id = v_redemption AND amount = 5200 AND applied_discount_amount = 0
  ) THEN RAISE EXCEPTION 'A qualifying gift without a stated value was not redeemed'; END IF;

  UPDATE public.trusted_partner_discounts
    SET deal_type = 'restaurant_set_menu',
        custom_data = '{"normal_price":70,"set_price":50}',
        schedule_data = '{"type":"weekly"}',
        fixed_amount = NULL
    WHERE id = v_deal;
  BEGIN
    PERFORM public.restaurant_deal_discount(
      v_deal, v_member,
      '{"original_bill_amount":60,"restaurant":{"inputs":{"menu_qty":1}}}'
    );
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM NOT LIKE 'RESTAURANT_DEAL_INVALID: The bill must include%' THEN
      RAISE;
    END IF;
    v_rejected := TRUE;
  END;
  IF NOT v_rejected OR public.restaurant_deal_discount(
    v_deal, v_member,
    '{"original_bill_amount":70,"restaurant":{"inputs":{"menu_qty":1}}}'
  ) <> 20 THEN
    RAISE EXCEPTION 'Set-menu bill validation or discount is incorrect';
  END IF;

  INSERT INTO public.trusted_partner_discounts(
    id, business_id, trusted_partner_id, name, description, item_name,
    item_price, percentage, deal_type, deal_category, custom_data, schedule_data
  ) VALUES (
    v_birthday_deal, v_business, v_partner, 'Birthday', 'Birthday', 'Bill',
    0, 10, 'restaurant_birthday', 'Retail',
    '{"reward":"percent","percentage":10}', '{"type":"weekly"}'
  );
  v_session := gen_random_uuid();
  INSERT INTO public.partner_qr_redemption_sessions(id, business_id, partner_user_id, member_id)
    VALUES (v_session, v_business, v_partner, v_member);
  v_redemption := public.redeem_deal_via_redemption_session(
    v_business, v_session, v_birthday_deal,
    jsonb_build_object(
      'original_bill_amount', 100, 'tip_amount', 0,
      'redemption_session_id', v_session,
      'restaurant', '{"inputs":{}}'::JSONB
    ),
    90, gen_random_uuid()
  );
  IF NOT EXISTS (
    SELECT 1 FROM public.deal_authorizations
    WHERE id = v_redemption AND member_id = v_member
      AND amount = 90 AND applied_discount_amount = 10
  ) THEN
    RAISE EXCEPTION 'Birthday QR redemption did not validate the member';
  END IF;
END;
$$;
ROLLBACK;
