-- FUNCTION: public.get_place(double precision, double precision)
--
-- DROP FUNCTION IF EXISTS public.get_place(double precision, double precision);
--
-- Returns the place name for a lat/lon point:
--   1. the Dutch municipality (gemeente) if the point is inside one
--      (public.nl_gemeenten stays authoritative for NL),
--   2. otherwise the containing worldwide GADM polygon (public.gadm_admin,
--      see Tables/gadm_admin.sql), named by municipality (NAME_2), falling
--      back to province (NAME_1) or the polygon's own name,
--   3. fallback: nearest polygon within ~5 km, so stops just off the coast
--      still get a name.
-- NULL when the point is far outside any known area.
--
-- Depends on: Tables/nl_gemeenten.sql, Tables/gadm_admin.sql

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
         ORDER BY g.code
         LIMIT 1),
        (SELECT COALESCE(NULLIF(g.name2, ''), NULLIF(g.name1, ''), g.name, g.country)
         FROM public.gadm_admin g, p
         WHERE ST_Contains(g.geom, p.geom)
         ORDER BY g.level DESC, g.fid
         LIMIT 1),
        (SELECT g.naam
         FROM public.nl_gemeenten g, p
         WHERE ST_DWithin(g.geom, p.geom, 0.05)  -- ~5 km fallback
         ORDER BY g.geom <-> p.geom
         LIMIT 1),
        (SELECT COALESCE(NULLIF(g.name2, ''), NULLIF(g.name1, ''), g.name, g.country)
         FROM public.gadm_admin g, p
         WHERE ST_DWithin(g.geom, p.geom, 0.05)  -- ~5 km fallback
         ORDER BY g.geom <-> p.geom
         LIMIT 1)
    );
$$;

ALTER FUNCTION public.get_place(double precision, double precision)
    OWNER TO dennis;
