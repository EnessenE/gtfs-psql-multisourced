CREATE OR REPLACE FUNCTION public.get_map_shapes_in_bounds(p_min_lat double precision, p_max_lat double precision, p_min_lon double precision, p_max_lon double precision, p_shape_limit integer DEFAULT 200, p_zoom integer DEFAULT 8, p_full_shapes boolean DEFAULT false)
 RETURNS TABLE(id text, data_origin text, latitude double precision, longitude double precision, sequence bigint, route_short_name text, route_color text, route_text_color text, route_type integer)
 LANGUAGE sql
 STABLE PARALLEL SAFE
AS $function$
    -- Step 1: find up to p_shape_limit distinct shape IDs that have at least one
    -- point inside the viewport, using ix_shapes_lat_lon (btree) for a fast scan.
    -- Step 1b: resolve one representative route per shape (via ix_trips_shape_id_data_origin)
    -- so the map can color each line with the route's own GTFS color.
    WITH shape_meta AS MATERIALIZED (
        SELECT
            si.id,
            si.data_origin,
            rr.short_name,
            rr.color,
            rr.text_color,
            rr.route_type
        FROM (
            -- Discover shape ids via an ordered, capped scan: ORDER BY lat, lon
            -- makes the planner use ix_shapes_lat_lon and stop after 50k entries,
            -- instead of seq/index-scanning the 170M-row table applying the bbox
            -- filter (which can take a minute on dense areas).
            SELECT DISTINCT id, data_origin
            FROM (
                SELECT s.id, s.data_origin
                FROM public.shapes s
                WHERE s.latitude  BETWEEN p_min_lat AND p_max_lat
                  AND s.longitude BETWEEN p_min_lon AND p_max_lon
                ORDER BY s.latitude, s.longitude
                LIMIT 50000
            ) sampled
            LIMIT GREATEST(1, LEAST(p_shape_limit, 3000))
        ) si
        CROSS JOIN LATERAL (
            SELECT
                r.short_name,
                r.color,
                r.text_color,
                r.type AS route_type
            FROM public.trips t
            INNER JOIN public.routes r
                ON r.id = t.route_id AND r.data_origin = t.data_origin
            WHERE t.shape_id = si.id
              AND t.data_origin = si.data_origin
            LIMIT 1
        ) rr
    )
    -- Step 2: return downsampled points for those shapes. LATERAL per shape so the
    -- planner uses pk_shapes (id, data_origin, ...) per shape instead of seq-scanning
    -- the 170M-row shapes table.
    -- p_full_shapes=false  → clip to viewport (only points inside the bbox).
    -- p_full_shapes=true   → return the entire shape even if it extends outside.
    SELECT
        sm.id,
        sm.data_origin,
        s.latitude,
        s.longitude,
        s.sequence,
        sm.short_name   AS route_short_name,
        sm.color        AS route_color,
        sm.text_color   AS route_text_color,
        sm.route_type
    FROM shape_meta sm
    CROSS JOIN LATERAL (
        SELECT s.latitude, s.longitude, s.sequence
        FROM public.shapes s
        WHERE s.id = sm.id
          AND s.data_origin = sm.data_origin
          AND mod(
              s.sequence,
              CASE
                  WHEN p_zoom <= 6 THEN 64
                  WHEN p_zoom = 7 THEN 32
                  WHEN p_zoom = 8 THEN 16
                  WHEN p_zoom = 9 THEN 8
                  WHEN p_zoom = 10 THEN 4
                  WHEN p_zoom = 11 THEN 4
                  WHEN p_zoom = 12 THEN 4
                  WHEN p_zoom = 13 THEN 3
                  ELSE 2
              END
          ) = 0
          AND (p_full_shapes
               OR (s.latitude  BETWEEN p_min_lat AND p_max_lat
                   AND s.longitude BETWEEN p_min_lon AND p_max_lon))
    ) s;
$function$
