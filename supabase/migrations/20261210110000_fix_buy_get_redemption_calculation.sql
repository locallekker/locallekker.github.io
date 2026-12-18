-- Include the free item value in the regular bundle price.
BEGIN;

CREATE TABLE public.qualifying_gift_redemption_guard (
  transaction_id bigint NOT NULL,
  session_id uuid NOT NULL,
  redemption_key uuid NOT NULL,
  PRIMARY KEY (transaction_id, session_id, redemption_key)
);
ALTER TABLE public.qualifying_gift_redemption_guard ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.qualifying_gift_redemption_guard FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.consume_partner_qr_redemption_session()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_session_id uuid;
  v_bill numeric;
  v_extras numeric;
BEGIN
  IF coalesce(NEW.bill_data->>'source', '') <> 'partner_qr' THEN RETURN NEW; END IF;
  BEGIN
    v_session_id := nullif(NEW.bill_data->>'redemption_session_id', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN
    v_session_id := NULL;
  END;
  IF v_session_id IS NULL OR auth.uid() IS NULL THEN
    RAISE EXCEPTION 'QR_REDEMPTION_SESSION_INVALID: Please scan the member QR code again.'
      USING ERRCODE = 'P0001';
  END IF;
  v_bill := coalesce(nullif(NEW.bill_data->>'original_bill_amount', '')::numeric, 0);
  v_extras := coalesce(nullif(NEW.bill_data->'checkout'->>'extras_amount', '')::numeric, 0);
  IF v_extras < 0 OR v_extras > v_bill
     OR length(coalesce(NEW.bill_data->'checkout'->>'adjustments_note', '')) > 500 THEN
    RAISE EXCEPTION 'QR_REDEMPTION_INVALID: Check the extras or adjustment details.'
      USING ERRCODE = 'P0001';
  END IF;
  IF coalesce(NEW.applied_discount_amount, 0) <= 0 AND NOT EXISTS (
    SELECT 1 FROM public.qualifying_gift_redemption_guard
    WHERE transaction_id = txid_current() AND session_id = v_session_id
      AND redemption_key = NEW.qr_redemption_key
  ) THEN
    RAISE EXCEPTION 'QR_REDEMPTION_INVALID: This bill does not qualify for savings from this deal.'
      USING ERRCODE = 'P0001';
  END IF;
  UPDATE public.partner_qr_redemption_sessions SET redeemed_at = now(), redemption_id = NEW.id
    WHERE id = v_session_id AND business_id = NEW.business_id
      AND partner_user_id = auth.uid() AND member_id = NEW.member_id
      AND redeemed_at IS NULL AND expires_at > now();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'QR_REDEMPTION_SESSION_EXPIRED: Please scan the member QR code again.'
      USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.redeem_deal_via_member_qr(
  p_business_id UUID,
  p_qr_payload TEXT,
  p_discount_id UUID,
  p_checkout JSONB,
  p_pos_total NUMERIC,
  p_idempotency_key UUID
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_member JSONB;
  v_member_id UUID;
  v_owner_id UUID;
  v_deal public.trusted_partner_discounts%ROWTYPE;
  v_bill NUMERIC;
  v_tip NUMERIC;
  v_qty NUMERIC;
  v_unit_price NUMERIC;
  v_deal_price NUMERIC;
  v_discount NUMERIC;
  v_total NUMERIC;
  v_excluded NUMERIC;
  v_id UUID;
  v_existing RECORD;
  v_data JSONB;
  v_qualifying_gift boolean;
  v_gift_value numeric;
  v_minimum numeric;
BEGIN
  IF p_idempotency_key IS NULL THEN
    RAISE EXCEPTION 'QR_REDEMPTION_INVALID: Missing redemption key.'
      USING ERRCODE = 'P0001';
  END IF;

  v_member := public.verify_member_qr_for_partner(p_business_id, p_qr_payload);
  v_member_id := (v_member ->> 'member_id')::UUID;

  SELECT b.owner_member_id
    INTO v_owner_id
  FROM public.businesses b
  WHERE b.id = p_business_id;

  SELECT *
    INTO v_deal
  FROM public.trusted_partner_discounts d
  WHERE d.id = p_discount_id
    AND d.business_id = p_business_id
    AND d.is_active;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'QR_REDEMPTION_DEAL_UNAVAILABLE: This deal is no longer available.'
      USING ERRCODE = 'P0001';
  END IF;
  v_qualifying_gift := v_deal.deal_type = 'buy_get'
    AND v_deal.custom_data->>'pricing_model' = 'qualifying_gift_v1';

  IF v_deal.deal_type IN ('website_redirect', 'booking_redirect') THEN
    RAISE EXCEPTION 'QR_REDEMPTION_DEAL_UNAVAILABLE: This deal cannot be redeemed at the till.'
      USING ERRCODE = 'P0001';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended(v_member_id::TEXT || ':' || p_discount_id::TEXT, 0)
  );

  IF NOT public.restaurant_deal_is_available(v_deal.schedule_data, now()) THEN
    RAISE EXCEPTION 'QR_REDEMPTION_DEAL_UNAVAILABLE: This deal is not available at this time.'
      USING ERRCODE = 'P0001';
  END IF;

  IF jsonb_typeof(p_checkout) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION 'QR_REDEMPTION_INVALID: Enter the checkout details.'
      USING ERRCODE = 'P0001';
  END IF;

  v_bill := coalesce(nullif(p_checkout ->> 'original_bill_amount', '')::NUMERIC, 0);
  v_tip := coalesce(nullif(p_checkout ->> 'tip_amount', '')::NUMERIC, 0);
  IF v_bill <= 0 OR v_bill > 100000 OR v_tip < 0 OR v_tip > v_bill THEN
    RAISE EXCEPTION 'QR_REDEMPTION_INVALID: Check the bill and tip amounts.'
      USING ERRCODE = 'P0001';
  END IF;

  IF coalesce(v_deal.deal_type, '') LIKE 'restaurant\_%' THEN
    v_discount := public.restaurant_deal_discount(
      p_discount_id,
      v_member_id,
      p_checkout,
      now()
    );
  ELSIF v_deal.is_bill_discount THEN
    v_excluded := coalesce(
      nullif(p_checkout -> 'checkout' ->> 'excluded_amount', '')::NUMERIC,
      0
    );
    IF v_excluded < 0 OR v_excluded > v_bill THEN
      RAISE EXCEPTION 'QR_REDEMPTION_INVALID: Excluded items cannot exceed the bill.'
        USING ERRCODE = 'P0001';
    END IF;
    IF coalesce((v_deal.bill_discount_data ->> 'isPercentage')::BOOLEAN, FALSE) THEN
      v_discount := (v_bill - v_excluded)
        * greatest(0, least(v_deal.percentage, 100)) / 100;
    ELSE
      v_discount := least(greatest(coalesce(v_deal.fixed_amount, 0), 0), v_bill - v_excluded);
    END IF;
  ELSE
    v_qty := coalesce(nullif(p_checkout -> 'checkout' ->> 'quantity', '')::NUMERIC, 0);
    IF v_qty <= 0 OR v_qty > (
      CASE WHEN v_deal.is_weight_based THEN 200000 ELSE 200 END
    ) THEN
      RAISE EXCEPTION 'QR_REDEMPTION_INVALID: Check the quantity or weight.'
        USING ERRCODE = 'P0001';
    END IF;

    IF (v_deal.requires_manual_price AND v_deal.deal_type = 'percent_item')
       OR (v_qualifying_gift AND
           (v_deal.custom_data->>'minimum_spend' IS NOT NULL
            OR v_deal.custom_data->>'buy_item_price' IS NULL)) THEN
      v_unit_price := coalesce(
        nullif(p_checkout -> 'checkout' ->> 'unit_price', '')::NUMERIC,
        0
      );
      IF v_unit_price <= 0 OR v_unit_price > 100000
         OR v_unit_price <> round(v_unit_price, 2) THEN
        RAISE EXCEPTION 'QR_REDEMPTION_INVALID: Enter a valid item price.'
          USING ERRCODE = 'P0001';
      END IF;
    ELSE
      v_unit_price := v_deal.item_price;
    END IF;

    IF v_deal.is_weight_based THEN
      v_qty := v_qty / 1000;
    END IF;

    IF v_qualifying_gift THEN
      v_minimum := (v_deal.custom_data->>'minimum_spend')::numeric;
      IF v_minimum IS NOT NULL AND (v_qty <> 1 OR v_unit_price < v_minimum) THEN
        RAISE EXCEPTION 'QR_REDEMPTION_INVALID: The purchase does not meet the minimum spend.'
          USING ERRCODE = 'P0001';
      END IF;
      v_gift_value := coalesce((v_deal.custom_data->>'free_item_value')::numeric, 0);
      IF v_bill < round((v_unit_price + v_gift_value) * v_qty, 2) THEN
        RAISE EXCEPTION 'QR_REDEMPTION_INVALID: The bill must include the qualifying purchase and gift value.'
          USING ERRCODE = 'P0001';
      END IF;
      v_discount := v_gift_value * v_qty;
    ELSIF v_deal.deal_type IN ('buy_get', 'buyget') THEN
      v_deal_price := coalesce(
        nullif(v_deal.custom_data ->> 'total_price', '')::NUMERIC,
        nullif(v_deal.custom_data ->> 'buy_item_price', '')::NUMERIC,
        v_unit_price
      );
      v_discount := greatest(
        0,
        coalesce(nullif(v_deal.custom_data ->> 'buy_item_price', '')::NUMERIC, v_unit_price)
          + coalesce(nullif(v_deal.custom_data ->> 'free_item_value', '')::NUMERIC, v_deal.fixed_amount, 0)
          - v_deal_price
      ) * v_qty;
    ELSE
      IF v_deal.requires_manual_price AND v_deal.deal_type = 'percent_item' THEN
        v_discount := v_unit_price * greatest(0, least(v_deal.percentage, 100)) / 100;
      ELSIF coalesce(v_deal.fixed_amount, 0) > 0 THEN
        v_discount := least(v_deal.fixed_amount, v_unit_price);
      ELSE
        v_discount := v_unit_price * greatest(0, least(v_deal.percentage, 100)) / 100;
      END IF;
      v_discount := v_discount * v_qty;
    END IF;
  END IF;

  v_discount := round(greatest(0, least(v_discount, v_bill)), 2);
  v_total := round(v_bill - v_discount + v_tip, 2);
  IF p_pos_total IS NULL OR abs(p_pos_total - v_total) > 0.01 THEN
    RAISE EXCEPTION 'QR_REDEMPTION_POS_MISMATCH: Till total must match the calculated total of R%.',
      to_char(v_total, 'FM999999990.00')
      USING ERRCODE = 'P0001';
  END IF;

  SELECT a.id, a.member_id, a.discount_id, a.business_id, a.amount, a.bill_data
    INTO v_existing
  FROM public.deal_authorizations a
  WHERE a.qr_redemption_key = p_idempotency_key;

  IF FOUND THEN
    IF v_existing.member_id <> v_member_id
       OR v_existing.discount_id <> p_discount_id
       OR v_existing.business_id <> p_business_id
       OR v_existing.amount <> v_total
       OR (v_existing.bill_data - 'source' - 'discount_amount' - 'final_amount' - 'pos_total')
          <> p_checkout THEN
      RAISE EXCEPTION 'QR_REDEMPTION_KEY_REUSED: This checkout was already submitted.'
        USING ERRCODE = 'P0001';
    END IF;
    RETURN v_existing.id;
  END IF;

  IF v_deal.is_once_off AND EXISTS (
    SELECT 1
    FROM public.deal_authorizations a
    WHERE a.member_id = v_member_id
      AND a.discount_id = p_discount_id
      AND a.status IN ('pending', 'approved', 'completed')
  ) THEN
    RAISE EXCEPTION 'QR_REDEMPTION_ALREADY_USED: This member has already used this one-time deal.'
      USING ERRCODE = 'P0001';
  END IF;

  v_data := p_checkout || jsonb_build_object(
    'source', 'partner_qr',
    'discount_amount', v_discount,
    'final_amount', v_total,
    'pos_total', p_pos_total
  );

  IF v_qualifying_gift AND v_discount = 0 THEN
    INSERT INTO public.qualifying_gift_redemption_guard
      VALUES (txid_current(), (v_member->>'redemption_session_id')::uuid, p_idempotency_key);
  END IF;

  INSERT INTO public.deal_authorizations (
    member_id,
    trusted_partner_id,
    business_id,
    discount_id,
    status,
    authorization_type,
    payment_method,
    amount,
    quantity,
    member_entered_price,
    applied_discount_amount,
    deal_type,
    deal_snapshot,
    bill_data,
    notes,
    completed_at,
    qr_redemption_key
  )
  VALUES (
    v_member_id,
    v_owner_id,
    p_business_id,
    p_discount_id,
    'completed',
    'in_store',
    'pos',
    v_total,
    CASE
      WHEN coalesce(v_deal.deal_type, '') LIKE 'restaurant\_%' THEN NULL
      ELSE coalesce(nullif(p_checkout -> 'checkout' ->> 'quantity', '')::NUMERIC, 1)::INT
    END,
    CASE
      WHEN v_deal.requires_manual_price OR v_qualifying_gift THEN
        nullif(p_checkout -> 'checkout' ->> 'unit_price', '')::NUMERIC
      ELSE NULL
    END,
    v_discount,
    v_deal.deal_type,
    to_jsonb(v_deal),
    v_data,
    'Partner QR redemption',
    now(),
    p_idempotency_key
  )
  ON CONFLICT (qr_redemption_key)
    WHERE qr_redemption_key IS NOT NULL
    DO NOTHING
  RETURNING id INTO v_id;

  DELETE FROM public.qualifying_gift_redemption_guard
    WHERE transaction_id = txid_current() AND redemption_key = p_idempotency_key;

  IF v_id IS NULL THEN
    SELECT a.id, a.member_id, a.discount_id, a.business_id, a.amount, a.bill_data
      INTO v_existing
    FROM public.deal_authorizations a
    WHERE a.qr_redemption_key = p_idempotency_key;
    IF NOT FOUND
       OR v_existing.member_id <> v_member_id
       OR v_existing.discount_id <> p_discount_id
       OR v_existing.business_id <> p_business_id
       OR v_existing.amount <> v_total
       OR (v_existing.bill_data - 'source' - 'discount_amount' - 'final_amount' - 'pos_total')
          <> p_checkout THEN
      RAISE EXCEPTION 'QR_REDEMPTION_KEY_REUSED: This checkout was already submitted.'
        USING ERRCODE = 'P0001';
    END IF;
    RETURN v_existing.id;
  END IF;

  RETURN v_id;
END;
$$;

COMMIT;
