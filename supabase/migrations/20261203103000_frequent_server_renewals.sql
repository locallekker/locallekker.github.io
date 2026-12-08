BEGIN;
DO $schedule$
DECLARE v_job bigint; v_schedule text; v_command text;
BEGIN
  SELECT jobid,schedule,command INTO STRICT v_job,v_schedule,v_command
    FROM cron.job WHERE jobname='server-subscription-renewal';
  IF position('/scheduled-server-renewal-worker' IN v_command)=0
    OR v_schedule NOT IN ('0 3 * * *','*/5 * * * *') THEN
    RAISE EXCEPTION 'Unexpected server renewal schedule; inspect before changing';
  END IF;
  PERFORM cron.alter_job(v_job,schedule:='*/5 * * * *');
END;
$schedule$;
COMMIT;
