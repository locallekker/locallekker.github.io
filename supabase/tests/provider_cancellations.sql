BEGIN;
INSERT INTO public.profiles(id,email,role,is_deactivated,subscription,paystack_customer_code)
VALUES ('00000000-0000-4000-8000-000000000001','member@example.invalid','member',false,'active','CUS_fixture'),
 ('00000000-0000-4000-8000-000000000002','admin@example.invalid','admin',false,'active',NULL);
INSERT INTO public.subscriptions(id,user_id,status,auto_renew,current_period_end,paystack_subscription_code)
VALUES ('00000000-0000-4000-9000-000000000001','00000000-0000-4000-8000-000000000001',
 'active',true,'2027-01-01Z',NULL);
UPDATE public.subscriptions SET auto_renew=false,cancellation_requested_at=now()
WHERE user_id='00000000-0000-4000-8000-000000000001';
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
DO $test$
DECLARE r public.provider_cancellation_requests%ROWTYPE;
BEGIN
  SELECT * INTO STRICT r FROM public.provider_cancellation_requests
    WHERE member_id='00000000-0000-4000-8000-000000000001';
  IF r.state <> 'pending' OR cardinality(r.subscription_codes) <> 0 THEN
    RAISE EXCEPTION 'Missing-code cancellation was not durably captured';
  END IF;
  BEGIN
    UPDATE public.subscriptions SET auto_renew=true,cancellation_requested_at=NULL WHERE user_id=r.member_id;
    RAISE EXCEPTION 'Expected pending cancellation to block reactivation';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'Paystack cancellation is still pending%' THEN RAISE; END IF;
  END;
  SELECT * INTO STRICT r FROM public.claim_provider_cancellations(5);
  IF EXISTS (SELECT 1 FROM public.claim_provider_cancellations(5)) THEN
    RAISE EXCEPTION 'Cancellation was claimed twice concurrently';
  END IF;
  BEGIN
    PERFORM public.finish_provider_cancellation(r.member_id,gen_random_uuid(),NULL);
    RAISE EXCEPTION 'Expected stale claim rejection';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'Cancellation claim changed%' THEN RAISE; END IF;
  END;
  PERFORM public.finish_provider_cancellation(r.member_id,r.claim_token,'fixture provider unavailable');
  IF NOT EXISTS (SELECT 1 FROM public.notifications WHERE user_id='00000000-0000-4000-8000-000000000002'
    AND data->>'member_id'=r.member_id::text) THEN RAISE EXCEPTION 'Admin failure notice missing'; END IF;
  UPDATE public.provider_cancellation_requests SET next_attempt_at=now()-interval '1 second' WHERE member_id=r.member_id;
  SELECT * INTO STRICT r FROM public.claim_provider_cancellations(5);
  PERFORM public.finish_provider_cancellation(r.member_id,r.claim_token,NULL);
  IF EXISTS (SELECT 1 FROM subscriptions WHERE user_id=r.member_id AND
    (status <> 'active' OR auto_renew IS NOT FALSE OR current_period_end <> '2027-01-01Z'::timestamptz OR cancelled_at IS NULL)) THEN
    RAISE EXCEPTION 'Cancellation shortened paid access or re-enabled renewal';
  END IF;
  UPDATE public.subscriptions SET auto_renew=true,cancellation_requested_at=NULL WHERE user_id=r.member_id;
  DELETE FROM public.profiles WHERE id=r.member_id;
  IF NOT EXISTS (SELECT 1 FROM public.provider_cancellation_requests
    WHERE member_id=r.member_id AND state='pending' AND customer_code='CUS_fixture') THEN
    RAISE EXCEPTION 'Cancellation evidence did not survive profile deletion';
  END IF;
END;
$test$;
ROLLBACK;
