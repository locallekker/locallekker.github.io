BEGIN;

CREATE FUNCTION public.validate_qualifying_gift_deal()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
DECLARE
  c jsonb := NEW.custom_data;
  v_buy numeric;
  v_minimum numeric;
  v_gift numeric;
BEGIN
  IF NEW.deal_type IS DISTINCT FROM 'buy_get'
     OR c->>'pricing_model' IS DISTINCT FROM 'qualifying_gift_v1' THEN
    RETURN NEW;
  END IF;
  IF nullif(trim(c->>'free_item_name'), '') IS NULL
     OR (c->'buy_item_price' IS NOT NULL AND c->'buy_item_price' <> 'null'::jsonb
         AND jsonb_typeof(c->'buy_item_price') <> 'number')
     OR (c->'minimum_spend' IS NOT NULL AND c->'minimum_spend' <> 'null'::jsonb
         AND jsonb_typeof(c->'minimum_spend') <> 'number')
     OR (c->'free_item_value' IS NOT NULL AND c->'free_item_value' <> 'null'::jsonb
         AND jsonb_typeof(c->'free_item_value') <> 'number') THEN
    RAISE EXCEPTION 'Invalid qualifying gift details' USING ERRCODE = '23514';
  END IF;
  v_buy := (c->>'buy_item_price')::numeric;
  v_minimum := (c->>'minimum_spend')::numeric;
  v_gift := (c->>'free_item_value')::numeric;
  IF (v_minimum IS NULL AND nullif(trim(c->>'buy_item_name'), '') IS NULL)
     OR (v_minimum IS NOT NULL AND v_buy IS NOT NULL)
     OR (v_buy IS NOT NULL AND (v_buy <= 0 OR v_buy > 100000 OR v_buy <> round(v_buy, 2)))
     OR (v_minimum IS NOT NULL AND
         (v_minimum <= 0 OR v_minimum > 100000 OR v_minimum <> round(v_minimum, 2)))
     OR (v_gift IS NOT NULL AND (v_gift <= 0 OR v_gift > 100000 OR v_gift <> round(v_gift, 2)))
     OR NEW.item_price IS DISTINCT FROM coalesce(v_buy, 0)
     OR coalesce(NEW.fixed_amount, 0) IS DISTINCT FROM coalesce(v_gift, 0)
     OR NEW.percentage <> 0 OR NEW.is_weight_based OR NEW.is_bill_discount
     OR coalesce(NEW.requires_manual_price, false) THEN
    RAISE EXCEPTION 'Invalid qualifying gift prices or conditions' USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER validate_qualifying_gift_deal
BEFORE INSERT OR UPDATE OF deal_type, custom_data, item_price, fixed_amount,
  percentage, is_weight_based, is_bill_discount, requires_manual_price
ON public.trusted_partner_discounts
FOR EACH ROW EXECUTE FUNCTION public.validate_qualifying_gift_deal();

COMMIT;
