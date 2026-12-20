-- In reality we should split off this table to a "imports" table for historic data. But for now its a fine hack
--
-- Three groups live here, which is why it is easy to misread:
--   * configuration     name, enabled, retrieval_type, data_type, polling_rate, url, credentials, credits
--   * polling state     last_polled_at, last_poll_failed_at, last_poll_error, upstream_modified_at
--   * import lifecycle  import_status, active_import_id, import_* timestamps, current_activity, last_*
--
-- The lifecycle columns are the source of truth; the legacy block above them (download_pending,
-- queued_import_id, state, last_checked, last_check, last_attempt, last_updated, last_duration,
-- latest_succesfull_import_id) is still written by the compatibility wrappers in Procedures/ so
-- that already-deployed service images keep working, and is due to be dropped. See
-- docs/supplier-import-state-model.md in komikaan-docs.
CREATE TABLE public.supplier_configurations
(
    name text NOT NULL,
    enabled boolean NOT NULL DEFAULT true,
    retrieval_type integer NOT NULL,
    credits text NOT NULL,
    data_type integer NOT NULL,
    polling_rate interval NOT NULL,
    url text NOT NULL,
    last_updated timestamp with time zone NOT NULL DEFAULT '1970-01-01 00:00:00+01'::timestamp with time zone,
    download_pending boolean NOT NULL DEFAULT false,
    latest_succesfull_import_id uuid NOT NULL DEFAULT '00000000-0000-0000-0000-000000000000'::uuid,
    last_attempt timestamp with time zone,
    e_tag text,
    last_checked timestamp with time zone,
    last_check_failure timestamp with time zone,
    state text NOT NULL DEFAULT 'unknown'::text,
    last_check timestamp with time zone NOT NULL,
    last_import_start timestamp with time zone NULL,
    last_import_success timestamp with time zone NULL,
    last_import_failure timestamp with time zone NULL,
    last_duration time without time zone NOT NULL DEFAULT '00:00:00'::time without time zone,
    queued_import_id uuid NOT NULL DEFAULT '00000000-0000-0000-0000-000000000000'::uuid,
    header_key text NULL,
    header_value text NULL,
    delay_import_by time without time zone NOT NULL DEFAULT '00:30:00'::time without time zone,
    coverage_range integer DEFAULT 10000,
    -- Polling state, owned by the file detector.
    last_polled_at timestamp with time zone,
    last_poll_failed_at timestamp with time zone,
    last_poll_error text,
    upstream_modified_at timestamp with time zone,
    -- Import lifecycle, owned by the harvester. import_status plus active_import_id replace the
    -- download_pending flag: a request exists exactly while the status is queued or running.
    import_status text NOT NULL DEFAULT 'idle',
    active_import_id uuid,
    import_requested_at timestamp with time zone,
    import_started_at timestamp with time zone,
    import_finished_at timestamp with time zone,
    import_duration interval,
    current_activity text,
    last_success_at timestamp with time zone,
    last_failure_at timestamp with time zone,
    last_failure_reason text,
    last_successful_import_id uuid,
    CONSTRAINT pk_supplier_configurations PRIMARY KEY (name),
    CONSTRAINT ck_supplier_configurations_import_status
        CHECK (import_status IN ('idle', 'queued', 'running', 'succeeded', 'failed')),
    CONSTRAINT ck_supplier_configurations_active_import
        CHECK (
            (active_import_id IS NULL AND import_status IN ('idle', 'succeeded', 'failed'))
            OR (active_import_id IS NOT NULL AND import_status IN ('queued', 'running'))
        )
)

TABLESPACE pg_default;

ALTER TABLE IF EXISTS public.supplier_configurations
    OWNER to postgres;

-- Queue lookups only ever care about the two live states, so index just those.
CREATE INDEX ix_supplier_configurations_import_status
    ON public.supplier_configurations USING btree
    (import_status ASC NULLS LAST)
    TABLESPACE pg_default
    WHERE import_status IN ('queued', 'running');
