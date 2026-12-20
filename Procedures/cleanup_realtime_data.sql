-- PROCEDURE: public.merge_stop(text, text)
-- DROP PROCEDURE IF EXISTS public.merge_stop(text, text);
CREATE OR REPLACE PROCEDURE public.cleanup_realtime_data()
LANGUAGE 'plpgsql'
AS $BODY$
BEGIN
    DELETE FROM position_entities
    WHERE last_updated < now () - INTERVAL '5 minutes' or measurement_time < now () - INTERVAL '5 minutes';

    DELETE FROM trip_updates
    WHERE last_updated < now () - INTERVAL '5 minutes';

    DELETE FROM trip_updates_stop_times
    WHERE last_updated < now () - INTERVAL '5 minutes';

    -- Alerts are soft-deleted first and only removed much later.
    --
    -- Hard-deleting an alert as soon as it was five minutes old turned every transient gap
    -- into a delete + create pair in alerts_history. A gap is easy to get: a feed's alert
    -- transaction is one unit of work, so a single deadlock on alert_entities rolled the
    -- whole feed back, the alerts kept their previous last_updated, they aged out here and
    -- the next poll re-created them. That is why one alert showed "created, deleted, created,
    -- deleted" and why whole feeds flapped together (427 OpenOV alerts at once, twice a day).
    --
    -- Flipping is_deleted instead keeps the row, so the next poll revives it with a single
    -- "is_deleted: true -> false" entry, and the read functions filter is_deleted IS NOT TRUE.
    UPDATE alerts
    SET is_deleted = true
    WHERE is_deleted IS NOT TRUE
      AND last_updated < now () - INTERVAL '5 minutes';

    -- Retention: 48 hours after the last publication the alert is removed for good. Its
    -- active periods and informed entities go with it (both have ON DELETE CASCADE), so they
    -- follow the alert instead of being pruned on their own five-minute timer - which is what
    -- used to make periods and stop links flap as well.
    DELETE FROM alerts
    WHERE is_deleted
      AND last_updated < now () - INTERVAL '48 hours';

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

