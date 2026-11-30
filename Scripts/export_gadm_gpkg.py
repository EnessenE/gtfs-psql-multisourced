#!/usr/bin/env python3
"""Export GADM 4.1 (https://gadm.org) gadm_410.gpkg to CSV for psql \\copy.

The combined gadm_410.gpkg has a single layer `gadm_410` with one row per
leaf polygon and the full hierarchy (GID_0..GID_5 / NAME_0..NAME_5) on every
row. This script derives each row's deepest level/gid/name and writes:

    fid, level, gid, name, name1, name2, country, wkb_hex

Load into Postgres with Scripts/load_gadm.sh (\\copy into gadm_admin_raw,
then INSERT .. ST_GeomFromWKB(decode(wkbhex,'hex')) into gadm_admin).
"""
import csv
import os
import sqlite3
import sys

GPKG_PATH = sys.argv[1] if len(sys.argv) > 1 else "/tmp/gadm/gadm_410.gpkg"
OUT_CSV = sys.argv[2] if len(sys.argv) > 2 else "/tmp/gadm/gadm_admin.csv"

DEEPEST = """CASE
    WHEN GID_5 <> '' THEN 5 WHEN GID_4 <> '' THEN 4 WHEN GID_3 <> '' THEN 3
    WHEN GID_2 <> '' THEN 2 WHEN GID_1 <> '' THEN 1 ELSE 0 END"""

QUERY = f"""
SELECT fid, {DEEPEST} AS level,
       COALESCE(NULLIF(GID_5,''), NULLIF(GID_4,''), NULLIF(GID_3,''),
                NULLIF(GID_2,''), NULLIF(GID_1,''), GID_0) AS gid,
       COALESCE(NULLIF(NAME_5,''), NULLIF(NAME_4,''), NULLIF(NAME_3,''),
                NULLIF(NAME_2,''), NULLIF(NAME_1,''), NAME_0) AS name,
       NULLIF(NAME_1, ''), NULLIF(NAME_2, ''), NAME_0, geom
FROM gadm_410
WHERE geom IS NOT NULL
"""


def gpkg_blob_to_wkb(blob: bytes) -> bytes:
    """Strip the GeoPackage binary header, returning standard WKB."""
    if blob[:2] != b"GP":
        return blob  # already WKB
    flags = blob[3]
    envelope_indicator = (flags >> 1) & 0x07
    envelope_sizes = {0: 0, 1: 32, 2: 48, 3: 48, 4: 64}
    envelope_len = envelope_sizes.get(envelope_indicator, 0)
    return blob[8 + envelope_len:]


def main():
    con = sqlite3.connect(GPKG_PATH)
    cur = con.cursor()
    total = cur.execute("SELECT COUNT(*) FROM gadm_410 WHERE geom IS NOT NULL").fetchone()[0]
    print(f"exporting {total} features -> {OUT_CSV}")
    n = 0
    with open(OUT_CSV, "w", newline="") as f:
        w = csv.writer(f)
        for fid, level, gid, name, name1, name2, country, blob in cur.execute(QUERY):
            wkb = gpkg_blob_to_wkb(blob)
            w.writerow([fid, level, gid, name, name1, name2, country, wkb.hex()])
            n += 1
            if n % 50000 == 0:
                print(f"  {n}/{total}")
    print(f"  wrote {OUT_CSV} ({n} rows)")
    con.close()


if __name__ == "__main__":
    main()
