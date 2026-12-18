-- Prevent set-menu discounts against a bill below the normal menu price.
BEGIN;

CREATE OR REPLACE FUNCTION public.restaurant_deal_discount(
  p_discount_id UUID,
  p_member_id UUID,
  p_bill_data JSONB,
  p_at TIMESTAMPTZ DEFAULT now()
)
RETURNS NUMERIC
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_type TEXT;
  c JSONB;
  i JSONB := coalesce(p_bill_data -> 'restaurant' -> 'inputs', '{}'::JSONB);
  v_bill NUMERIC := public._rd_num(p_bill_data, 'original_bill_amount', 0);
  v_pct NUMERIC;
  v_amount NUMERIC;
  v_free INT;
  v_max INT;
  v_dob DATE;
  v_today DATE := (p_at AT TIME ZONE 'Africa/Johannesburg')::DATE;
  v_window INT;
  v_year INT;
  v_bday DATE;
  v_in_window BOOLEAN := FALSE;
  v_discount NUMERIC := 0;
BEGIN
  SELECT d.deal_type, coalesce(d.custom_data, '{}'::JSONB)
    INTO v_type, c
  FROM public.trusted_partner_discounts d
  WHERE d.id = p_discount_id;

  IF NOT FOUND OR coalesce(v_type, '') NOT LIKE 'restaurant\_%' THEN
    RAISE EXCEPTION 'RESTAURANT_DEAL_INVALID: This deal could not be found.'
      USING ERRCODE = 'P0001';
  END IF;

  IF v_bill <= 0 OR v_bill > 100000 THEN
    RAISE EXCEPTION 'RESTAURANT_DEAL_INVALID: Please enter your bill total.'
      USING ERRCODE = 'P0001';
  END IF;

  v_pct := greatest(0, least(public._rd_num(c, 'percentage', 0), 100));
  v_max := greatest(0, public._rd_num(c, 'max_free', 0)::INT);

  CASE v_type
    WHEN 'restaurant_food_percent' THEN
      v_amount := public._rd_num(i, 'excluded_amount', 0);
      IF v_amount < 0 OR v_amount > v_bill THEN
        RAISE EXCEPTION 'RESTAURANT_DEAL_INVALID: Excluded items cannot be more than the bill.'
          USING ERRCODE = 'P0001';
      END IF;
      v_discount := (v_bill - v_amount) * v_pct / 100;

    WHEN 'restaurant_happy_hour' THEN
      v_amount := public._rd_num(i, 'qualifying_amount', 0);
      IF v_amount < 0 OR v_amount > v_bill THEN
        RAISE EXCEPTION 'RESTAURANT_DEAL_INVALID: Happy hour items cannot be more than the bill.'
          USING ERRCODE = 'P0001';
      END IF;
      v_discount := v_amount * v_pct / 100;

    WHEN 'restaurant_bogo' THEN
      IF c ->> 'pricing_mode' = 'checkout' AND NOT EXISTS (
        SELECT 1 FROM public.trusted_partner_discounts d
        JOIN public.businesses b ON b.id = d.business_id
        WHERE d.id = p_discount_id AND b.owner_member_id = auth.uid()
      ) THEN
        RAISE EXCEPTION 'RESTAURANT_DEAL_PARTNER_CHECKOUT_REQUIRED: Show your member QR to the partner to redeem this deal in store.'
          USING ERRCODE = 'P0001';
      END IF;
      v_discount := public._rd_bogo_discount(c, i, v_bill);

    WHEN 'restaurant_set_menu' THEN
      IF round(public._rd_qty(i, 'menu_qty') * public._rd_num(c, 'normal_price', 0), 2) > v_bill THEN
        RAISE EXCEPTION 'RESTAURANT_DEAL_INVALID: The bill must include the normal price of each set menu.'
          USING ERRCODE = 'P0001';
      END IF;
      v_discount := public._rd_qty(i, 'menu_qty')
        * greatest(0, public._rd_num(c, 'normal_price', 0) - public._rd_num(c, 'set_price', 0));

    WHEN 'restaurant_kids_free' THEN
      v_free := least(
        public._rd_qty(i, 'kid_qty'),
        public._rd_qty(i, 'adult_qty') * greatest(1, public._rd_num(c, 'kids_per_adult', 1)::INT)
      );
      IF v_max > 0 THEN v_free := least(v_free, v_max); END IF;
      v_discount := v_free * greatest(0, public._rd_num(c, 'kid_meal_value', 0));

    WHEN 'restaurant_free_item' THEN
      v_free := least(
        public._rd_qty(i, 'free_qty'),
        public._rd_qty(i, 'qualifying_qty') * greatest(1, public._rd_num(c, 'free_per_qualifying', 1)::INT)
      );
      IF v_max > 0 THEN v_free := least(v_free, v_max); END IF;
      v_discount := v_free * greatest(0, public._rd_num(c, 'free_item_value', 0));

    WHEN 'restaurant_group' THEN
      IF public._rd_qty(i, 'party_size') < greatest(1, public._rd_num(c, 'min_party_size', 1)::INT) THEN
        RAISE EXCEPTION 'RESTAURANT_DEAL_GROUP_TOO_SMALL: This deal needs a table of at least % people.',
          greatest(1, public._rd_num(c, 'min_party_size', 1)::INT)
          USING ERRCODE = 'P0001';
      END IF;
      v_discount := v_bill * v_pct / 100;

    WHEN 'restaurant_birthday' THEN
      SELECT (p.date_of_birth AT TIME ZONE 'Africa/Johannesburg')::DATE
        INTO v_dob
      FROM public.profiles p
      WHERE p.id = p_member_id;

      IF v_dob IS NULL THEN
        RAISE EXCEPTION 'RESTAURANT_DEAL_BIRTHDAY_MISSING_DOB: Add your date of birth to your profile to use birthday deals.'
          USING ERRCODE = 'P0001';
      END IF;

      v_window := greatest(0, least(public._rd_num(c, 'window_days', 3)::INT, 31));
      FOREACH v_year IN ARRAY ARRAY[
        extract(year FROM v_today)::INT - 1,
        extract(year FROM v_today)::INT,
        extract(year FROM v_today)::INT + 1
      ] LOOP
        v_bday := make_date(
          v_year,
          extract(month FROM v_dob)::INT,
          least(
            extract(day FROM v_dob)::INT,
            extract(day FROM (make_date(v_year, extract(month FROM v_dob)::INT, 1) + INTERVAL '1 month - 1 day'))::INT
          )
        );
        IF abs(v_today - v_bday) <= v_window THEN
          v_in_window := TRUE;
        END IF;
      END LOOP;

      IF NOT v_in_window THEN
        RAISE EXCEPTION 'RESTAURANT_DEAL_BIRTHDAY_NOT_IN_WINDOW: This birthday deal is only available within % days of your birthday.',
          v_window
          USING ERRCODE = 'P0001';
      END IF;
      IF EXISTS (
        SELECT 1
        FROM public.deal_authorizations a
        WHERE a.member_id = p_member_id
          AND a.discount_id = p_discount_id
          AND a.status IN ('pending', 'approved', 'completed')
          AND a.created_at > p_at - INTERVAL '300 days'
      ) THEN
        RAISE EXCEPTION 'RESTAURANT_DEAL_BIRTHDAY_USED: You have already used this birthday deal this year.'
          USING ERRCODE = 'P0001';
      END IF;

      IF coalesce(c ->> 'reward', 'free_item') = 'percent' THEN
        v_discount := v_bill * v_pct / 100;
      ELSE
        v_discount := greatest(0, public._rd_num(c, 'free_item_value', 0));
      END IF;

    ELSE
      RAISE EXCEPTION 'RESTAURANT_DEAL_INVALID: Unknown restaurant deal type.'
        USING ERRCODE = 'P0001';
  END CASE;

  RETURN round(least(greatest(v_discount, 0), v_bill), 2);
END;
$$;

COMMIT;
