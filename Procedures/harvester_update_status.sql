DROP PROCEDURE IF EXISTS harvester_update_status(text) ;
DROP PROCEDURE IF EXISTS harvester_update_status(text, text) ;

-- Legacy entry point. New code calls import_transition('activity', p_activity => ...).
--
-- The legacy contract also stamped last_import_start on every progress update, which made
-- "when did the last import start" mean "when was the last log line written". That is kept
-- here only for already-deployed harvesters; the new columns record the real start, so a
-- running import's progress text cannot move import_started_at.
CREATE OR REPLACE PROCEDURE public.harvester_update_status(__dataorigin text, __state text)
LANGUAGE 'plpgsql'
AS $BODY$
BEGIN
    -- A legacy client may report progress before it reported a start; make sure the row is
    -- actually 'running' and has an active request, in one statement so the invariant holds.
    UPDATE supplier_configurations
    SET import_status = 'running',
        active_import_id = coalesce(active_import_id, gen_random_uuid()),
        import_requested_at = coalesce(import_requested_at, now()),
        import_started_at = coalesce(import_started_at, now())
    WHERE lower(name) = lower(__dataorigin)
      AND import_status IN ('idle', 'queued', 'succeeded', 'failed');

    CALL public.import_transition(
        p_name => __dataorigin,
        p_event => 'activity',
        p_activity => __state);

    UPDATE supplier_configurations
    SET
        last_import_start = now(),
        state = __state
    WHERE
        lower(name) = lower(__dataorigin);
END;
$BODY$;
