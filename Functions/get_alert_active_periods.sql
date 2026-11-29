-- All active periods of one alert, chronological.

-- DROP FUNCTION IF EXISTS public.get_alert_active_periods(text, text);

CREATE OR REPLACE FUNCTION public.get_alert_active_periods(p_data_origin text, p_alert_id text)
    RETURNS TABLE(
        id text,
        data_origin text,
        start_time timestamp with time zone,
        end_time timestamp with time zone,
        last_updated timestamp with time zone
    )
    LANGUAGE 'sql'
    STABLE
AS $BODY$
    SELECT ap.id, ap.data_origin, ap.start_time, ap.end_time, ap.last_updated
    FROM public.alert_active_periods ap
    WHERE ap.data_origin = p_data_origin
      AND ap.id = p_alert_id
    ORDER BY ap.start_time NULLS LAST;
$BODY$;

ALTER FUNCTION public.get_alert_active_periods(text, text)
    OWNER TO postgres;
