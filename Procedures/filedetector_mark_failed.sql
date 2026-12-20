DROP PROCEDURE IF EXISTS filedetector_mark_failed(text) ;
DROP PROCEDURE IF EXISTS filedetector_mark_failed(text, text) ;

-- Legacy entry point. New code calls import_transition('poll_failed', p_reason => ...).
CREATE OR REPLACE PROCEDURE public.filedetector_mark_failed(__dataorigin text, __state text)
LANGUAGE 'plpgsql'
AS $BODY$
BEGIN
    CALL public.import_transition(
        p_name => __dataorigin,
        p_event => 'poll_failed',
        p_reason => __state);

    UPDATE supplier_configurations
    SET
       last_check_failure = now(),
       last_check = now(),
       last_checked = now(),
       state = __state
    WHERE
        lower(name) = lower(__dataorigin);
END;
$BODY$;
