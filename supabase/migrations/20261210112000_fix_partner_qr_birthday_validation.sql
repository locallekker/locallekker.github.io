-- Validate partner QR birthday deals against the verified member.
BEGIN;

CREATE OR REPLACE FUNCTION public.validate_restaurant_deal_request()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_request_role TEXT := coalesce(auth.jwt() ->> 'role', '');
  v_type TEXT;
  v_schedule JSONB;
  v_active BOOLEAN;
  v_bill NUMERIC;
  v_tip NUMERIC;
  v_expected NUMERIC;
  v_total NUMERIC;
BEGIN
  IF NEW.discount_id IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT d.deal_type, d.schedule_data, d.is_active
    INTO v_type, v_schedule, v_active
  FROM public.trusted_partner_discounts d
  WHERE d.id = NEW.discount_id;

  IF NOT FOUND OR coalesce(v_type, '') NOT LIKE 'restaurant\_%' THEN
    RETURN NEW;
  END IF;

  NEW.deal_type := v_type;

  IF v_request_role NOT IN ('anon', 'authenticated') THEN
    RETURN NEW;
  END IF;

  IF NOT coalesce(v_active, FALSE) THEN
    RAISE EXCEPTION 'RESTAURANT_DEAL_INACTIVE: This deal is no longer active.'
      USING ERRCODE = 'P0001';
  END IF;

  IF NOT public.restaurant_deal_is_available(v_schedule, now()) THEN
    RAISE EXCEPTION 'RESTAURANT_DEAL_UNAVAILABLE: This deal is not available right now.'
      USING ERRCODE = 'P0001';
  END IF;

  IF NEW.bill_data IS NULL OR jsonb_typeof(NEW.bill_data) <> 'object' THEN
    RAISE EXCEPTION 'RESTAURANT_DEAL_INVALID: Please enter your bill details.'
      USING ERRCODE = 'P0001';
  END IF;

  v_bill := public._rd_num(NEW.bill_data, 'original_bill_amount', 0);
  v_tip := public._rd_num(NEW.bill_data, 'tip_amount', 0);
  IF v_tip < 0 OR v_tip > greatest(v_bill, 0) THEN
    RAISE EXCEPTION 'RESTAURANT_DEAL_INVALID: Please check the tip amount.'
      USING ERRCODE = 'P0001';
  END IF;

  v_expected := public.restaurant_deal_discount(
    NEW.discount_id,
    CASE WHEN NEW.bill_data ->> 'source' = 'partner_qr'
      THEN NEW.member_id ELSE coalesce(auth.uid(), NEW.member_id) END,
    NEW.bill_data,
    now()
  );
  v_total := round(v_bill - v_expected + v_tip, 2);

  IF abs(coalesce(NEW.applied_discount_amount, -1) - v_expected) > 0.02
     OR abs(coalesce(NEW.amount, -1) - v_total) > 0.02 THEN
    RAISE EXCEPTION 'RESTAURANT_DEAL_MISMATCH: The deal amount has changed. Please reopen the deal and try again.'
      USING ERRCODE = 'P0001';
  END IF;

  IF NEW.payment_method = 'in_app' AND v_total <= 0 THEN
    RAISE EXCEPTION 'RESTAURANT_DEAL_INVALID: Nothing to pay in the app. Please choose Pay in store.'
      USING ERRCODE = 'P0001';
  END IF;

  NEW.applied_discount_amount := v_expected;
  NEW.amount := v_total;
  NEW.bill_data := NEW.bill_data || jsonb_build_object(
    'discount_amount', v_expected,
    'final_amount', v_total
  );

  RETURN NEW;
END;
$$;

COMMIT;
