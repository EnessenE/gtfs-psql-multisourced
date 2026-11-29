CREATE OR REPLACE FUNCTION public.get_map_stops_in_bounds(p_min_lat double precision, p_max_lat double precision, p_min_lon double precision, p_max_lon double precision, p_limit integer DEFAULT 7000)
 RETURNS TABLE(name text, stop_type integer, id text, coordinates double precision[])
 LANGUAGE sql
 STABLE PARALLEL SAFE
AS $function$
WITH in_bounds AS (
    SELECT
        rs.primary_stop,
        s.stop_type,
        s.name,
        s.longitude,
        s.latitude,
        s.last_updated
    FROM public.related_stops rs
    INNER JOIN public.stops s
        ON rs.related_stop = s.internal_id
       AND rs.related_data_origin = s.data_origin
    WHERE s.latitude BETWEEN p_min_lat AND p_max_lat
      AND s.longitude BETWEEN p_min_lon AND p_max_lon
),
limited_primary AS (
    SELECT primary_stop
    FROM in_bounds
    GROUP BY primary_stop
    ORDER BY MAX(last_updated) DESC
    LIMIT GREATEST(0, LEAST(p_limit, 20000))
),
-- One representative coordinate per (primary stop, stop type): the physical stop
-- that was updated most recently. The map only needs a single point per stop;
-- returning every related platform stop's coordinates multiplied the payload
-- several times over.
picked AS (
    SELECT DISTINCT ON (ib.primary_stop, ib.stop_type)
        ib.primary_stop,
        ib.stop_type,
        ib.name,
        ib.longitude,
        ib.latitude
    FROM in_bounds ib
    INNER JOIN limited_primary lp
        ON lp.primary_stop = ib.primary_stop
    ORDER BY ib.primary_stop, ib.stop_type, ib.last_updated DESC
)
SELECT
    p.name,
    p.stop_type,
    p.primary_stop::text AS id,
    ARRAY[ARRAY[p.longitude, p.latitude]] AS coordinates
FROM picked p
ORDER BY p.primary_stop, p.stop_type;
$function$
