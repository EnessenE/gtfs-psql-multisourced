-- FUNCTION: public.get_place(double precision, double precision)
--
-- DROP FUNCTION IF EXISTS public.get_place(double precision, double precision);
--
-- Returns the Dutch municipality (gemeente) name for a lat/lon point:
-- the containing polygon if any, otherwise the nearest one (so stops just
-- off the coast still get a name). NULL when the point is far outside NL.

CREATE OR REPLACE FUNCTION public.get_place(lat double precision, lon double precision)
RETURNS text
LANGUAGE 'sql'
STABLE PARALLEL SAFE
COST 50
AS $$
    WITH p AS (
        SELECT ST_SetSRID(ST_MakePoint(lon, lat), 4326) AS geom
    )
    SELECT COALESCE(
        (SELECT g.naam
         FROM public.nl_gemeenten g, p
         WHERE ST_Contains(g.geom, p.geom)
         LIMIT 1),
        (SELECT g.naam
         FROM public.nl_gemeenten g, p
         WHERE ST_DWithin(g.geom, p.geom, 0.05)  -- ~5 km fallback
         ORDER BY g.geom <-> p.geom
         LIMIT 1)
    );
$$;

ALTER FUNCTION public.get_place(double precision, double precision)
    OWNER TO dennis;
