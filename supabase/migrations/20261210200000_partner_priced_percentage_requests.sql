-- New percentage-item requests are priced by the partner before approval.
BEGIN;

ALTER TABLE public.deal_authorizations
  ADD COLUMN IF NOT EXISTS requires_partner_price boolean NOT NULL DEFAULT false;

CREATE TABLE public.partner_pricing_guard (
  transaction_id bigint NOT NULL,
  authorization_id uuid NOT NULL,
  PRIMARY KEY (transaction_id, authorization_id)
);
ALTER TABLE public.partner_pricing_guard ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.partner_pricing_guard FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.guard_partner_priced_deal()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_deal public.trusted_partner_discounts;
  v_guarded boolean;
  v_is_partner boolean;
  v_is_priced_percentage boolean;
  v_is_priced_gift boolean;
  v_is_fixed_gift boolean;
  v_total numeric;
  v_saving numeric;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.discount_id IS NULL THEN
      NEW.requires_partner_price := false;
      RETURN NEW;
    END IF;
    SELECT * INTO v_deal FROM public.trusted_partner_discounts
      WHERE id = NEW.discount_id FOR SHARE;
    v_is_priced_percentage := coalesce(v_deal.deal_type = 'percent_item'
      AND coalesce(v_deal.requires_manual_price, false), false);
    v_is_priced_gift := coalesce(v_deal.deal_type = 'buy_get'
      AND v_deal.custom_data->>'pricing_model' = 'qualifying_gift_v1'
      AND (v_deal.custom_data->>'minimum_spend' IS NOT NULL
           OR v_deal.custom_data->>'buy_item_price' IS NULL), false);
    v_is_fixed_gift := coalesce(v_deal.deal_type = 'buy_get'
      AND v_deal.custom_data->>'pricing_model' = 'qualifying_gift_v1'
      AND v_deal.custom_data->>'minimum_spend' IS NULL
      AND v_deal.custom_data->>'buy_item_price' IS NOT NULL, false);
    IF NOT (v_is_priced_percentage OR v_is_priced_gift OR v_is_fixed_gift) THEN
      NEW.requires_partner_price := false;
      RETURN NEW;
    END IF;
    IF v_deal.is_once_off THEN
      PERFORM pg_advisory_xact_lock(
        hashtextextended(NEW.member_id::text || ':' || NEW.discount_id::text, 0)
      );
      IF EXISTS (
        SELECT 1 FROM public.deal_authorizations a
        WHERE a.member_id = NEW.member_id AND a.discount_id = NEW.discount_id
          AND a.status IN ('pending', 'approved', 'pending_payment', 'completed')
      ) THEN
        RAISE EXCEPTION 'This once-off deal has already been requested or redeemed.'
          USING ERRCODE = 'P0001';
      END IF;
    END IF;
    -- QR redemptions are validated by the session-consumption trigger.
    IF coalesce(NEW.bill_data->>'source', '') = 'partner_qr' THEN
      NEW.requires_partner_price := false;
      RETURN NEW;
    END IF;
    IF v_is_priced_percentage AND NEW.payment_method = 'in_app'
       AND v_deal.percentage >= 100 THEN
      RAISE EXCEPTION 'PARTNER_PRICE_INVALID: Free deals must be redeemed in store.'
        USING ERRCODE = 'P0001';
    END IF;
    IF v_is_fixed_gift THEN
      v_total := round((v_deal.custom_data->>'buy_item_price')::numeric * NEW.quantity, 2);
      v_saving := round((v_deal.custom_data->>'free_item_value')::numeric * NEW.quantity, 2);
      IF v_deal.is_active IS DISTINCT FROM true OR NEW.status IS DISTINCT FROM 'pending'
         OR NEW.payment_method IS NULL OR NEW.payment_method NOT IN ('in_app', 'pos')
         OR NEW.quantity IS NULL OR NEW.quantity < 1 OR NEW.quantity > 200
         OR (v_deal.is_once_off AND NEW.quantity <> 1)
         OR NEW.member_id IS DISTINCT FROM auth.uid()
         OR NEW.business_id IS DISTINCT FROM v_deal.business_id
         OR NEW.trusted_partner_id IS DISTINCT FROM v_deal.trusted_partner_id
         OR NEW.deal_snapshot->>'terms_revision' IS DISTINCT FROM v_deal.terms_revision::text
         OR NEW.amount IS DISTINCT FROM v_total
         OR NEW.approved_at IS NOT NULL OR NEW.completed_at IS NOT NULL
         OR NEW.payment_completed_at IS NOT NULL OR NEW.payment_reference IS NOT NULL
         OR NEW.bill_data IS NOT NULL THEN
        RAISE EXCEPTION 'GIFT_PRICE_INVALID: Reopen the deal and check the purchase price.'
          USING ERRCODE = 'P0001';
      END IF;
      NEW.requires_partner_price := false;
      NEW.deal_type := v_deal.deal_type;
      NEW.deal_snapshot := to_jsonb(v_deal);
      NEW.applied_discount_amount := v_saving;
      NEW.member_entered_price := (v_deal.custom_data->>'buy_item_price')::numeric
        + coalesce((v_deal.custom_data->>'free_item_value')::numeric, 0);
      NEW.is_once_off := coalesce(v_deal.is_once_off, false);
      RETURN NEW;
    END IF;
    IF v_deal.is_active IS DISTINCT FROM true OR NEW.status IS DISTINCT FROM 'pending'
       OR NEW.payment_method IS NULL OR NEW.payment_method NOT IN ('in_app', 'pos')
       OR NEW.amount IS NOT NULL OR NEW.member_entered_price IS NOT NULL
       OR NEW.applied_discount_amount IS NOT NULL
       OR NEW.approved_at IS NOT NULL OR NEW.completed_at IS NOT NULL
       OR NEW.payment_completed_at IS NOT NULL OR NEW.payment_reference IS NOT NULL
       OR NEW.bill_data IS NOT NULL
       OR NEW.quantity IS NULL OR NEW.quantity < 1
       OR NEW.quantity > (CASE WHEN v_deal.is_weight_based THEN 200000 ELSE 200 END)
       OR (v_is_priced_gift AND v_deal.custom_data->>'minimum_spend' IS NOT NULL
           AND NEW.quantity <> 1)
       OR (v_deal.is_once_off AND NOT coalesce(v_deal.is_weight_based, false)
           AND NEW.quantity <> 1)
       OR NEW.member_id IS DISTINCT FROM auth.uid()
       OR NEW.business_id IS DISTINCT FROM v_deal.business_id
       OR NEW.trusted_partner_id IS DISTINCT FROM v_deal.trusted_partner_id THEN
      RAISE EXCEPTION 'PARTNER_PRICE_REQUIRED: Update the app and request the partner-priced deal again.'
        USING ERRCODE = 'P0001';
    END IF;
    NEW.requires_partner_price := true;
    NEW.deal_type := v_deal.deal_type;
    NEW.deal_snapshot := to_jsonb(v_deal);
    NEW.is_once_off := coalesce(v_deal.is_once_off, false);
    RETURN NEW;
  END IF;

  v_is_fixed_gift := coalesce(NOT OLD.requires_partner_price AND OLD.deal_type = 'buy_get'
    AND OLD.deal_snapshot->'custom_data'->>'pricing_model' = 'qualifying_gift_v1'
    AND coalesce(OLD.bill_data->>'source', '') <> 'partner_qr', false);
  IF NOT OLD.requires_partner_price AND NOT v_is_fixed_gift THEN
    IF NEW.requires_partner_price THEN
      RAISE EXCEPTION 'Invalid partner-priced request' USING ERRCODE = 'P0001';
    END IF;
    RETURN NEW;
  END IF;
  SELECT EXISTS (
    SELECT 1 FROM public.partner_pricing_guard
    WHERE transaction_id = txid_current() AND authorization_id = OLD.id
  ) INTO v_guarded;
  SELECT EXISTS (
    SELECT 1 FROM public.businesses b
    WHERE b.id = OLD.business_id AND b.owner_member_id = auth.uid()
  ) INTO v_is_partner;
  IF NEW.requires_partner_price IS DISTINCT FROM OLD.requires_partner_price
     OR NEW.member_id IS DISTINCT FROM OLD.member_id
     OR NEW.business_id IS DISTINCT FROM OLD.business_id
     OR NEW.trusted_partner_id IS DISTINCT FROM OLD.trusted_partner_id
     OR NEW.discount_id IS DISTINCT FROM OLD.discount_id
     OR NEW.quantity IS DISTINCT FROM OLD.quantity
     OR NEW.payment_method IS DISTINCT FROM OLD.payment_method
     OR NEW.deal_type IS DISTINCT FROM OLD.deal_type
     OR NEW.deal_snapshot IS DISTINCT FROM OLD.deal_snapshot
     OR NEW.bill_data IS DISTINCT FROM OLD.bill_data
     OR NEW.is_once_off IS DISTINCT FROM OLD.is_once_off
     OR (NEW.approved_at IS DISTINCT FROM OLD.approved_at AND NOT v_guarded
         AND NOT (v_is_fixed_gift AND v_is_partner
                  AND OLD.status = 'pending' AND NEW.status = 'approved'))
     OR (auth.role() IS DISTINCT FROM 'service_role'
         AND (NEW.payment_completed_at IS DISTINCT FROM OLD.payment_completed_at
              OR NEW.payment_reference IS DISTINCT FROM OLD.payment_reference))
     OR (NEW.completed_at IS DISTINCT FROM OLD.completed_at
         AND auth.role() IS DISTINCT FROM 'service_role'
         AND NOT (v_is_partner AND OLD.payment_method = 'pos'
                  AND OLD.status = 'approved' AND NEW.status = 'completed'))
     OR ((NEW.amount, NEW.member_entered_price, NEW.applied_discount_amount)
          IS DISTINCT FROM (OLD.amount, OLD.member_entered_price, OLD.applied_discount_amount)
         AND NOT v_guarded)
     OR (OLD.status = 'pending'
         AND (NEW.status IS NULL OR NEW.status NOT IN ('pending', 'rejected', 'cancelled'))
         AND NOT v_guarded
         AND NOT (v_is_fixed_gift AND v_is_partner AND NEW.status = 'approved'))
     OR (NEW.status = 'completed' AND OLD.status IS DISTINCT FROM 'completed'
         AND auth.role() IS DISTINCT FROM 'service_role'
         AND NOT (v_is_partner AND OLD.payment_method = 'pos'
                  AND OLD.status = 'approved'))
     OR (OLD.status IS DISTINCT FROM 'pending' AND NEW.status = 'pending') THEN
    RAISE EXCEPTION 'PARTNER_PRICE_LOCKED: This request must be priced and approved by the partner.'
      USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER zzz_guard_partner_priced_deal_insert
