BEGIN;

-- No member foreign key: cancellation evidence must survive account deletion.
CREATE TABLE public.provider_cancellation_requests (
  member_id uuid PRIMARY KEY,
  email text NOT NULL,
  customer_code text,
  subscription_codes text[] NOT NULL DEFAULT '{}',
  state text NOT NULL DEFAULT 'pending' CHECK (state IN ('pending','processing','complete')),
  requested_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  attempts integer NOT NULL DEFAULT 0,
  next_attempt_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  claim_token uuid,
  lease_until timestamptz,
  last_error text,
  completed_at timestamptz
);
ALTER TABLE public.provider_cancellation_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.provider_cancellation_requests FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.provider_cancellation_requests TO authenticated;
GRANT ALL ON public.provider_cancellation_requests TO service_role;
CREATE POLICY member_or_admin_read_provider_cancellations ON public.provider_cancellation_requests
  FOR SELECT TO authenticated USING (member_id = auth.uid() OR public.is_admin());

CREATE FUNCTION public.request_provider_cancellation(
  p_member_id uuid, p_email text, p_customer_code text, p_codes text[]
) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NULLIF(btrim(p_email),'') IS NULL THEN
    RAISE EXCEPTION 'Member email is required for provider cancellation discovery';
  END IF;
  INSERT INTO public.provider_cancellation_requests(member_id,email,customer_code,subscription_codes)
  VALUES (p_member_id,p_email,NULLIF(btrim(p_customer_code),''),coalesce(p_codes,'{}'))
  ON CONFLICT (member_id) DO UPDATE SET
    email = EXCLUDED.email,
    customer_code = coalesce(EXCLUDED.customer_code,provider_cancellation_requests.customer_code),
    subscription_codes = ARRAY(SELECT DISTINCT code FROM unnest(
      provider_cancellation_requests.subscription_codes || EXCLUDED.subscription_codes
    ) code WHERE NULLIF(btrim(code),'') IS NOT NULL),
    state = 'pending', requested_at = clock_timestamp(), next_attempt_at = clock_timestamp(),
    claim_token = NULL, lease_until = NULL, completed_at = NULL, attempts = 0, last_error = NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.request_provider_cancellation(uuid,text,text,text[]) FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.capture_profile_provider_cancellation()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_codes text[];
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF NEW.is_deactivated IS NOT TRUE OR OLD.is_deactivated IS TRUE THEN RETURN NEW; END IF;
  END IF;
  IF OLD.role = 'member' THEN
    SELECT coalesce(array_agg(DISTINCT paystack_subscription_code)
      FILTER (WHERE NULLIF(btrim(paystack_subscription_code),'') IS NOT NULL),'{}')
      INTO v_codes FROM subscriptions WHERE user_id = OLD.id;
    PERFORM public.request_provider_cancellation(OLD.id,OLD.email,OLD.paystack_customer_code,v_codes);
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER capture_profile_provider_cancellation
  BEFORE DELETE OR UPDATE OF is_deactivated ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.capture_profile_provider_cancellation();

CREATE FUNCTION public.capture_subscription_provider_cancellation()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_profile public.profiles%ROWTYPE;
BEGIN
  IF NEW.user_id IS NULL OR NOT (
    (NEW.cancellation_requested_at IS NOT NULL AND
      NEW.cancellation_requested_at IS DISTINCT FROM OLD.cancellation_requested_at)
    OR (OLD.auto_renew IS TRUE AND NEW.auto_renew IS FALSE)
  ) THEN RETURN NEW; END IF;
  SELECT * INTO v_profile FROM public.profiles WHERE id = NEW.user_id;
  IF FOUND AND v_profile.role = 'member' THEN
    PERFORM public.request_provider_cancellation(v_profile.id,v_profile.email,
      v_profile.paystack_customer_code,ARRAY(
        SELECT DISTINCT code FROM (
          SELECT paystack_subscription_code AS code FROM subscriptions WHERE user_id = NEW.user_id
          UNION SELECT NEW.paystack_subscription_code
        ) codes WHERE NULLIF(btrim(code),'') IS NOT NULL));
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER capture_subscription_provider_cancellation
  AFTER UPDATE OF auto_renew,cancellation_requested_at ON public.subscriptions
  FOR EACH ROW EXECUTE FUNCTION public.capture_subscription_provider_cancellation();

