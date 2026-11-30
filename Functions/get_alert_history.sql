-- Change history (log book) of one alert, newest first.

-- DROP FUNCTION IF EXISTS public.get_alert_history(text, text, integer);

CREATE OR REPLACE FUNCTION public.get_alert_history(p_data_origin text, p_alert_id text, p_limit integer DEFAULT 100)
    RETURNS TABLE(
        internal_id bigint,
        alert_id text,
        data_origin text,
        changed_at timestamp with time zone,
        change_type text,
        field text,
        old_value text,
        new_value text,
        snapshot jsonb
    )
    LANGUAGE 'sql'
    STABLE
AS $BODY$
    SELECT h.internal_id, h.alert_id, h.data_origin, h.changed_at, h.change_type,
           h.field, h.old_value, h.new_value, h.snapshot
    FROM public.alerts_history h
    WHERE h.data_origin = p_data_origin
      AND h.alert_id = p_alert_id
    ORDER BY h.changed_at DESC, h.internal_id DESC
    LIMIT GREATEST(1, LEAST(p_limit, 500));
$BODY$;

ALTER FUNCTION public.get_alert_history(text, text, integer)
    OWNER TO postgres;
