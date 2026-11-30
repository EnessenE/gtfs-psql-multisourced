-- PROCEDURE: public.merge_stop(text, text)
-- DROP PROCEDURE IF EXISTS public.merge_stop(text, text);
CREATE OR REPLACE PROCEDURE public.cleanup_realtime_data()
LANGUAGE 'plpgsql'
AS $BODY$
BEGIN
    DELETE FROM position_entities
    WHERE last_updated < now () - INTERVAL '5 minutes' or measurement_time < now () - INTERVAL '5 minutes';

    DELETE FROM alert_entities
    WHERE last_updated < now () - INTERVAL '5 minutes';

    DELETE FROM alerts
    WHERE last_updated < now () - INTERVAL '5 minutes';

    DELETE FROM trip_updates
    WHERE last_updated < now () - INTERVAL '5 minutes';

    DELETE FROM trip_updates_stop_times
    WHERE last_updated < now () - INTERVAL '5 minutes';

    DELETE FROM alert_active_periods
    WHERE last_updated < now () - INTERVAL '5 minutes';

    -- Alert change history (log book) retention:
    --   * alert still active (live row in alerts, not marked deleted): keep 30 days
    --   * alert with more than 100 history records: keep everything
    --   * everything else: keep 4 days
    WITH alert_record_counts AS (
        SELECT data_origin, alert_id, count(*) AS record_count
        FROM alerts_history
        GROUP BY data_origin, alert_id
    )
    DELETE FROM alerts_history h
    USING alert_record_counts c
    WHERE c.data_origin = h.data_origin
      AND c.alert_id = h.alert_id
      AND c.record_count <= 100
      AND h.changed_at < CASE
            WHEN EXISTS (
                SELECT 1
                FROM alerts a
                WHERE a.data_origin = h.data_origin
                  AND a.id = h.alert_id
                  AND a.is_deleted IS DISTINCT FROM true
            )
            THEN now () - INTERVAL '30 days'
            ELSE now () - INTERVAL '4 days'
          END;
END;
$BODY$;

