-- Trigger function: log alert changes into public.alerts_history.
--
-- Attached to public.alerts and public.alert_active_periods (see
-- Triggers/alerts_history.sql). On UPDATE only the tracked fields are diffed;
-- if nothing relevant changed (e.g. only last_updated was refreshed by a poll),
-- nothing is inserted.

-- DROP FUNCTION IF EXISTS public.log_alerts_history();

CREATE OR REPLACE FUNCTION public.log_alerts_history()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
DECLARE
    oldj jsonb;
    newj jsonb;
    f text;
BEGIN
    IF TG_TABLE_NAME = 'alerts' THEN
        IF TG_OP = 'INSERT' THEN
            INSERT INTO public.alerts_history (alert_id, data_origin, change_type, field, old_value, new_value, snapshot)
            VALUES (NEW.id, NEW.data_origin, 'created', NULL, NULL, NULL, to_jsonb(NEW));
            RETURN NEW;
        ELSIF TG_OP = 'DELETE' THEN
            INSERT INTO public.alerts_history (alert_id, data_origin, change_type, field, old_value, new_value, snapshot)
            VALUES (OLD.id, OLD.data_origin, 'deleted', NULL, NULL, NULL, to_jsonb(OLD));
            RETURN OLD;
        END IF;

        -- UPDATE: one history row per tracked field that actually changed
        oldj := to_jsonb(OLD);
        newj := to_jsonb(NEW);
        FOREACH f IN ARRAY ARRAY[
            'cause', 'effect', 'url', 'header_text', 'description_text',
            'tts_header_text', 'tts_description_text', 'severity_level', 'is_deleted'
        ] LOOP
            IF (oldj ->> f) IS DISTINCT FROM (newj ->> f) THEN
                INSERT INTO public.alerts_history (alert_id, data_origin, change_type, field, old_value, new_value, snapshot)
                VALUES (NEW.id, NEW.data_origin, 'updated', f, oldj ->> f, newj ->> f, newj);
            END IF;
        END LOOP;
        RETURN NEW;
    ELSIF TG_TABLE_NAME = 'alert_active_periods' THEN
        IF TG_OP = 'INSERT' THEN
            -- The every-minute cleanup deletes periods not refreshed for 5 minutes and
            -- the feed re-inserts them on its next poll (ON CONFLICT DO NOTHING never
            -- updates). Suppress that remove+add flap: if a period was removed recently
            -- and the re-added one is the same period, drop the removal entry and log
            -- nothing. "Ongoing" periods (end_time NULL) carry a rolling start_time
            -- (start = now each poll), so for those any recent removal of the same
            -- alert counts as the same period.
            DELETE FROM public.alerts_history h
            WHERE h.data_origin = NEW.data_origin
              AND h.alert_id = NEW.id
              AND h.change_type = 'period_removed'
              AND h.changed_at > now() - interval '30 minutes'
              AND (
                    NEW.end_time IS NULL
                    OR h.old_value = COALESCE(NEW.start_time::text, '?') || ' → ' || COALESCE(NEW.end_time::text, '?')
                  );
            IF FOUND THEN
                RETURN NEW;
            END IF;
            INSERT INTO public.alerts_history (alert_id, data_origin, change_type, field, old_value, new_value, snapshot)
            VALUES (NEW.id, NEW.data_origin, 'period_added', NULL, NULL,
                    COALESCE(NEW.start_time::text, '?') || ' → ' || COALESCE(NEW.end_time::text, '?'),
                    to_jsonb(NEW));
            RETURN NEW;
        ELSIF TG_OP = 'DELETE' THEN
            INSERT INTO public.alerts_history (alert_id, data_origin, change_type, field, old_value, new_value, snapshot)
            VALUES (OLD.id, OLD.data_origin, 'period_removed', NULL,
                    COALESCE(OLD.start_time::text, '?') || ' → ' || COALESCE(OLD.end_time::text, '?'),
                    NULL, to_jsonb(OLD));
            RETURN OLD;
        END IF;

        -- UPDATE: diff the period times (this is the "end time changed" case).
        --
        -- Record at most one entry per field per hour. Several feeds republish a rolling
        -- window on every poll - geops.ch moves both ends a day forward each cycle - which
        -- is two history rows per period per poll. Now that periods survive between polls
        -- (they follow the alert instead of being pruned every five minutes) that went from
        -- zero rows to roughly 200k in twenty minutes, all of it the same alert restating
        -- itself, and it also pushed almost every alert past the "more than 100 records,
        -- keep everything" retention exemption.
        --
        -- The current window is always readable from alert_active_periods, so the log only
        -- has to answer "did this alert's window move", not "how often did the feed repeat
        -- it". A change that only shows up inside the hour is still visible on the alert
        -- itself; a shrunk, extended or withdrawn window keeps its first entry.
        oldj := to_jsonb(OLD);
        newj := to_jsonb(NEW);
        FOREACH f IN ARRAY ARRAY['start_time', 'end_time'] LOOP
            IF (oldj ->> f) IS DISTINCT FROM (newj ->> f)
               AND NOT EXISTS (
                    SELECT 1
                    FROM public.alerts_history h
                    WHERE h.data_origin = NEW.data_origin
                      AND h.alert_id = NEW.id
                      AND h.change_type = 'period_updated'
                      AND h.field = f
                      AND h.changed_at > now() - interval '1 hour'
               )
            THEN
                INSERT INTO public.alerts_history (alert_id, data_origin, change_type, field, old_value, new_value, snapshot)
                VALUES (NEW.id, NEW.data_origin, 'period_updated', f, oldj ->> f, newj ->> f, newj);
            END IF;
        END LOOP;
        RETURN NEW;
    END IF;

    RETURN COALESCE(NEW, OLD);
END;
$function$;

ALTER FUNCTION public.log_alerts_history()
    OWNER TO postgres;
