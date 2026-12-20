DROP FUNCTION IF EXISTS public.get_stop_times_for_trip(uuid);
DROP FUNCTION IF EXISTS public.get_stop_times_for_trip(uuid, date);

-- One row per planned stop of the trip.
--
-- Realtime data is attached through a LATERAL that picks exactly ONE
-- (trip update, stop update) pair. A feed may publish the same trip more than
-- once: OpenOV emits one FeedEntity per service date (entity ids look like
-- "20261220:399210348" and "20261221:399210348"), and trip_updates is keyed on
-- (data_origin, id) - the *entity* id, not the trip. Joining trip_updates and
-- trip_updates_stop_times straight onto the trip, as this function used to do,
-- therefore multiplied every stop by the number of entities and turned an
-- 11-stop trip into 44 rows (each stop once "Scheduled" and once "SKIPPED",
-- twice over, because tomorrow's times are +24h and the +24h heuristic below
-- reports those as skipped).
--
-- The pick order is:
--   1. stop updates whose start_date is the requested service date;
--   2. stop updates whose times land on that date - for feeds that do not send
--      start_date at all (falls back to the old, arbitrary pick before this);
--   3. trip updates whose start_date is the requested service date;
--   4. most recently updated.
-- target_date is the *service day* (see the GTFS Schedule definition of Date): a civic date in
-- the feed's timezone, not a UTC date. Pass NULL - or omit it - to get the service day that is
-- currently running in the feed's timezone, which is what the API wants: CURRENT_DATE would be
-- the database's date (UTC here) and is a day behind between midnight and 01:00 Amsterdam time,
-- which made every stop of every trip look skipped.
CREATE OR REPLACE FUNCTION public.get_stop_times_for_trip(target uuid, target_date date DEFAULT NULL)
RETURNS TABLE(
    sequence bigint,
    id text,
    name text,
    planned_arrival_time timestamp with time zone,
    planned_departure_time timestamp with time zone,
    actual_arrival_time timestamp with time zone,
    actual_departure_time timestamp with time zone,
    trip_schedule_relationship text,
    stop_schedule_relationship text,
    platform_code text,
    stop_headsign text,
    latitude double precision,
    longitude double precision,
    drop_off int,
    pick_up int,
    stop_type int,
    time_zone text
)
LANGUAGE sql
COST 100
VOLATILE
PARALLEL UNSAFE
ROWS 1000
AS $$
WITH base AS (
    SELECT
        stop_times.stop_sequence,
        stop_times.trip_id,
        stop_times.data_origin,
        stops.id AS stop_row_id,

        (
            SELECT primary_stop::text
            FROM related_stops
            WHERE stops.internal_id = related_stops.related_stop
                AND stops.data_origin = related_stops.related_data_origin
            LIMIT 1
        ) AS id,

        stops.name,

        CASE
            WHEN stop_times.arrival_time IS NULL THEN NULL
            ELSE (effective_date.service_date + stop_times.arrival_time) AT TIME ZONE effective_timezone.time_zone
        END AS planned_arrival_time,
        CASE
            WHEN stop_times.departure_time IS NULL THEN NULL
            ELSE (effective_date.service_date + stop_times.departure_time) AT TIME ZONE effective_timezone.time_zone
        END AS planned_departure_time,

        stops.platform_code AS planned_platform,
        stop_times.stop_headsign,
        stops.latitude,
        stops.longitude,
        stop_times.drop_off_type,
        stop_times.pickup_type,
        stops.stop_type,
        effective_timezone.time_zone,
        effective_date.service_date

    FROM
        stop_times AS stop_times
        JOIN stops ON stop_times.stop_id = stops.id AND stop_times.data_origin = stops.data_origin
        LEFT JOIN stops parent_stop ON parent_stop.id = stops.parent_station AND parent_stop.data_origin = stops.data_origin
        JOIN trips ON trips.id = stop_times.trip_id AND trips.data_origin = stop_times.data_origin
        LEFT JOIN routes ON trips.route_id = routes.id AND routes.data_origin = trips.data_origin
        LEFT JOIN agencies ON routes.agency_id = agencies.id AND routes.data_origin = agencies.data_origin
        CROSS JOIN LATERAL (
            SELECT COALESCE(
                NULLIF(stops.timezone, ''),
                NULLIF(parent_stop.timezone, ''),
                NULLIF(agencies.timezone, ''),
                'UTC'
            ) AS time_zone
        ) effective_timezone
        -- The service day to show: the caller's date when it gives one (explicit lookups), else
        -- today in the feed's own timezone.
        CROSS JOIN LATERAL (
            SELECT COALESCE(
                target_date,
                (now() AT TIME ZONE effective_timezone.time_zone)::date
            ) AS service_date
        ) effective_date

    WHERE
        trips.internal_id = target
),
with_rt AS (
    SELECT
        b.*,
        rt.trip_schedule_relationship,
        rt.arrival_time,
        rt.departure_time,
        rt.stop_schedule_relationship AS rt_stop_schedule_relationship,
        rt.platform_code AS rt_platform
    FROM base b
    LEFT JOIN LATERAL (
        SELECT
            tu.schedule_relationship AS trip_schedule_relationship,
            tus.arrival_time,
            tus.departure_time,
            tus.schedule_relationship AS stop_schedule_relationship,
            -- A platform change is an RT update for the same trip+sequence pointing at a
            -- different physical stop; use that stop's platform as the actual platform.
            (
                SELECT rt_stop.platform_code
                FROM trip_updates_stop_times tus_move
                JOIN stops rt_stop ON rt_stop.id = tus_move.stop_id AND rt_stop.data_origin = tus_move.data_origin
                WHERE tus_move.trip_id = tu.trip_id
                    AND tus_move.data_origin = tu.data_origin
                    AND tus_move.stop_sequence = b.stop_sequence
                    AND tus_move.stop_id <> b.stop_row_id
                    AND (tus_move.start_date IS NULL OR tus_move.start_date = b.service_date)
                LIMIT 1
            ) AS platform_code
        FROM trip_updates tu
        LEFT JOIN trip_updates_stop_times tus
            ON tus.data_origin = tu.data_origin
            AND tus.trip_id = tu.trip_id
            AND tus.stop_id = b.stop_row_id
            AND (tus.stop_sequence IS NULL OR b.stop_sequence IS NULL OR tus.stop_sequence = b.stop_sequence)
        WHERE
            tu.trip_id = b.trip_id
            AND tu.data_origin = b.data_origin
        ORDER BY
            (tus.start_date IS NOT NULL AND tus.start_date = b.service_date) DESC,
            (CASE
                WHEN tus.arrival_time IS NULL AND tus.departure_time IS NULL THEN 0
                WHEN ABS(EXTRACT(EPOCH FROM (COALESCE(tus.departure_time, tus.arrival_time)
                        - COALESCE(b.planned_departure_time, b.planned_arrival_time)))) <= 64800 THEN 0
                ELSE 1
            END) ASC,
            (tu.start_date IS NOT NULL AND tu.start_date = b.service_date) DESC,
            COALESCE(tus.last_updated, tu.last_updated) DESC NULLS LAST
        LIMIT 1
    ) rt ON true
)
SELECT
    b.stop_sequence,
    b.id,
    b.name,
    b.planned_arrival_time,
    b.planned_departure_time,
    -- Some feeds (e.g. NS via OpenOV) mark a stop the train no longer calls at by
    -- pushing its realtime time exactly 24h out while keeping relationship SCHEDULED.
    -- Normalize that to SKIPPED with no actual time, unless the whole trip is canceled
    -- (then the trip-level CANCELED wins).
    CASE
        WHEN b.stop_skipped THEN NULL
        ELSE b.arrival_time
    END AS actual_arrival_time,
    CASE
        WHEN b.stop_skipped THEN NULL
        ELSE b.departure_time
    END AS actual_departure_time,
    b.trip_schedule_relationship,
    CASE
        WHEN b.stop_skipped THEN 'SKIPPED'
        ELSE b.rt_stop_schedule_relationship
    END AS stop_schedule_relationship,
    COALESCE(b.rt_platform, b.planned_platform) AS platform_code,
    b.stop_headsign,
    b.latitude,
    b.longitude,
    b.drop_off_type,
    b.pickup_type,
    b.stop_type,
    b.time_zone
FROM (
    SELECT
        with_rt.*,
        (with_rt.departure_time IS NOT NULL AND with_rt.departure_time - with_rt.planned_departure_time >= interval '24 hours'
         OR with_rt.arrival_time IS NOT NULL AND with_rt.arrival_time - with_rt.planned_arrival_time >= interval '24 hours')
        AND COALESCE(with_rt.trip_schedule_relationship, '') NOT ILIKE 'CANCELED' AS stop_skipped
    FROM with_rt
) b
ORDER BY
    b.stop_sequence;
$$;
