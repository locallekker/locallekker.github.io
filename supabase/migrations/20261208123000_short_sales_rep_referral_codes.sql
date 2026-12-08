BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

CREATE OR REPLACE FUNCTION public.generate_sales_rep_referral_code(p_name text)
RETURNS text
LANGUAGE plpgsql
VOLATILE
SET search_path = public
AS $$
DECLARE
  -- Keep digits out of the name so the unseparated numeric suffix is unambiguous.
  v_name text := left(regexp_replace(
    upper(replace(normalize(trim(coalesce(p_name, '')), NFKD), U&'\00DF', 'SS')),
    '[^[:alpha:]]', '', 'g'), 20);
  v_code text;
BEGIN
  IF v_name = '' THEN
    RAISE EXCEPTION 'Sales rep name must contain a letter';
  END IF;
  LOOP
    v_code := 'LLC' || v_name || nextval('public.sales_rep_referral_number_seq')::text;
    -- Some legacy random codes can also match the compact format.
    EXIT WHEN NOT EXISTS (
      SELECT 1 FROM public.sales_reps WHERE referral_code = v_code
    );
  END LOOP;
  RETURN v_code;
END;
$$;

REVOKE ALL ON FUNCTION public.generate_sales_rep_referral_code(text) FROM PUBLIC, anon, authenticated;

COMMIT;
