-- Table: public.alerts_history
--
-- Log book for alert changes, written by triggers (see Triggers/alerts_history.sql).
-- One row per changed field per change event. If an upsert changes nothing,
-- no row is written. Retention is handled by cleanup_realtime_data():
-- 4 days, 30 days while the alert is still active, and never deleted for
-- alerts that have more than 100 history records.
-- No FK to alerts on purpose: history must survive the realtime cleanup deleting
-- the live alert row.

-- DROP TABLE IF EXISTS public.alerts_history;

CREATE TABLE IF NOT EXISTS public.alerts_history
(
    internal_id bigint GENERATED ALWAYS AS IDENTITY NOT NULL,
    alert_id text NOT NULL,
    data_origin character varying(100) NOT NULL,
    changed_at timestamp with time zone NOT NULL DEFAULT now(),
    change_type text NOT NULL,          -- created | updated | deleted | period_added | period_updated | period_removed
    field text,                         -- alerts column that changed, or start_time/end_time for periods
    old_value text,
    new_value text,
    snapshot jsonb,                     -- full row (alert or period) as of the change
    CONSTRAINT pk_alerts_history PRIMARY KEY (internal_id)
);

CREATE INDEX IF NOT EXISTS ix_alerts_history_alert
    ON public.alerts_history USING btree (data_origin, alert_id, changed_at DESC);

CREATE INDEX IF NOT EXISTS ix_alerts_history_changed_at
    ON public.alerts_history USING btree (changed_at);

ALTER TABLE IF EXISTS public.alerts_history
    OWNER to postgres;
