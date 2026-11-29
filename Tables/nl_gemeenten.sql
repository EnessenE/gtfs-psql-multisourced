-- Table: public.nl_gemeenten
--
-- Dutch municipality (gemeente) boundaries, from PDOK/Kadaster
-- "Bestuurlijke Gebieden" (WFS bestuurlijkegebieden:Gemeentegebied, EPSG:4326).
-- Used to derive the city/municipality name for a stop from its coordinates
-- (see Functions/get_place.sql). Refresh yearly via the PDOK WFS.
--
-- DROP TABLE IF EXISTS public.nl_gemeenten;

CREATE TABLE IF NOT EXISTS public.nl_gemeenten
(
    code text NOT NULL,
    naam text NOT NULL,
    provincie text,
    geom geometry(MultiPolygon, 4326) NOT NULL,
    CONSTRAINT pk_nl_gemeenten PRIMARY KEY (code)
);

CREATE INDEX IF NOT EXISTS ix_nl_gemeenten_geom
    ON public.nl_gemeenten USING gist (geom);

ALTER TABLE IF EXISTS public.nl_gemeenten
    OWNER to postgres;