CREATE FUNCTION public.guard_pending_provider_cancellation()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_member_id uuid;
BEGIN
  IF TG_TABLE_NAME = 'profiles' THEN
    IF NOT (OLD.is_deactivated IS TRUE AND NEW.is_deactivated IS NOT TRUE) THEN RETURN NEW; END IF;
    v_member_id := NEW.id;
  ELSE
    IF NOT ((NEW.auto_renew IS TRUE AND OLD.auto_renew IS NOT TRUE)
      OR (OLD.cancellation_requested_at IS NOT NULL AND NEW.cancellation_requested_at IS NULL)) THEN
      RETURN NEW;
    END IF;
    v_member_id := NEW.user_id;
  END IF;
  IF EXISTS (SELECT 1 FROM public.provider_cancellation_requests
    WHERE member_id = v_member_id AND state <> 'complete') THEN
    RAISE EXCEPTION 'Paystack cancellation is still pending; reconcile it before reactivation';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER guard_pending_provider_cancellation
  BEFORE UPDATE ON public.profiles FOR EACH ROW EXECUTE FUNCTION public.guard_pending_provider_cancellation();
CREATE TRIGGER guard_pending_provider_cancellation
  BEFORE UPDATE ON public.subscriptions FOR EACH ROW EXECUTE FUNCTION public.guard_pending_provider_cancellation();

CREATE FUNCTION public.claim_provider_cancellations(p_limit integer DEFAULT 5)
RETURNS SETOF public.provider_cancellation_requests
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'Service role required'; END IF;
  RETURN QUERY
  UPDATE public.provider_cancellation_requests r SET
    state = 'processing', claim_token = gen_random_uuid(), lease_until = clock_timestamp()+interval '10 minutes',
    attempts = attempts+1
  WHERE r.member_id IN (SELECT member_id FROM public.provider_cancellation_requests
    WHERE (state = 'pending' AND next_attempt_at <= clock_timestamp())
      OR (state = 'processing' AND lease_until < clock_timestamp())
    ORDER BY requested_at FOR UPDATE SKIP LOCKED LIMIT LEAST(GREATEST(p_limit,1),20))
  RETURNING r.*;
END;
$$;

CREATE FUNCTION public.finish_provider_cancellation(p_member_id uuid,p_token uuid,p_error text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_request public.provider_cancellation_requests%ROWTYPE;
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'Service role required'; END IF;
  UPDATE public.provider_cancellation_requests SET
    state = CASE WHEN p_error IS NULL THEN 'complete' ELSE 'pending' END,
    completed_at = CASE WHEN p_error IS NULL THEN clock_timestamp() ELSE NULL END,
    next_attempt_at = clock_timestamp()+interval '5 minutes',
    claim_token = NULL, lease_until = NULL, last_error = left(p_error,500)
  WHERE member_id = p_member_id AND state = 'processing' AND claim_token = p_token
  RETURNING * INTO v_request;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cancellation claim changed; completion was not recorded'; END IF;
  IF p_error IS NULL THEN
    UPDATE public.subscriptions SET cancelled_at = clock_timestamp(),updated_at = clock_timestamp()
    WHERE user_id = p_member_id AND auto_renew IS FALSE AND cancellation_requested_at IS NOT NULL;
  ELSIF v_request.attempts = 1 THEN
    INSERT INTO public.notifications(user_id,title,message,type,data)
    SELECT id,'Paystack cancellation needs attention',
      'Billing cancellation for '||v_request.email||' is pending. Automatic retries continue; review provider_cancellation_requests.',
      'warning',jsonb_build_object('member_id',p_member_id,'action','provider_cancellation_pending')
    FROM public.profiles WHERE role = 'admin' AND is_deactivated IS NOT TRUE;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.claim_provider_cancellations(integer),
  public.finish_provider_cancellation(uuid,uuid,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_provider_cancellations(integer),
  public.finish_provider_cancellation(uuid,uuid,text) TO service_role;

-- Queue only existing cancellation/deactivation intent, never a renewal block.
SELECT public.request_provider_cancellation(p.id,p.email,p.paystack_customer_code,
  ARRAY(SELECT DISTINCT s.paystack_subscription_code FROM public.subscriptions s
    WHERE s.user_id = p.id AND NULLIF(btrim(s.paystack_subscription_code),'') IS NOT NULL))
FROM public.profiles p WHERE p.role = 'member' AND (
  (p.is_deactivated IS TRUE AND (p.paystack_customer_code IS NOT NULL
    OR EXISTS (SELECT 1 FROM public.subscriptions s WHERE s.user_id = p.id)))
  OR EXISTS (SELECT 1 FROM public.subscriptions s WHERE s.user_id = p.id
    AND s.auto_renew IS FALSE AND s.cancellation_requested_at IS NOT NULL));

COMMIT;
