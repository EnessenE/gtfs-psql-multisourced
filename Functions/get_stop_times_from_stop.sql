CREATE OR REPLACE FUNCTION public.get_stop_times_from_stop(target_stop_id text, target_stop_type integer, from_time timestamp with time zone)
 RETURNS TABLE(trip_id text, arrival_time timestamp with time zone, departure_time timestamp with time zone, planned_arrival_time timestamp with time zone, planned_departure_time timestamp with time zone, actual_arrival_time timestamp with time zone, actual_departure_time timestamp with time zone, trip_schedule_relationship text, stop_schedule_relationship text, stop_headsign text, data_origin text, headsign text, short_name text, planned_platform text, actual_platform text, service_id text, route_short_name text, route_long_name text, operator text, route_url text, route_type text, route_desc text, route_color text, route_text_color text, stop_type bigint, real_time boolean, starts_from text, starts_before boolean, ends_at text)
 LANGUAGE sql
 STABLE PARALLEL SAFE
AS $function$
WITH agencies_m AS MATERIALIZED (
  -- scanned once instead of per-row (the join planner seq-scans agencies per
  -- candidate row otherwise, which takes tens of seconds at busy stations)
  SELECT id, data_origin, name, timezone FROM agencies
),
ctx AS (
    SELECT
        date_trunc('day', from_time) AS base_service_day,
        target_stop_id::uuid AS target_uuid
),
-- Candidate stop_times for the target stop, filtered by service date and departure
-- time. MATERIALIZED so the expensive per-trip lookups (last-stop exclusion below)
-- only run on this small filtered set, not on every stop_times row of the station.
filtered AS MATERIALIZED (
SELECT
    trips.internal_id::text AS trip_id,
    trips.id AS trip_row_id,
    stops.id AS stop_row_id,
    stop_times.stop_sequence AS stop_sequence,
    -- service date of this planned departure: used to pick the realtime row that
    -- belongs to this service day (a feed can publish the same trip for several days)
    gsd.service_date AS service_date,

    -- 1. Original Time Hacks (Anchored to gsd.service_date for Midnight Support)
    (make_timestamp(EXTRACT(YEAR FROM gsd.service_date)::int, EXTRACT(MONTH FROM gsd.service_date)::int, EXTRACT(DAY FROM gsd.service_date)::int, EXTRACT(HOUR FROM stop_times.arrival_time)::int, EXTRACT(MINUTE FROM stop_times.arrival_time)::int, EXTRACT(SECOND FROM stop_times.arrival_time)) AT TIME ZONE COALESCE(agencies.timezone, 'Europe/Amsterdam') + stop_times.days_since_start_arrival * interval '1 day') AS arrival_time,
    (make_timestamp(EXTRACT(YEAR FROM gsd.service_date)::int, EXTRACT(MONTH FROM gsd.service_date)::int, EXTRACT(DAY FROM gsd.service_date)::int, EXTRACT(HOUR FROM stop_times.departure_time)::int, EXTRACT(MINUTE FROM stop_times.departure_time)::int, EXTRACT(SECOND FROM stop_times.departure_time)) AT TIME ZONE COALESCE(agencies.timezone, 'Europe/Amsterdam') + stop_times.days_since_start_departure * interval '1 day') AS departure_time,
    (make_timestamp(EXTRACT(YEAR FROM gsd.service_date)::int, EXTRACT(MONTH FROM gsd.service_date)::int, EXTRACT(DAY FROM gsd.service_date)::int, EXTRACT(HOUR FROM stop_times.arrival_time)::int, EXTRACT(MINUTE FROM stop_times.arrival_time)::int, EXTRACT(SECOND FROM stop_times.arrival_time)) AT TIME ZONE COALESCE(agencies.timezone, 'Europe/Amsterdam') + stop_times.days_since_start_arrival * interval '1 day') AS planned_arrival_time,
    (make_timestamp(EXTRACT(YEAR FROM gsd.service_date)::int, EXTRACT(MONTH FROM gsd.service_date)::int, EXTRACT(DAY FROM gsd.service_date)::int, EXTRACT(HOUR FROM stop_times.departure_time)::int, EXTRACT(MINUTE FROM stop_times.departure_time)::int, EXTRACT(SECOND FROM stop_times.departure_time)) AT TIME ZONE COALESCE(agencies.timezone, 'Europe/Amsterdam') + stop_times.days_since_start_departure * interval '1 day') AS planned_departure_time,

    stop_times.stop_headsign AS stop_headsign,
    stop_times.data_origin AS data_origin,

    -- 2. Fallback Headsign (Clean official, fallback with ?)
    COALESCE(NULLIF(trips.headsign, ''), trips.destination_stop_name || ' (?)', 'Unknown Destination') AS headsign,

    trips.short_name AS short_name,
    stops.platform_code AS planned_platform,
    stops.platform_code AS actual_platform,
    trips.service_id AS service_id,
    routes.short_name AS route_short_name,
    routes.long_name AS route_long_name,
    COALESCE(agencies.name, 'Unknown agency') AS operator,
    routes.url AS route_url,
    routes.type::text AS route_type,
    routes.description AS route_desc,
    routes.color AS route_color,
    routes.text_color AS route_text_color,
    stops.stop_type AS stop_type

FROM
    ctx
    CROSS JOIN related_stops
    INNER JOIN stops ON stops.internal_id = related_stops.related_stop AND stops.stop_type = target_stop_type
    INNER JOIN stop_times ON stop_times.stop_id = stops.id AND stop_times.data_origin = stops.data_origin
    INNER JOIN trips ON trips.id = stop_times.trip_id AND trips.data_origin = stop_times.data_origin

    -- 4. Today and Tomorrow Join (Midnight Awareness)
    INNER JOIN gtfs_service_dates gsd ON gsd.service_handle_id = trips.service_handle_id
        AND gsd.service_date BETWEEN (ctx.base_service_day::date - 1) AND ctx.base_service_day::date

    INNER JOIN routes ON routes.id = trips.route_id AND routes.data_origin = trips.data_origin
    LEFT JOIN agencies_m AS agencies ON (agencies.id = routes.agency_id AND agencies.data_origin = routes.data_origin)
WHERE
    related_stops.primary_stop = ctx.target_uuid
    AND stop_times.departure_time IS NOT NULL
    -- Cheap pre-filter before the per-trip joins below: a row can only pass the full
    -- time filter if its departure time-of-day is within 14h behind the from_time
    -- wall clock (covers agency timezones UTC-12..UTC+14 around Europe/Amsterdam)
    AND EXTRACT(EPOCH FROM stop_times.departure_time) + stop_times.days_since_start_departure * 86400 >= EXTRACT(EPOCH FROM (from_time AT TIME ZONE 'Europe/Amsterdam')::time) - 50400

    -- 5. Time Filter (DST & Midnight proof)
    AND (make_timestamp(EXTRACT(YEAR FROM gsd.service_date)::int, EXTRACT(MONTH FROM gsd.service_date)::int, EXTRACT(DAY FROM gsd.service_date)::int, EXTRACT(HOUR FROM stop_times.departure_time)::int, EXTRACT(MINUTE FROM stop_times.departure_time)::int, EXTRACT(SECOND FROM stop_times.departure_time)) AT TIME ZONE COALESCE(agencies.timezone, 'Europe/Amsterdam') + stop_times.days_since_start_departure * interval '1 day') >= from_time
),
departures AS (
SELECT
    f.*,
    rt.trip_schedule_relationship,
    CASE WHEN rt.skip_stop THEN NULL ELSE rt.arrival_time END AS actual_arrival_time,
    CASE WHEN rt.skip_stop THEN NULL ELSE rt.departure_time END AS actual_departure_time,
    CASE WHEN rt.skip_stop THEN 'SKIPPED' ELSE rt.stop_schedule_relationship END AS stop_schedule_relationship,
    (rt.trip_id IS NOT NULL OR rt.trip_schedule_relationship IS NOT NULL OR position_entities.trip_id IS NOT NULL) AS real_time,
    COALESCE(rt_move.platform_code, f.planned_platform) AS rt_actual_platform,

    -- starts_from: Fixed table aliases
    CASE
        WHEN lower(COALESCE(rt.stop_schedule_relationship, '')) = 'skipped' THEN (
            SELECT next_stops.name FROM stop_times AS next_st
            JOIN stops AS next_stops ON next_st.stop_id = next_stops.id AND next_st.data_origin = next_stops.data_origin
            LEFT JOIN trip_updates_stop_times AS next_tust ON next_st.trip_id = next_tust.trip_id AND next_st.data_origin = next_tust.data_origin AND next_st.stop_id = next_tust.stop_id AND (next_tust.start_date IS NULL OR next_tust.start_date = f.service_date)
            WHERE next_st.trip_id = f.trip_row_id AND next_st.data_origin = f.data_origin AND next_st.stop_sequence > f.stop_sequence
            AND (lower(next_tust.schedule_relationship) IS NULL OR lower(next_tust.schedule_relationship) NOT IN ('skipped', 'cancelled'))
            AND (next_st.pickup_type != 1 OR next_st.drop_off_type != 1)
            ORDER BY next_st.stop_sequence LIMIT 1
        )
        ELSE NULL
    END AS starts_from,

    -- starts_before: Fixed table aliases
    CASE
        WHEN lower(COALESCE(rt.stop_schedule_relationship, '')) = 'skipped' THEN (
            NOT EXISTS (
                SELECT 1 FROM stop_times AS rem_st
                LEFT JOIN trip_updates_stop_times AS rem_tust ON rem_st.trip_id = rem_tust.trip_id AND rem_st.data_origin = rem_tust.data_origin AND rem_st.stop_id = rem_tust.stop_id AND (rem_tust.start_date IS NULL OR rem_tust.start_date = f.service_date)
                WHERE rem_st.trip_id = f.trip_row_id AND rem_st.data_origin = f.data_origin AND rem_st.stop_sequence > f.stop_sequence
                AND (lower(rem_tust.schedule_relationship) IS NULL OR lower(rem_tust.schedule_relationship) NOT IN ('skipped', 'cancelled'))
                AND (rem_st.pickup_type != 1 OR rem_st.drop_off_type != 1)
            )
        )
        ELSE NULL
    END AS starts_before,

    -- ends_at: Fixed table aliases and logical truncation check
    CASE
        WHEN (rt.trip_id IS NOT NULL OR position_entities.trip_id IS NOT NULL) THEN (
            SELECT final_stops.name
            FROM stop_times AS final_st
            JOIN stops AS final_stops ON final_stops.id = final_st.stop_id AND final_stops.data_origin = final_st.data_origin
            WHERE final_st.trip_id = f.trip_row_id AND final_st.data_origin = f.data_origin
            AND final_st.stop_sequence = (
                SELECT MAX(act_end_st.stop_sequence)
                FROM stop_times AS act_end_st
                LEFT JOIN trip_updates_stop_times AS act_end_tust ON act_end_st.trip_id = act_end_tust.trip_id AND act_end_st.data_origin = act_end_tust.data_origin AND act_end_st.stop_id = act_end_tust.stop_id AND (act_end_tust.start_date IS NULL OR act_end_tust.start_date = f.service_date)
                WHERE act_end_st.trip_id = f.trip_row_id AND act_end_st.data_origin = f.data_origin
                  AND (lower(act_end_tust.schedule_relationship) IS NULL OR lower(act_end_tust.schedule_relationship) NOT IN ('skipped', 'cancelled'))
            )
            AND final_st.stop_sequence < (SELECT MAX(planned_max.stop_sequence) FROM stop_times AS planned_max WHERE planned_max.trip_id = f.trip_row_id AND planned_max.data_origin = f.data_origin)
        )
        ELSE NULL
    END AS ends_at

FROM filtered f
-- Realtime stop update for this trip + planned stop.
LEFT JOIN LATERAL (
    SELECT
        tus.trip_id,
        tus.arrival_time,
        tus.departure_time,
        tus.schedule_relationship AS stop_schedule_relationship,
        tu.schedule_relationship AS trip_schedule_relationship,
        -- Some feeds (e.g. NS via OpenOV) mark a stop the train no longer calls at
        -- by pushing its realtime time exactly 24h out while keeping relationship
        -- SCHEDULED. Normalize that to SKIPPED with no actual time, unless the whole
        -- trip is canceled (then the trip-level CANCELED wins).
        (tus.departure_time IS NOT NULL AND tus.departure_time - f.departure_time >= interval '24 hours'
         OR tus.arrival_time IS NOT NULL AND tus.arrival_time - f.arrival_time >= interval '24 hours')
        AND COALESCE(tu.schedule_relationship, '') NOT ILIKE 'CANCELED' AS skip_stop
    FROM trip_updates tu
    LEFT JOIN trip_updates_stop_times tus ON tus.trip_id = f.trip_row_id AND tus.data_origin = f.data_origin AND tus.stop_id = f.stop_row_id
    WHERE tu.trip_id = f.trip_row_id AND tu.data_origin = f.data_origin
    -- A feed can publish the same trip once per service date (OpenOV entity ids look
    -- like "20261220:399210348"). Pick the row for THIS service date, then the one whose
    -- times land on this day, then the most recent one - without an ORDER BY this was an
    -- arbitrary row, which is how a departure could inherit tomorrow's times (and get
    -- reported as skipped by the +24h rule above).
    ORDER BY
        (tus.start_date IS NOT NULL AND tus.start_date = f.service_date) DESC,
        (CASE
            WHEN tus.arrival_time IS NULL AND tus.departure_time IS NULL THEN 0
            WHEN ABS(EXTRACT(EPOCH FROM (COALESCE(tus.departure_time, tus.arrival_time) - f.departure_time))) <= 64800 THEN 0
            ELSE 1
         END) ASC,
        COALESCE(tus.last_updated, tu.last_updated) DESC NULLS LAST
    LIMIT 1
) rt ON true
-- A platform change is an RT update for the same trip+sequence pointing at a
-- different physical stop; use that stop's platform as the actual platform.
LEFT JOIN LATERAL (
    SELECT rt_stop.platform_code
    FROM trip_updates_stop_times tus2
    JOIN stops rt_stop ON rt_stop.id = tus2.stop_id AND rt_stop.data_origin = tus2.data_origin
    WHERE tus2.trip_id = f.trip_row_id AND tus2.data_origin = f.data_origin
      AND tus2.stop_sequence = f.stop_sequence AND tus2.stop_id <> f.stop_row_id
      AND (tus2.start_date IS NULL OR tus2.start_date = f.service_date)
    LIMIT 1
) rt_move ON true
LEFT JOIN position_entities ON (f.trip_row_id = position_entities.trip_id AND f.data_origin = position_entities.data_origin)
WHERE
    -- Last planned stop of the trip: train ends here, not a departure
    f.stop_sequence < (SELECT MAX(st_max.stop_sequence) FROM stop_times st_max WHERE st_max.trip_id = f.trip_row_id AND st_max.data_origin = f.data_origin)
),
-- Feeds can contain the same physical departure as several trips: one per platform, or
-- once per overlapping service pattern with slightly different times (seconds to minutes
-- apart). Rows are clustered within a five-minute chain by displayed identity: trip number
-- when present (train numbers are unique per day), or line + destination for bus stops
-- (bus trips have no number). Other unnumbered modes (metro/tram run every 2-3 minutes
-- legitimately) keep one cluster per exact departure time.
lagged AS (
  SELECT
    d.*,
    CASE
      WHEN NULLIF(d.short_name, '') IS NOT NULL THEN d.short_name
      WHEN target_stop_type IN (3, 700, 701, 702, 703, 704, 705, 706, 707, 708, 709, 710, 711, 712, 713, 714, 715, 716)
        THEN COALESCE(d.headsign, '')
      ELSE d.departure_time::text
    END AS cluster_key,
    lag(d.departure_time) OVER w AS prev_departure_time
  FROM departures d
  WINDOW w AS (
    PARTITION BY d.data_origin, d.route_short_name,
      CASE
        WHEN NULLIF(d.short_name, '') IS NOT NULL THEN d.short_name
        WHEN target_stop_type IN (3, 700, 701, 702, 703, 704, 705, 706, 707, 708, 709, 710, 711, 712, 713, 714, 715, 716)
          THEN COALESCE(d.headsign, '')
        ELSE d.departure_time::text
      END
    ORDER BY d.departure_time
  )
),
clustered AS (
  SELECT
    l.*,
    SUM(CASE
          WHEN l.prev_departure_time IS NULL THEN 1
          WHEN NULLIF(l.short_name, '') IS NOT NULL THEN
            CASE WHEN l.departure_time - l.prev_departure_time > interval '5 minutes' THEN 1 ELSE 0 END
          ELSE
            CASE WHEN l.departure_time - l.prev_departure_time >= interval '5 minutes' THEN 1 ELSE 0 END
        END) OVER (PARTITION BY l.data_origin, l.route_short_name, l.cluster_key ORDER BY l.departure_time) AS cluster_id
  FROM lagged l
)
SELECT *
FROM (
  SELECT DISTINCT ON (c.data_origin, c.route_short_name, c.cluster_key, c.cluster_id)
      c.trip_id, c.arrival_time, c.departure_time, c.planned_arrival_time, c.planned_departure_time,
      c.actual_arrival_time, c.actual_departure_time, c.trip_schedule_relationship, c.stop_schedule_relationship,
      c.stop_headsign, c.data_origin, c.headsign, c.short_name, c.planned_platform, COALESCE(c.rt_actual_platform, c.planned_platform) AS actual_platform,
      c.service_id, c.route_short_name, c.route_long_name, c.operator, c.route_url, c.route_type,
      c.route_desc, c.route_color, c.route_text_color, c.stop_type, c.real_time, c.starts_from, c.starts_before, c.ends_at
  FROM clustered c
  ORDER BY c.data_origin, c.route_short_name, c.cluster_key, c.cluster_id,
      c.real_time DESC NULLS LAST, c.departure_time, c.planned_platform ASC NULLS LAST
) AS deduped
ORDER BY deduped.departure_time
LIMIT 100;
$function$

