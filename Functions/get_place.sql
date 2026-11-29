-- FUNCTION: public.get_place_info(double precision, double precision)
-- FUNCTION: public.get_place(double precision, double precision)
--
-- DROP FUNCTION IF EXISTS public.get_place_info(double precision, double precision);
-- DROP FUNCTION IF EXISTS public.get_place(double precision, double precision);
--
-- get_place_info returns the place details for a lat/lon point:
--   place    - municipality name (NL gemeente via public.nl_gemeenten, which
--              stays authoritative for NL; worldwide the containing GADM
--              polygon's NAME_2, falling back to NAME_1 / own name)
--   province - province/region (nl_gemeenten.provincie, or GADM NAME_1)
--   country  - ISO 3166-1 alpha-3 code ('NLD', or GADM GID_0 prefix), used
--              by the frontend to render a flag emoji
-- Priority: containing NL polygon > containing GADM polygon > nearest NL
-- polygon within ~5 km > nearest GADM polygon within ~5 km (coastal stops).
-- All NULL when the point is far outside any known area.
--
-- Depends on: Tables/nl_gemeenten.sql, Tables/gadm_admin.sql

CREATE OR REPLACE FUNCTION public.get_place_info(lat double precision, lon double precision)
RETURNS TABLE(place text, province text, country text)
LANGUAGE 'sql'
STABLE PARALLEL SAFE
COST 50
AS $$
    WITH p AS (
        SELECT ST_SetSRID(ST_MakePoint(lon, lat), 4326) AS geom
    ),
    nl_hit AS (
        SELECT g.naam AS place, g.provincie AS province, 'NLD'::text AS country
        FROM public.nl_gemeenten g, p
        WHERE ST_Contains(g.geom, p.geom)
        ORDER BY g.code
        LIMIT 1
    ),
    gadm_hit AS (
        SELECT COALESCE(NULLIF(g.name2, ''), NULLIF(g.name1, ''), g.name, g.country) AS place,
               NULLIF(g.name1, '') AS province,
               split_part(g.gid, '.', 1) AS country
        FROM public.gadm_admin g, p
        WHERE ST_Contains(g.geom, p.geom)
        ORDER BY g.level DESC, g.fid
        LIMIT 1
    ),
    nl_near AS (
        SELECT g.naam AS place, g.provincie AS province, 'NLD'::text AS country
        FROM public.nl_gemeenten g, p
        WHERE ST_DWithin(g.geom, p.geom, 0.05)  -- ~5 km fallback
        ORDER BY g.geom <-> p.geom
        LIMIT 1
    ),
    gadm_near AS (
        SELECT COALESCE(NULLIF(g.name2, ''), NULLIF(g.name1, ''), g.name, g.country) AS place,
               NULLIF(g.name1, '') AS province,
               split_part(g.gid, '.', 1) AS country
        FROM public.gadm_admin g, p
        WHERE ST_DWithin(g.geom, p.geom, 0.05)  -- ~5 km fallback
        ORDER BY g.geom <-> p.geom
        LIMIT 1
    )
    SELECT s.place, s.province, s.country
    FROM (
        SELECT 1 AS prio, h.place, h.province, h.country FROM nl_hit h
        UNION ALL
        SELECT 2 AS prio, h.place, h.province, h.country FROM gadm_hit h
        UNION ALL
        SELECT 3 AS prio, h.place, h.province, h.country FROM nl_near h
        UNION ALL
        SELECT 4 AS prio, h.place, h.province, h.country FROM gadm_near h
    ) s
    ORDER BY s.prio
    LIMIT 1;
$$;

-- Convenience wrapper: just the place name.
CREATE OR REPLACE FUNCTION public.get_place(lat double precision, lon double precision)
RETURNS text
LANGUAGE 'sql'
STABLE PARALLEL SAFE
COST 50
AS $$
    SELECT gpi.place FROM public.get_place_info(lat, lon) gpi;
$$;

ALTER FUNCTION public.get_place_info(double precision, double precision)
    OWNER TO dennis;

ALTER FUNCTION public.get_place(double precision, double precision)
    OWNER TO dennis;
