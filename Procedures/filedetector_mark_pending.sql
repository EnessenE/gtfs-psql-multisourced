DROP PROCEDURE IF EXISTS filedetector_mark_pending(text) ;
DROP PROCEDURE IF EXISTS filedetector_mark_pending(text, text) ;
DROP PROCEDURE IF EXISTS filedetector_mark_pending(text, text, uuid) ;
DROP PROCEDURE IF EXISTS filedetector_mark_pending(text, text, uuid, text) ;

-- Legacy entry point, kept only so an already-deployed file detector keeps working.
-- New code calls import_transition('queued') instead. The legacy columns are still
-- written here (and only here) for the API and the web app until they are dropped.
CREATE OR REPLACE PROCEDURE public.filedetector_mark_pending(__dataorigin text, __state text, __new_uuid uuid, __etag text)
LANGUAGE 'plpgsql'
AS $BODY$
BEGIN
    CALL public.import_transition(
        p_name => __dataorigin,
        p_event => 'queued',
        p_import_id => __new_uuid,
        p_etag => __etag);

    UPDATE supplier_configurations
    SET
       last_checked = now(),
       last_check = now(),
       download_pending = true,
       state = __state,
       queued_import_id = coalesce(active_import_id, __new_uuid),
       e_tag = __etag
    WHERE
        lower(name) = lower(__dataorigin);
END;
$BODY$;
