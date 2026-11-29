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

        -- UPDATE: diff the period times (this is the "end time changed" case)
        oldj := to_jsonb(OLD);
        newj := to_jsonb(NEW);
        FOREACH f IN ARRAY ARRAY['start_time', 'end_time'] LOOP
            IF (oldj ->> f) IS DISTINCT FROM (newj ->> f) THEN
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
