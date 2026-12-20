DROP PROCEDURE IF EXISTS harvester_mark_supplier_failed(text) ;
DROP PROCEDURE IF EXISTS harvester_mark_supplier_failed(text, text) ;

-- Legacy entry point. New code calls import_transition('failed', p_reason => ...).
--
-- This is where the wedge used to come from: the old body set last_import_failure and
-- state = 'FAILED' but never cleared download_pending, and the file detector returns early
-- for any supplier with a pending download. One failed import therefore stopped that
-- supplier being polled again, which is why the detector grew an abandoned-request timeout.
-- Clearing download_pending here fixes it for already-deployed harvesters too.
CREATE OR REPLACE PROCEDURE public.harvester_mark_supplier_failed(_target text)
LANGUAGE 'plpgsql'
AS $BODY$
BEGIN
    CALL public.import_transition(
        p_name => _target,
        p_event => 'failed',
        p_reason => 'FAILED');

    UPDATE supplier_configurations
    SET
        last_import_failure = now(),
        download_pending = false,
        state = 'FAILED'
    WHERE
        lower(name) = lower(_target);
END;
$BODY$;
