-- Function: get_top_delayed_stops()
-- Description: Returns the top stations with the biggest average delay and most
-- cancellations, considering only the relevant window: from 5 minutes ago until
-- 6 hours ahead. Both delayed and canceled stop updates are windowed by an
-- "effective time": the realtime time, except rows pushed a day out by the
-- +24h convention (skipped/canceled stops), whose planned time is recovered
-- by subtracting 24 hours.
--
-- Cancellation detection matches the stop board's semantics: a stop update counts
-- as a cancellation when the stop relationship is SKIPPED/CANCELED or when the
-- whole trip is CANCELED in trip_updates (feeds like eurostar cancel at trip
-- level and leave the stop rows marked Scheduled).

-- DROP FUNCTION IF EXISTS public.get_top_delayed_stops();

CREATE OR REPLACE FUNCTION public.get_top_delayed_stops(
	)
    RETURNS TABLE(primary_stop_id uuid, stop_id text, stop_name text, stop_type bigint, data_origin text, average_delay integer, delay_count bigint, cancellation_count bigint, max_delay integer, min_delay integer) 
    LANGUAGE 'plpgsql'
    COST 100
    VOLATILE PARALLEL UNSAFE
    ROWS 1000

AS $BODY$
BEGIN
    RETURN QUERY
    WITH
    tust_inner AS (
        SELECT
            trip_updates_stop_times.data_origin,
            trip_updates_stop_times.stop_id,
            trip_updates_stop_times.trip_id,
            trip_updates_stop_times.last_updated,
            trip_updates_stop_times.departure_delay,
            trip_updates_stop_times.arrival_delay,
            trip_updates_stop_times.departure_time,
            trip_updates_stop_times.arrival_time,
            trip_updates_stop_times.schedule_relationship,
            tu_inner.schedule_relationship AS trip_schedule_relationship,
            -- effective time: +24h-pushed rows count at their planned time.
            -- Threshold 23h (not 22h): a pushed row has dep = planned + 24h with
            -- planned inside the window, so dep >= now + 23h55m; anything earlier is
            -- just a future trip and keeps its real time (outside the window anyway).
            CASE
                WHEN trip_updates_stop_times.departure_time IS NOT NULL
                     AND trip_updates_stop_times.departure_time >= NOW() + INTERVAL '23 hours'
                THEN trip_updates_stop_times.departure_time - INTERVAL '24 hours'
                ELSE COALESCE(trip_updates_stop_times.departure_time, trip_updates_stop_times.arrival_time)
            END AS effective_time
        FROM trip_updates_stop_times
        -- whole-trip updates joined once (hash) instead of a per-row EXISTS
        LEFT JOIN trip_updates tu_inner
            ON tu_inner.trip_id = trip_updates_stop_times.trip_id
           AND tu_inner.data_origin = trip_updates_stop_times.data_origin
    ),
    tust AS (
        SELECT
            tust_inner.*,
            (lower(tust_inner.schedule_relationship) in ('skipped', 'canceled')
             OR lower(COALESCE(tust_inner.trip_schedule_relationship, '')) = 'canceled'
             -- the +24h convention: this stop's time pushed a day out while the trip
             -- is still scheduled = the train no longer calls here. Must only fire when
             -- the trip is actually running now: if ALL of the trip's stop updates are
             -- >23h out, it is simply a future trip (e.g. tomorrow's first bus), not a
             -- skip. That EXISTS is what separates the two.
             OR (tust_inner.departure_time IS NOT NULL
                 AND tust_inner.departure_time >= NOW() + INTERVAL '23 hours'
                 AND COALESCE(tust_inner.departure_delay, 0) = 0
                 AND lower(COALESCE(tust_inner.schedule_relationship, '')) NOT IN ('skipped', 'canceled')
                 AND lower(COALESCE(tust_inner.trip_schedule_relationship, '')) <> 'canceled'
                 AND EXISTS (
                     SELECT 1 FROM trip_updates_stop_times t2
                     WHERE t2.trip_id = tust_inner.trip_id
                       AND t2.data_origin = tust_inner.data_origin
                       AND t2.stop_id <> tust_inner.stop_id
                       AND COALESCE(t2.departure_time, t2.arrival_time) < NOW() + INTERVAL '23 hours'
                 ))
             ) as is_cancel,
            (lower(COALESCE(tust_inner.schedule_relationship, '')) NOT IN ('skipped', 'canceled')
             AND lower(COALESCE(tust_inner.trip_schedule_relationship, '')) <> 'canceled'
             AND (tust_inner.departure_delay IS NOT NULL OR tust_inner.arrival_delay IS NOT NULL)) as is_delay,
            ROW_NUMBER() OVER (PARTITION BY tust_inner.stop_id, tust_inner.data_origin ORDER BY tust_inner.last_updated DESC) as rn
        FROM tust_inner
        -- the relevant window for both delays and cancellations: -5 min .. +6 h
        WHERE tust_inner.effective_time IS NOT NULL
          AND tust_inner.effective_time >= NOW() - INTERVAL '5 minutes'
          AND tust_inner.effective_time <= NOW() + INTERVAL '6 hours'
    ),
    delay_and_cancel AS (
        SELECT
            rs.primary_stop as primary_stop_id,
            stops.id as stop_id,
            stops.name as stop_name,
            stops.stop_type::bigint,
            tust.data_origin,
            CAST(AVG(CASE WHEN tust.is_delay THEN COALESCE(tust.departure_delay, tust.arrival_delay, 0) END) AS integer) as average_delay,
            SUM(CASE WHEN tust.is_delay THEN 1 ELSE 0 END) as delay_count,
            SUM(CASE WHEN tust.is_cancel THEN 1 ELSE 0 END) as cancellation_count,
            MAX(CASE WHEN tust.is_delay THEN COALESCE(tust.departure_delay, tust.arrival_delay, 0) END) as max_delay,
            MIN(CASE WHEN tust.is_delay THEN COALESCE(tust.departure_delay, tust.arrival_delay, 0) END) as min_delay
        FROM tust
        INNER JOIN stops ON stops.id = tust.stop_id AND stops.data_origin = tust.data_origin
        INNER JOIN related_stops rs ON stops.internal_id = rs.related_stop
        WHERE tust.rn <= 100
        GROUP BY
            rs.primary_stop,
            stops.id,
            stops.name,
            stops.stop_type,
            tust.data_origin
        HAVING SUM(CASE WHEN tust.is_delay THEN 1 ELSE 0 END) > 0 OR SUM(CASE WHEN tust.is_cancel THEN 1 ELSE 0 END) > 0
    )
    SELECT
        delay_and_cancel.primary_stop_id,
        delay_and_cancel.stop_id,
        delay_and_cancel.stop_name,
        delay_and_cancel.stop_type,
        delay_and_cancel.data_origin,
        delay_and_cancel.average_delay,
        delay_and_cancel.delay_count,
        delay_and_cancel.cancellation_count,
        delay_and_cancel.max_delay,
        delay_and_cancel.min_delay
    FROM delay_and_cancel
    ORDER BY
        (delay_and_cancel.delay_count + delay_and_cancel.cancellation_count) DESC,
        delay_and_cancel.average_delay DESC NULLS LAST,
        delay_and_cancel.data_origin
    LIMIT 500;
END;
$BODY$;

ALTER FUNCTION public.get_top_delayed_stops()
    OWNER TO postgres;
