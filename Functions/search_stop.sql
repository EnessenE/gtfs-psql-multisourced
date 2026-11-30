-- FUNCTION: public.search_stop(text)
--
-- DROP FUNCTION IF EXISTS public.search_stop(text);
--
-- Token-based stop search:
--  * the query is split into words; for every query word we take
--    word_similarity(qword, lower(stop name)) = best pg_trgm similarity of
--    that query word against any word of the stop name;
--  * avg_sim = average over query words, max_sim = best single word match,
--    strong_cov = fraction of query words with a strong (>= 0.6) match.
--    This ranks "Paris Gare du Nord" above a stop just called "Gare" for
--    "paris gare du nord", and "Brussels Midi Station" above "Montreux,
--    midi" for "brussel midi";
--  * bonuses: city-first prefix match, name contains "centraal", and
--    strong_cov (queries where all words match, e.g. "brussel midi", rank
--    above stops matching only one word);
--  * a loose trigram prefilter (GiST index on stops.name, threshold lowered
--    to 0.1) drives one index scan per query word, keeping this fast;
--  * results are deduplicated per primary stop (one row per station),
--    capped at 3 rows per identical stop name (so a generic word like
--    "school" or "kerk" doesn't produce 100 indistinguishable rows), and
--    ordered by score, preferring rail (100) then bus (700) on ties;
--  * each result also carries place/province/country from get_place_info
--    (municipality, province/region and ISO3 country code for the flag).

CREATE OR REPLACE FUNCTION public.search_stop(target text)
RETURNS TABLE(
    name text,
    stop_type integer,
    id text,
    coordinates double precision[],
    place text,
    province text,
    country text
)
LANGUAGE 'plpgsql'
COST 100
VOLATILE PARALLEL SAFE
ROWS 1000
AS $$
-- output column names (name, stop_type, id, coordinates) shadow table
-- columns in plpgsql; prefer the column references
#variable_conflict use_column
BEGIN
    SET LOCAL pg_trgm.similarity_threshold = 0.1;

    RETURN QUERY
    WITH q AS (
        SELECT array_remove(
                   regexp_split_to_array(regexp_replace(lower(target), '[^a-z0-9à-ÿ]+', ' ', 'g'), ' '),
                   '') AS qwords
    ),
    base AS (
        -- join stops through the trigram index (one index scan per query
        -- word); DISTINCT because several query words can match one stop
        SELECT DISTINCT
            rs.primary_stop,
            s.name,
            lower(s.name) AS lname,
            s.stop_type,
            ARRAY[s.longitude, s.latitude] AS coordinate,
            q.qwords
        FROM q
        CROSS JOIN LATERAL unnest(q.qwords) AS qw
        JOIN public.stops s ON s.name % qw
        JOIN public.related_stops rs ON rs.related_stop = s.internal_id
        WHERE s.stop_type IS NOT NULL
          AND s.stop_type != 1000
          AND cardinality(q.qwords) > 0
    ),
    scored AS (
        SELECT
            primary_stop,
            name,
            lname,
            stop_type,
            coordinate,
            qwords,
            AVG(w) AS avg_sim,
            MAX(w) AS max_sim,
            COUNT(*) FILTER (WHERE w >= 0.6)::float / cardinality(qwords) AS strong_cov
        FROM base
        CROSS JOIN LATERAL unnest(qwords) AS qw
        CROSS JOIN LATERAL (SELECT word_similarity(qw, lname) AS w) x
        GROUP BY primary_stop, name, lname, stop_type, coordinate, qwords
    ),
    matched AS (
        SELECT
            primary_stop,
            name,
            stop_type,
            coordinate,
            avg_sim
            + 0.2 * strong_cov
            + CASE
                WHEN cardinality(array_remove(regexp_split_to_array(regexp_replace(lname, '[^a-z0-9à-ÿ]+', ' ', 'g'), ' '), '')) > 0
                     AND cardinality(qwords) > 0
                     AND length((array_remove(regexp_split_to_array(regexp_replace(lname, '[^a-z0-9à-ÿ]+', ' ', 'g'), ' '), ''))[1]) >= 4
                     AND length(qwords[1]) >= 4
                     AND left((array_remove(regexp_split_to_array(regexp_replace(lname, '[^a-z0-9à-ÿ]+', ' ', 'g'), ' '), ''))[1], 3) = left(qwords[1], 3)
                THEN 0.1 ELSE 0
            END
            + CASE WHEN 'centraal' = ANY(array_remove(regexp_split_to_array(regexp_replace(lname, '[^a-z0-9à-ÿ]+', ' ', 'g'), ' '), '')) THEN 0.05 ELSE 0 END
            AS score
        FROM scored
        WHERE max_sim >= 0.6
          AND avg_sim >= 0.5
    ),
    best_per_stop AS (
        SELECT DISTINCT ON (primary_stop)
            primary_stop,
            name,
            stop_type,
            score,
            length(name) AS namelen
        FROM matched
        ORDER BY primary_stop,
                 score DESC,
                 CASE WHEN stop_type = 100 THEN 0 WHEN stop_type = 700 THEN 1 ELSE 2 END,
                 namelen
    ),
    ranked AS (
        SELECT
            b.*,
            row_number() OVER (
                PARTITION BY lower(b.name)
                ORDER BY b.score DESC, b.namelen
            ) AS name_rn
        FROM best_per_stop b
    ),
    top AS (
        SELECT *
        FROM ranked
        WHERE name_rn <= 3
        ORDER BY
            score DESC,
            CASE WHEN stop_type = 100 THEN 0 WHEN stop_type = 700 THEN 1 ELSE 2 END,
            namelen
        LIMIT 100
    )
    SELECT
        t.name,
        t.stop_type,
        t.primary_stop::text AS id,
        agg.coordinates,
        gpi.place,
        gpi.province,
        gpi.country
    FROM top t
    JOIN LATERAL (
        SELECT ARRAY_AGG(DISTINCT f.coordinate) AS coordinates
        FROM matched f
        WHERE f.primary_stop = t.primary_stop
    ) agg ON true
    LEFT JOIN LATERAL public.get_place_info(agg.coordinates[1][2], agg.coordinates[1][1]) gpi ON true
    ORDER BY
        t.score DESC,
        CASE WHEN t.stop_type = 100 THEN 0 WHEN t.stop_type = 700 THEN 1 ELSE 2 END,
        t.namelen;
END;
$$;

ALTER FUNCTION public.search_stop(text)
    OWNER TO dennis;
