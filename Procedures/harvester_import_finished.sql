DROP PROCEDURE IF EXISTS harvester_import_finished(text) ;
DROP PROCEDURE IF EXISTS harvester_import_finished(text, text) ;

-- Legacy entry point. New code calls import_transition('succeeded').
CREATE OR REPLACE PROCEDURE public.harvester_import_finished(__dataorigin text)
LANGUAGE 'plpgsql'
AS $BODY$
BEGIN
    CALL public.import_transition(
        p_name => __dataorigin,
        p_event => 'succeeded');

    UPDATE supplier_configurations
    SET
        last_import_success = now(),
        download_pending = false,
        latest_succesfull_import_id = coalesce(last_successful_import_id, latest_succesfull_import_id)
    WHERE
        lower(name) = lower(__dataorigin);
END;
$BODY$;
