BEGIN;

CREATE FUNCTION public.create_partner_qr_receipts()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_business public.businesses;
  v_profile public.profiles;
  v_number text := 'RCP-' || NEW.id::text;
  v_virtual uuid;
  v_name text;
  v_deal_name text;
BEGIN
  IF NEW.status IS DISTINCT FROM 'completed'
     OR NEW.payment_method IS DISTINCT FROM 'pos'
     OR NEW.amount IS NULL OR NEW.amount < 0
     OR NOT EXISTS (
       SELECT 1 FROM public.partner_qr_redemption_sessions s
       WHERE s.redemption_id = NEW.id AND s.redeemed_at IS NOT NULL
         AND s.member_id = NEW.member_id AND s.business_id = NEW.business_id
         AND s.partner_user_id = auth.uid()
     ) THEN
    RAISE EXCEPTION 'QR_RECEIPT_INVALID: The redemption session is not confirmed.';
  END IF;

  SELECT * INTO STRICT v_business FROM public.businesses
    WHERE id = NEW.business_id AND owner_member_id = NEW.trusted_partner_id;
  SELECT * INTO STRICT v_profile FROM public.profiles WHERE id = NEW.member_id;
  v_name := trim(concat_ws(' ', v_profile.name, v_profile.surname));
  v_deal_name := coalesce(nullif(NEW.deal_snapshot->>'name', ''), 'Deal');

  INSERT INTO public.virtual_receipts(
    deal_authorization_id, receipt_number, receipt_data, qr_code
  ) VALUES (
    NEW.id, v_number,
    jsonb_build_object(
      'deal_authorization_id', NEW.id, 'receipt_number', v_number,
      'business_name', v_business.name, 'business_id', v_business.id,
      'member_name', v_name, 'member_email', v_profile.email,
      'discount_name', v_deal_name, 'amount', NEW.amount,
      'payment_method', 'pos', 'transaction_date', NEW.completed_at,
      'status', 'completed'
    ),
    'RECEIPT:' || NEW.id::text || ':' || v_number
  ) RETURNING id INTO v_virtual;

  INSERT INTO public.deal_receipts(
    deal_authorization_id, member_id, trusted_partner_id, business_id,
    receipt_number, amount, payment_method, business_name, business_contact,
    business_email, discount_name, member_name, member_email, member_phone
  ) VALUES (
    NEW.id, NEW.member_id, NEW.trusted_partner_id, NEW.business_id,
    v_number, NEW.amount, 'pos', v_business.name, v_business.contact_number,
    v_business.contact_email, v_deal_name, v_name, v_profile.email, v_profile.contact
  );

  INSERT INTO public.member_receipts(
    member_id, virtual_receipt_id, receipt_type, title, amount, business_name, receipt_date
  ) VALUES (
    NEW.member_id, v_virtual, 'virtual', v_number, NEW.amount, v_business.name, NEW.completed_at
  );
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.create_partner_qr_receipts() FROM PUBLIC, anon, authenticated;

-- PostgreSQL runs same-kind triggers by name; the session must be consumed first.
CREATE TRIGGER zz_create_partner_qr_receipts
AFTER INSERT ON public.deal_authorizations
FOR EACH ROW
WHEN (NEW.bill_data->>'source' = 'partner_qr')
EXECUTE FUNCTION public.create_partner_qr_receipts();

COMMIT;
