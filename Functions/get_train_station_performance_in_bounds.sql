CREATE OR REPLACE FUNCTION public.get_train_station_performance_in_bounds(p_min_lat double precision, p_max_lat double precision, p_min_lon double precision, p_max_lon double precision, p_limit integer DEFAULT 800)
 RETURNS TABLE(primary_stop_id uuid, stop_id text, stop_name text, stop_type integer, data_origin text, latitude double precision, longitude double precision, on_time_percentage numeric, on_time_count bigint, delay_count bigint, cancellation_count bigint, total_trips_count bigint)
 LANGUAGE sql
 STABLE PARALLEL SAFE
AS $function$
WITH train_stations AS (
    SELECT DISTINCT ON (rs.primary_stop, s.data_origin)
        rs.primary_stop AS primary_stop_id,
        s.id AS stop_id,
        s.name AS stop_name,
        s.stop_type,
        s.data_origin,
        s.latitude,
        s.longitude,
        s.last_updated
    FROM public.related_stops rs
    INNER JOIN public.stops s
        ON s.internal_id = rs.related_stop
       AND s.data_origin = rs.related_data_origin
    WHERE s.stop_type BETWEEN 100 AND 117
      AND s.latitude BETWEEN p_min_lat AND p_max_lat
      AND s.longitude BETWEEN p_min_lon AND p_max_lon
    ORDER BY rs.primary_stop, s.data_origin, s.last_updated DESC
),
-- All physical stops that roll up to an in-bounds train station (same set the
-- stop board reads via related_stops), restricted to the station's stop type
-- exactly like the board's target_stop_type filter.
station_stops AS (
    SELECT DISTINCT
        rs.primary_stop,
        s.id AS stop_row_id,
        s.data_origin
    FROM public.related_stops rs
    INNER JOIN public.stops s
        ON s.internal_id = rs.related_stop
       AND s.data_origin = rs.related_data_origin
    INNER JOIN train_stations ts
        ON ts.primary_stop_id = rs.primary_stop
       AND ts.data_origin = s.data_origin
       AND s.stop_type = ts.stop_type
),
-- Timezone per in-scope origin (one row per origin). Restricted to origins of
-- in-bounds stations so the routes scan stays small.
origin_tz AS MATERIALIZED (
    SELECT DISTINCT
        r.data_origin,
        COALESCE(a.timezone, 'Europe/Amsterdam') AS tz
    FROM public.routes r
    LEFT JOIN public.agencies a
        ON a.id = r.agency_id AND a.data_origin = r.data_origin
    WHERE r.data_origin IN (SELECT DISTINCT data_origin FROM station_stops)
),
-- Candidate stop_times rows for those stops. LATERAL per station stop:
-- stop_times is partitioned (79 partitions), so a plain join seq-scans every
-- partition. Driving from station_stops with an index lookup per stop keeps
-- this to a few thousand index scans. The epoch pre-filter is agency-timezone
-- aware (2h margin for DST edges): a planned departure can only be upcoming if
-- its time-of-day is past now-2min in the origin's own zone, which cuts the
-- rest of the day before any per-row trip lookups.
candidates AS MATERIALIZED (
    SELECT
        ss.primary_stop,
        st.stop_id,
        st.trip_id,
        st.data_origin,
        st.stop_sequence,
        st.departure_time AS departure_tod,
        st.days_since_start_departure
    FROM station_stops ss
    INNER JOIN origin_tz otz
        ON otz.data_origin = ss.data_origin
    CROSS JOIN LATERAL (
        SELECT
            st.stop_id,
            st.trip_id,
            st.data_origin,
            st.stop_sequence,
            st.departure_time,
            st.days_since_start_departure
        FROM public.stop_times st
        WHERE st.stop_id = ss.stop_row_id
          AND st.data_origin = ss.data_origin
          AND st.departure_time IS NOT NULL
          AND EXTRACT(EPOCH FROM st.departure_time) + st.days_since_start_departure * 86400
              >= EXTRACT(EPOCH FROM (now() AT TIME ZONE otz.tz)::time) - 120 - 7200
    ) st
),
-- Distinct trips referenced by the candidate rows, so the trips/gtfs_service_dates
-- lookups below run once per trip instead of once per stop_times row (trips has
-- 8M+ rows, gtfs_service_dates 23M+).
cand_trips AS MATERIALIZED (
    SELECT DISTINCT trip_id, data_origin FROM candidates
),
-- Service dates (today or yesterday, the board's window for post-midnight
-- trips) for those trips only.
trips_today AS MATERIALIZED (
    SELECT
        ct.trip_id,
        ct.data_origin,
        gsd.service_date,
        t.short_name,
        r.short_name AS route_short_name
    FROM cand_trips ct
    INNER JOIN public.trips t
        ON t.id = ct.trip_id AND t.data_origin = ct.data_origin
    INNER JOIN public.routes r
        ON r.id = t.route_id AND r.data_origin = t.data_origin
    INNER JOIN public.gtfs_service_dates gsd
        ON gsd.service_handle_id = t.service_handle_id
       AND gsd.service_date BETWEEN CURRENT_DATE - 1 AND CURRENT_DATE
),
-- Planned departures with the board's exact timestamp math. The epoch
-- pre-filter (agency-timezone aware, 2h DST safety margin) drops the bulk of
-- the day before make_timestamp runs.
planned AS MATERIALIZED (
    SELECT
        c.primary_stop,
        c.stop_id,
        c.trip_id,
        c.data_origin,
        c.stop_sequence,
        tt.short_name,
        tt.route_short_name,
        (make_timestamp(
            EXTRACT(YEAR FROM tt.service_date)::int,
            EXTRACT(MONTH FROM tt.service_date)::int,
            EXTRACT(DAY FROM tt.service_date)::int,
            EXTRACT(HOUR FROM c.departure_tod)::int,
            EXTRACT(MINUTE FROM c.departure_tod)::int,
            EXTRACT(SECOND FROM c.departure_tod)) AT TIME ZONE otz.tz
         + c.days_since_start_departure * interval '1 day') AS planned_departure
    FROM candidates c
    INNER JOIN trips_today tt
        ON tt.trip_id = c.trip_id
       AND tt.data_origin = c.data_origin
    INNER JOIN origin_tz otz
        ON otz.data_origin = c.data_origin
    WHERE EXTRACT(EPOCH FROM c.departure_tod) + c.days_since_start_departure * 86400
          >= EXTRACT(EPOCH FROM (now() AT TIME ZONE otz.tz)::time) - 120 - 7200
),
-- Same upcoming window as the board: from_time = now() - 2 minutes, and the
-- board's last-stop exclusion (a train ending here is an arrival, not a
-- departure). Station health is about the near future, so also cap at 3 hours
-- ahead — the board's LIMIT 100 can span many hours at quiet stations.
upcoming AS MATERIALIZED (
    SELECT p.*
    FROM planned p
    WHERE p.planned_departure >= now() - interval '2 minutes'
      AND p.planned_departure <= now() + interval '3 hours'
      AND p.stop_sequence < (
            SELECT MAX(st_max.stop_sequence)
            FROM public.stop_times st_max
            WHERE st_max.trip_id = p.trip_id
              AND st_max.data_origin = p.data_origin
      )
),
-- Same cluster dedup as the board: feeds can list one physical departure as
-- several stop_times rows (one per platform stop, or overlapping service
-- patterns seconds apart). Cluster by displayed identity — trip number when
-- present, else exact planned time — within a five-minute chain, and count one
-- row per cluster so the map totals match the board's row count.
lagged AS MATERIALIZED (
    SELECT
        u.*,
        CASE
            WHEN NULLIF(u.short_name, '') IS NOT NULL THEN u.short_name
            ELSE u.planned_departure::text
        END AS cluster_key,
        lag(u.planned_departure) OVER w AS prev_departure
    FROM upcoming u
    WINDOW w AS (
        PARTITION BY u.primary_stop, u.data_origin, u.route_short_name,
            CASE
                WHEN NULLIF(u.short_name, '') IS NOT NULL THEN u.short_name
                ELSE u.planned_departure::text
            END
        ORDER BY u.planned_departure
    )
),
clustered AS MATERIALIZED (
    SELECT
        l.*,
        SUM(CASE
            WHEN l.prev_departure IS NULL THEN 1
            WHEN NULLIF(l.short_name, '') IS NOT NULL THEN
                CASE WHEN l.planned_departure - l.prev_departure > interval '5 minutes' THEN 1 ELSE 0 END
            ELSE
                CASE WHEN l.planned_departure - l.prev_departure >= interval '5 minutes' THEN 1 ELSE 0 END
        END) OVER (
            PARTITION BY l.primary_stop, l.data_origin, l.route_short_name, l.cluster_key
            ORDER BY l.planned_departure
        ) AS cluster_id
    FROM lagged l
),
-- One row per cluster. Canceled = trip-level or stop-level CANCELED (still
-- shown on the board, as canceled). Stops the train no longer calls at
-- (SKIPPED, or the +24h convention: time pushed a day out with delay 0 while
-- the trip is still scheduled) are skipped, not counted — the board hides them.
-- Delayed = positive realtime delay on a trip that still stops here.
clusters AS MATERIALIZED (
    SELECT
        c.primary_stop,
        c.data_origin,
        MIN(c.planned_departure) AS cluster_departure,
        BOOL_OR(flags.canceled) AS canceled,
        BOOL_OR(flags.delayed) AS delayed
    FROM clustered c
    LEFT JOIN public.trip_updates_stop_times tus
        ON tus.trip_id = c.trip_id
       AND tus.data_origin = c.data_origin
       AND tus.stop_id = c.stop_id
    LEFT JOIN public.trip_updates tu
        ON tu.trip_id = c.trip_id
       AND tu.data_origin = c.data_origin
    CROSS JOIN LATERAL (
        SELECT
            (COALESCE(tu.schedule_relationship, '') ILIKE 'CANCELED'
             OR COALESCE(tus.schedule_relationship, '') ILIKE 'CANCELED') AS canceled,
            (COALESCE(tu.schedule_relationship, '') NOT ILIKE 'CANCELED'
             AND (COALESCE(tus.schedule_relationship, '') ILIKE 'SKIPPED'
                  OR (tus.departure_time IS NOT NULL
                      AND COALESCE(tus.departure_delay, 0) = 0
                      AND tus.departure_time >= now() + interval '22 hours'))) AS skipped,
            COALESCE(tus.departure_delay, tus.arrival_delay, 0) > 0 AS delayed
    ) flags
    WHERE NOT flags.skipped
    GROUP BY c.primary_stop, c.data_origin, c.route_short_name, c.cluster_key, c.cluster_id
),
-- The board shows at most 100 upcoming departures per stop (LIMIT 100 in
-- get_stop_times_from_stop), so count only the first 100 clusters per station
-- and origin to keep the map totals consistent with the board.
ranked AS MATERIALIZED (
    SELECT
        cl.*,
        row_number() OVER (
            PARTITION BY cl.primary_stop, cl.data_origin
            ORDER BY cl.cluster_departure
        ) AS rn
    FROM clusters cl
),
aggregated AS (
    SELECT
        r.primary_stop,
        r.data_origin,
        COUNT(*)::bigint AS total_trips_count,
        COUNT(*) FILTER (WHERE r.canceled)::bigint AS cancellation_count,
        COUNT(*) FILTER (WHERE NOT r.canceled AND r.delayed)::bigint AS delay_count
    FROM ranked r
    WHERE r.rn <= 100
    GROUP BY r.primary_stop, r.data_origin
)
SELECT
    ts.primary_stop_id,
    ts.stop_id,
    ts.stop_name,
    ts.stop_type,
    ts.data_origin,
    ts.latitude,
    ts.longitude,
    CASE
        WHEN COALESCE(ag.total_trips_count, 0) = 0 THEN 100::numeric
        ELSE ROUND(
            GREATEST(
                0,
                (
                    (COALESCE(ag.total_trips_count, 0)
                    - COALESCE(ag.delay_count, 0)
                    - COALESCE(ag.cancellation_count, 0)
                    )::numeric
                    / COALESCE(ag.total_trips_count, 1)::numeric
                ) * 100
            ),
            2
        )
    END AS on_time_percentage,
    GREATEST(
        0,
        COALESCE(ag.total_trips_count, 0)
        - COALESCE(ag.delay_count, 0)
        - COALESCE(ag.cancellation_count, 0)
    )::bigint AS on_time_count,
    COALESCE(ag.delay_count, 0)::bigint AS delay_count,
    COALESCE(ag.cancellation_count, 0)::bigint AS cancellation_count,
    COALESCE(ag.total_trips_count, 0)::bigint AS total_trips_count
FROM train_stations ts
LEFT JOIN aggregated ag
    ON ag.primary_stop = ts.primary_stop_id
   AND ag.data_origin = ts.data_origin
ORDER BY on_time_percentage ASC, cancellation_count DESC, delay_count DESC, stop_name ASC
LIMIT GREATEST(1, LEAST(p_limit, 3000));
$function$