BEFORE INSERT ON public.deal_authorizations
FOR EACH ROW EXECUTE FUNCTION public.guard_partner_priced_deal();
CREATE TRIGGER zzz_guard_partner_priced_deal_update
BEFORE UPDATE ON public.deal_authorizations
FOR EACH ROW EXECUTE FUNCTION public.guard_partner_priced_deal();

CREATE FUNCTION public.request_partner_priced_deal(
  p_discount_id uuid, p_payment_method text, p_quantity integer,
  p_terms_revision text, p_notes text DEFAULT NULL
) RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path = public AS $$
DECLARE
  v_deal public.trusted_partner_discounts;
  v_auth public.deal_authorizations;
BEGIN
  IF auth.uid() IS NULL OR p_payment_method IS NULL
     OR p_payment_method NOT IN ('in_app', 'pos') THEN
    RAISE EXCEPTION 'Invalid deal request' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO STRICT v_deal FROM public.trusted_partner_discounts
    WHERE id = p_discount_id AND is_active AND (
      (deal_type = 'percent_item' AND requires_manual_price)
      OR (deal_type = 'buy_get' AND custom_data->>'pricing_model' = 'qualifying_gift_v1'
          AND (custom_data->>'minimum_spend' IS NOT NULL
               OR custom_data->>'buy_item_price' IS NULL))
    );
  IF v_deal.terms_revision::text IS DISTINCT FROM p_terms_revision THEN
    RAISE EXCEPTION 'DEAL_TERMS_CHANGED: This deal has changed. Reopen it and try again.'
      USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO public.deal_authorizations(
    member_id, discount_id, trusted_partner_id, business_id, payment_method,
    amount, quantity, deal_type, deal_snapshot, status, notes
  ) VALUES (
    auth.uid(), v_deal.id, v_deal.trusted_partner_id, v_deal.business_id,
    p_payment_method, NULL, p_quantity, v_deal.deal_type, to_jsonb(v_deal),
    'pending', p_notes
  ) RETURNING * INTO v_auth;
  RETURN to_jsonb(v_auth);
