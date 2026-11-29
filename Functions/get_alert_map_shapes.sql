-- Downsampled shape points for the routes/trips affected by an alert, for the
-- small map on the alert detail page. Capped so a network-wide alert stays light.

-- DROP FUNCTION IF EXISTS public.get_alert_map_shapes(text, text, integer);

CREATE OR REPLACE FUNCTION public.get_alert_map_shapes(p_data_origin text, p_alert_id text, p_limit integer DEFAULT 20000)
    RETURNS TABLE(shape_id text, latitude double precision, longitude double precision, sequence bigint, route_color text, route_short_name text)
    LANGUAGE 'sql'
    STABLE
AS $BODY$
    WITH affected AS (
        SELECT DISTINCT route_id, trip_id
        FROM public.alert_entities
        WHERE data_origin = p_data_origin
          AND alert_id = p_alert_id
    ),
    shape_meta AS MATERIALIZED (
        SELECT DISTINCT ON (t.shape_id)
            t.shape_id,
            r.color AS route_color,
            r.short_name AS route_short_name
        FROM public.trips t
        JOIN affected af
            ON (af.route_id IS NOT NULL AND t.route_id = af.route_id)
            OR (af.trip_id IS NOT NULL AND t.id = af.trip_id)
        LEFT JOIN public.routes r
            ON r.id = t.route_id AND r.data_origin = t.data_origin
        WHERE t.data_origin = p_data_origin
          AND t.shape_id IS NOT NULL
    )
    SELECT s.id AS shape_id, s.latitude, s.longitude, s.sequence, sm.route_color, sm.route_short_name
    FROM public.shapes s
    JOIN shape_meta sm
        ON sm.shape_id = s.id
    WHERE s.data_origin = p_data_origin
      AND mod(s.sequence, 8) = 0
    LIMIT GREATEST(1, LEAST(p_limit, 50000));
$BODY$;

ALTER FUNCTION public.get_alert_map_shapes(text, text, integer)
    OWNER TO postgres;
