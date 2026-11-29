-- DROP FUNCTION IF EXISTS public.get_stop_from_id(uuid, int);
-- DROP FUNCTION IF EXISTS public.get_stop_from_id(text, int);
--
-- Looks up one stop (by merged primary_stop uuid + stop_type) and also
-- returns its place/province/country (ISO3) via get_place_info, so the
-- frontend can show a flag + "place, province" line under the stop.
-- The text overload is a thin wrapper for callers that pass the uuid as text.

CREATE OR REPLACE FUNCTION public.get_stop_from_id(target_id uuid, target_stop_type int)
    RETURNS TABLE(
        id text,
        code text,
        name text,
        description text,
        latitude double precision,
        longitude double precision,
        zone text,
        location_type text,
        parent_station text,
        platform_code text,
        data_origin text,
        stop_type int,
        last_updated timestamp with time zone,
        place text,
        province text,
        country text)
    LANGUAGE 'sql'
    COST 100 VOLATILE PARALLEL UNSAFE ROWS 1
AS $BODY$
    SELECT
        stops.id,
        stops.code,
        stops.name,
        stops.description,
        stops.latitude,
        stops.longitude,
        stops.zone,
        stops.location_type,
        stops.parent_station,
        stops.platform_code,
        stops.data_origin,
        stops.stop_type,
        stops.last_updated,
        gpi.place,
        gpi.province,
        gpi.country
    FROM
        related_stops
        INNER JOIN stops ON related_stops.related_stop = stops.internal_id
            AND related_stops.related_data_origin = stops.data_origin
        LEFT JOIN LATERAL public.get_place_info(stops.latitude, stops.longitude) gpi ON true
    WHERE(primary_stop = target_id
        AND stops.stop_type = target_stop_type)
LIMIT 1
$BODY$;

CREATE OR REPLACE FUNCTION public.get_stop_from_id(target_id text, target_stop_type int)
    RETURNS TABLE(
        id text,
        code text,
        name text,
        description text,
        latitude double precision,
        longitude double precision,
        zone text,
        location_type text,
        parent_station text,
        platform_code text,
        data_origin text,
        stop_type int,
        last_updated timestamp with time zone,
        place text,
        province text,
        country text)
    LANGUAGE 'sql'
    STABLE PARALLEL UNSAFE ROWS 1
AS $BODY$
    SELECT * FROM public.get_stop_from_id(target_id::uuid, target_stop_type)
$BODY$;
