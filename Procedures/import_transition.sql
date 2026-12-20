DROP PROCEDURE IF EXISTS import_transition(text, text);
DROP PROCEDURE IF EXISTS import_transition(text, text, text);
DROP PROCEDURE IF EXISTS import_transition(text, text, text, text);
DROP PROCEDURE IF EXISTS import_transition(text, text, text, text, uuid);
DROP PROCEDURE IF EXISTS import_transition(text, text, text, text, uuid, timestamptz);
DROP PROCEDURE IF EXISTS import_transition(text, text, text, text, uuid, timestamptz, text);

-- Single write path for the supplier import lifecycle.
--
-- Everything the file detector and the harvester do to a supplier row goes through this
-- procedure, so the state machine lives in one place instead of being spread over six
-- procedures that each updated a different subset of columns.
--
-- Events:
--   queued        a request was published; allocates active_import_id
--   started       a harvester picked the request up
--   activity      free-text progress, only stored while running; no logic reads it
--   succeeded     import finished and the data was swapped in
--   failed        import finished without swapping data in
--   polled        the detector reached the supplier without an error
--   poll_failed   the detector could not fetch the supplier
--
-- The invariant the old boolean could not hold - and the reason a failed import used to
-- wedge a supplier forever - is kept by construction: every terminal event clears
-- active_import_id, so `active_import_id IS NULL` exactly when the status is idle,
-- succeeded or failed.
CREATE OR REPLACE PROCEDURE public.import_transition(
    p_name text,
    p_event text,
    p_activity text DEFAULT NULL,
    p_reason text DEFAULT NULL,
    p_import_id uuid DEFAULT NULL,
    p_upstream_modified_at timestamp with time zone DEFAULT NULL,
    p_etag text DEFAULT NULL)
LANGUAGE 'plpgsql'
AS $BODY$
DECLARE
    v_target text;
BEGIN
    IF p_event = 'queued' THEN
        UPDATE supplier_configurations
        SET import_status = 'queued',
            active_import_id = coalesce(p_import_id, gen_random_uuid()),
            import_requested_at = now(),
            current_activity = NULL
        WHERE lower(name) = lower(p_name);

    ELSIF p_event = 'started' THEN
        UPDATE supplier_configurations
        SET import_status = 'running',
            -- A request that skipped 'queued' (older clients) still needs an id.
            active_import_id = coalesce(active_import_id, p_import_id, gen_random_uuid()),
            import_requested_at = coalesce(import_requested_at, now()),
            import_started_at = now(),
            current_activity = coalesce(p_activity, 'starting')
        WHERE lower(name) = lower(p_name);

    ELSIF p_event = 'activity' THEN
        -- Progress text is display-only; it must not change the status or the timestamps.
        UPDATE supplier_configurations
        SET current_activity = p_activity
        WHERE lower(name) = lower(p_name)
          AND import_status = 'running';

    ELSIF p_event = 'succeeded' THEN
        UPDATE supplier_configurations
        SET import_status = 'succeeded',
            last_successful_import_id = coalesce(active_import_id, p_import_id, last_successful_import_id),
            last_success_at = now(),
            import_finished_at = now(),
            import_duration = now() - coalesce(import_started_at, import_requested_at, now()),
            active_import_id = NULL,
            current_activity = NULL,
            last_failure_reason = NULL
        WHERE lower(name) = lower(p_name);

    ELSIF p_event = 'failed' THEN
        UPDATE supplier_configurations
        SET import_status = 'failed',
            last_failure_at = now(),
            last_failure_reason = coalesce(p_reason, 'import failed'),
            import_finished_at = now(),
            import_duration = now() - coalesce(import_started_at, import_requested_at, now()),
            active_import_id = NULL,
            current_activity = NULL
        WHERE lower(name) = lower(p_name);

    ELSIF p_event = 'polled' THEN
        UPDATE supplier_configurations
        SET last_polled_at = now(),
            last_poll_error = NULL,
            upstream_modified_at = coalesce(p_upstream_modified_at, upstream_modified_at),
            e_tag = coalesce(p_etag, e_tag)
        WHERE lower(name) = lower(p_name);

    ELSIF p_event = 'poll_failed' THEN
        UPDATE supplier_configurations
        SET last_polled_at = now(),
            last_poll_failed_at = now(),
            last_poll_error = coalesce(p_reason, 'poll failed')
        WHERE lower(name) = lower(p_name);

    ELSE
        RAISE EXCEPTION 'unknown import event %', p_event
            USING HINT = 'expected one of: queued, started, activity, succeeded, failed, polled, poll_failed';
    END IF;

    SELECT name INTO v_target FROM supplier_configurations WHERE lower(name) = lower(p_name);
    IF v_target IS NULL THEN
        RAISE EXCEPTION 'unknown supplier %', p_name;
    END IF;
END;
$BODY$;
