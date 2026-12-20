DROP PROCEDURE IF EXISTS harvester_mark_import_start(text) ;
DROP PROCEDURE IF EXISTS harvester_mark_import_start(text, text) ;
DROP PROCEDURE IF EXISTS harvester_mark_import_start(text, uuid) ;

-- Legacy entry point. New code calls import_transition('started', p_import_id => ...).
CREATE OR REPLACE PROCEDURE public.harvester_mark_import_start(__dataorigin text)
LANGUAGE 'plpgsql'
AS $BODY$
BEGIN
    CALL public.import_transition(
        p_name => __dataorigin,
        p_event => 'started');

    UPDATE supplier_configurations
    SET
        last_import_start = now()
    WHERE
        lower(name) = lower(__dataorigin);
END;
$BODY$;
