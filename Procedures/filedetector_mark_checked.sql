DROP PROCEDURE IF EXISTS filedetector_mark_checked(text) ;
DROP PROCEDURE IF EXISTS filedetector_mark_checked(text, text) ;
DROP PROCEDURE IF EXISTS filedetector_mark_checked(text, text, uuid) ;
DROP PROCEDURE IF EXISTS filedetector_mark_checked(text, text, uuid, timestamptz, text) ;

-- Legacy entry point. New code calls import_transition('polled', p_upstream_modified_at => ..., p_etag => ...)
-- so that upstream_modified_at and the ETag are recorded on every poll, including "not
-- modified" responses. The legacy signature cannot carry them, which is how last_updated
-- ended up frozen in 1970 for 25 suppliers.
CREATE OR REPLACE PROCEDURE public.filedetector_mark_checked(__dataorigin text)
LANGUAGE 'plpgsql'
AS $BODY$
BEGIN
    CALL public.import_transition(
        p_name => __dataorigin,
        p_event => 'polled');

    UPDATE supplier_configurations
    SET
       last_checked = now(),
       last_check = now()
    WHERE
        lower(name) = lower(__dataorigin);
END;
$BODY$;
