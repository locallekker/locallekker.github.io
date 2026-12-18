-- Fix FK violation 23503 when confirming a partner QR deal redemption.
--
-- trg_consume_partner_qr_redemption_session was a BEFORE INSERT trigger on
-- deal_authorizations, but it updates partner_qr_redemption_sessions with
-- redemption_id = NEW.id. At BEFORE INSERT time the deal_authorizations row
-- does not exist yet, so the partner_qr_redemption_sessions_redemption_id_fkey
-- check fails immediately.
--
-- Recreating the trigger as AFTER INSERT fixes the timing: the inserted row is
-- visible when the session is updated. Raising an exception in an AFTER ROW
-- trigger still aborts the insert, so all session validations keep working.
-- AFTER triggers also only fire for rows actually inserted, so sessions are no
-- longer consumed for inserts skipped by ON CONFLICT DO NOTHING.

BEGIN;

DROP TRIGGER IF EXISTS trg_consume_partner_qr_redemption_session
  ON public.deal_authorizations;

CREATE TRIGGER trg_consume_partner_qr_redemption_session
  AFTER INSERT ON public.deal_authorizations
  FOR EACH ROW
  EXECUTE FUNCTION public.consume_partner_qr_redemption_session();

COMMIT;
