#!/usr/bin/env bash
# Load GADM 4.1 worldwide admin boundaries into Postgres (table gadm_admin).
#
# Prerequisites:
#   /tmp/gadm/gadm_410.gpkg   (unzipped from gadm_410-gpkg.zip)
#
# Usage:
#   bash Scripts/load_gadm.sh [psql args...]
# e.g.
#   PGPASSWORD=... bash Scripts/load_gadm.sh -h 192.168.2.62 -U komikaan -d gtfs_core
#
# Download (if missing):
#   curl -o /tmp/gadm/gadm_410-gpkg.zip https://geodata.ucdavis.edu/gadm/gadm4.1/gadm_410-gpkg.zip
#   unzip -o /tmp/gadm/gadm_410-gpkg.zip -d /tmp/gadm/
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK=${GADM_WORK:-/tmp/gadm}
CSV="$WORK/gadm_admin.csv"
PSQL_ARGS=("$@")
if [ ${#PSQL_ARGS[@]} -eq 0 ]; then
    PSQL_ARGS=(-h 192.168.2.62 -U komikaan -d gtfs_core)
fi

if [ ! -f "$WORK/gadm_410.gpkg" ]; then
    echo "missing $WORK/gadm_410.gpkg — download gadm_410-gpkg.zip first (see header)" >&2
    exit 1
fi

if [ -f "$CSV" ]; then
    echo "== CSV already exists, skipping export =="
else
    echo "== export gpkg -> CSV =="
    python3 "$HERE/export_gadm_gpkg.py" "$WORK/gadm_410.gpkg" "$CSV"
fi

echo "== create raw table =="
psql "${PSQL_ARGS[@]}" -c "DROP TABLE IF EXISTS public.gadm_admin_raw;
    CREATE TABLE public.gadm_admin_raw(
        fid integer, level smallint, gid text, name text,
        name1 text, name2 text, country text, wkbhex text);"

echo "== copy CSV =="
psql "${PSQL_ARGS[@]}" -c "\\copy public.gadm_admin_raw FROM '$CSV' WITH (FORMAT csv)"

echo "== build gadm_admin (decode WKB -> geometry), then index =="
psql "${PSQL_ARGS[@]}" -c "
    TRUNCATE public.gadm_admin;
    INSERT INTO public.gadm_admin (fid, level, gid, name, name1, name2, country, geom)
    SELECT fid, level, gid, name, name1, name2, country,
           ST_SetSRID(ST_GeomFromWKB(decode(wkbhex, 'hex')), 4326)
    FROM public.gadm_admin_raw
    WHERE wkbhex IS NOT NULL AND wkbhex <> '';
    DROP TABLE public.gadm_admin_raw;
    CREATE INDEX IF NOT EXISTS ix_gadm_admin_geom ON public.gadm_admin USING gist (geom);
    ANALYZE public.gadm_admin;"

echo "== done =="
psql "${PSQL_ARGS[@]}" -c "SELECT level, count(*), pg_size_pretty(pg_total_relation_size('gadm_admin')) AS size FROM public.gadm_admin GROUP BY level ORDER BY level;"