END;
$$;

CREATE FUNCTION public.approve_partner_priced_deal(
  p_authorization_id uuid, p_unit_price numeric
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_auth public.deal_authorizations;
  v_percentage numeric;
  v_quantity numeric;
  v_original numeric;
  v_saving numeric;
  v_total numeric;
  v_minimum numeric;
  v_gift_value numeric;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO STRICT v_auth FROM public.deal_authorizations
    WHERE id = p_authorization_id FOR UPDATE;
  IF NOT v_auth.requires_partner_price OR v_auth.status IS DISTINCT FROM 'pending'
     OR NOT EXISTS (
       SELECT 1 FROM public.businesses b
       WHERE b.id = v_auth.business_id AND b.owner_member_id = auth.uid()
     ) THEN
    RAISE EXCEPTION 'PARTNER_PRICE_UNAVAILABLE: This request cannot be approved.'
      USING ERRCODE = 'P0001';
  END IF;
  IF p_unit_price IS NULL OR p_unit_price <= 0 OR p_unit_price > 100000
     OR p_unit_price <> round(p_unit_price, 2) THEN
    RAISE EXCEPTION 'PARTNER_PRICE_INVALID: Enter a valid price with at most two decimal places.'
      USING ERRCODE = 'P0001';
  END IF;
  v_quantity := v_auth.quantity;
  IF v_auth.deal_type = 'buy_get' THEN
    v_minimum := (v_auth.deal_snapshot->'custom_data'->>'minimum_spend')::numeric;
    IF v_minimum IS NOT NULL AND p_unit_price < v_minimum THEN
      RAISE EXCEPTION 'PARTNER_PRICE_INVALID: The purchase does not meet the minimum spend.'
        USING ERRCODE = 'P0001';
    END IF;
    v_gift_value := (v_auth.deal_snapshot->'custom_data'->>'free_item_value')::numeric;
    v_saving := CASE WHEN v_gift_value IS NULL THEN NULL
                     ELSE round(v_gift_value * v_quantity, 2) END;
    v_total := round(p_unit_price * v_quantity, 2);
  ELSE
    v_percentage := (v_auth.deal_snapshot->>'percentage')::numeric;
    IF v_percentage IS NULL OR v_percentage <= 0 OR v_percentage > 100 THEN
      RAISE EXCEPTION 'PARTNER_PRICE_INVALID: The deal percentage is invalid.'
        USING ERRCODE = 'P0001';
    END IF;
    IF coalesce((v_auth.deal_snapshot->>'is_weight_based')::boolean, false) THEN
      v_quantity := v_quantity / 1000;
    END IF;
    v_original := round(p_unit_price * v_quantity, 2);
    v_saving := round(p_unit_price * v_quantity * v_percentage / 100, 2);
    v_total := greatest(v_original - v_saving, 0);
  END IF;
  IF v_total <= 0 AND v_auth.payment_method = 'in_app' THEN
    RAISE EXCEPTION 'PARTNER_PRICE_INVALID: A free deal cannot be paid in the app; request in-store payment instead.'
      USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO public.partner_pricing_guard VALUES (txid_current(), p_authorization_id);
  UPDATE public.deal_authorizations SET
    member_entered_price = p_unit_price,
    applied_discount_amount = v_saving,
    amount = v_total,
    status = 'approved',
    approved_at = now(),
    updated_at = now()
  WHERE id = p_authorization_id;
  DELETE FROM public.partner_pricing_guard
    WHERE transaction_id = txid_current() AND authorization_id = p_authorization_id;
END;
$$;

REVOKE ALL ON FUNCTION public.approve_partner_priced_deal(uuid, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.approve_partner_priced_deal(uuid, numeric) TO authenticated;
REVOKE ALL ON FUNCTION public.request_partner_priced_deal(uuid, text, integer, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.request_partner_priced_deal(uuid, text, integer, text, text) TO authenticated;

COMMIT;
