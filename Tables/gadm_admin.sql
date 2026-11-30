-- Table: public.gadm_admin
--
-- Worldwide administrative boundaries from GADM 4.1 (https://gadm.org),
-- EPSG:4326. Source file gadm_410.gpkg stores one row per leaf polygon with
-- the full GID_0..GID_5 / NAME_0..NAME_5 hierarchy on every row, so each row
-- carries its own deepest level/gid/name plus NAME_1 (province) and NAME_2
-- (municipality/county). Loaded via Scripts/export_gadm_gpkg.py +
-- Scripts/load_gadm.sh.
--
-- Used by Functions/get_place.sql as the single (and only) place lookup —
-- there is deliberately no per-country data. GADM 4.1 is the newest release;
-- some of its NL level-2 names are stale (merged-away gemeenten) until GADM
-- v5 ships.
--
-- Refresh: re-download gadm_410-gpkg.zip and re-run the two Scripts files.
--
-- DROP TABLE IF EXISTS public.gadm_admin;

CREATE TABLE IF NOT EXISTS public.gadm_admin
(
    fid integer NOT NULL,             -- row id in gadm_410.gpkg (GID is not unique: multipart parts share it)
    level smallint NOT NULL,          -- deepest admin level of this polygon (0=country .. 5)
    gid text NOT NULL,                -- deepest GID, e.g. 'NLD.1.2_1'
    name text,                        -- deepest NAME
    name1 text,                       -- NAME_1 (province/state), NULL/'' when the country has no level 1
    name2 text,                       -- NAME_2 (municipality/county), NULL/'' when the country has no level 2
    country text,                     -- NAME_0
    geom geometry(Geometry, 4326) NOT NULL,
    CONSTRAINT pk_gadm_admin PRIMARY KEY (fid)
);

CREATE INDEX IF NOT EXISTS ix_gadm_admin_geom
    ON public.gadm_admin USING gist (geom);

ALTER TABLE IF EXISTS public.gadm_admin
    OWNER to postgres;
