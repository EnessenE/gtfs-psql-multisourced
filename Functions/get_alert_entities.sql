-- Affected entities of one alert (routes, stops, agencies, trips) resolved to
-- display data: route names/colors/types, stop names + coordinates, agency names.

-- DROP FUNCTION IF EXISTS public.get_alert_entities(text, text);

CREATE OR REPLACE FUNCTION public.get_alert_entities(p_data_origin text, p_alert_id text)
    RETURNS TABLE(
        agency_id text,
        agency_name text,
        route_id text,
        route_short_name text,
        route_long_name text,
        route_color text,
        route_text_color text,
        route_type integer,
        trip_id text,
        stop_id text,
        stop_name text,
        stop_latitude double precision,
        stop_longitude double precision,
        stop_type bigint
    )
    LANGUAGE 'sql'
    STABLE
AS $BODY$
    SELECT DISTINCT
        e.agency_id,
        a.name AS agency_name,
        e.route_id,
        r.short_name AS route_short_name,
        r.long_name AS route_long_name,
        r.color AS route_color,
        r.text_color AS route_text_color,
        r.type AS route_type,
        e.trip_id,
        e.stop_id,
        s.name AS stop_name,
        s.latitude AS stop_latitude,
        s.longitude AS stop_longitude,
        s.stop_type
    FROM public.alert_entities e
    LEFT JOIN public.agencies a
        ON a.id = e.agency_id AND a.data_origin = e.data_origin
    LEFT JOIN public.routes r
        ON r.id = e.route_id AND r.data_origin = e.data_origin
    LEFT JOIN public.stops s
        ON s.id = e.stop_id AND s.data_origin = e.data_origin
    WHERE e.data_origin = p_data_origin
      AND e.alert_id = p_alert_id
    ORDER BY r.short_name NULLS LAST, s.name NULLS LAST;
$BODY$;

ALTER FUNCTION public.get_alert_entities(text, text)
    OWNER TO postgres;
