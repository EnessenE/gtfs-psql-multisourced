-- Single alert with its active-period bounds (min start / max end), mirroring
-- the shape of get_alerts_from_data_origin so it maps onto GTFSAlert directly.

-- DROP FUNCTION IF EXISTS public.get_alert_details(text, text);

CREATE OR REPLACE FUNCTION public.get_alert_details(p_data_origin text, p_alert_id text)
    RETURNS TABLE(
        data_origin text,
        created timestamp with time zone,
        last_updated timestamp with time zone,
        id text,
        is_deleted boolean,
        cause text,
        effect text,
        url text,
        header_text text,
        description_text text,
        tts_header_text text,
        tts_description_text text,
        severity_level text,
        start_time timestamp with time zone,
        end_time timestamp with time zone
    )
    LANGUAGE 'sql'
    STABLE
AS $BODY$
    SELECT
        a.data_origin,
        a.created,
        a.last_updated,
        a.id,
        a.is_deleted,
        COALESCE(a.cause, 'UNKNOWN'),
        COALESCE(a.effect, 'UNKNOWN'),
        a.url,
        a.header_text,
        a.description_text,
        a.tts_header_text,
        a.tts_description_text,
        COALESCE(a.severity_level, 'UNKNOWN'),
        MIN(ap.start_time),
        MAX(ap.end_time)
    FROM public.alerts a
    LEFT JOIN public.alert_active_periods ap
        ON ap.id = a.id AND ap.data_origin = a.data_origin
    WHERE a.data_origin = p_data_origin
      AND a.id = p_alert_id
    GROUP BY a.data_origin, a.created, a.last_updated, a.id, a.is_deleted,
             a.cause, a.effect, a.url, a.header_text, a.description_text,
             a.tts_header_text, a.tts_description_text, a.severity_level;
$BODY$;

ALTER FUNCTION public.get_alert_details(text, text)
    OWNER TO postgres;
