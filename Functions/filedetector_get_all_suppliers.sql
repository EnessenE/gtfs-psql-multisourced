-- Supplier list for the file detector. The legacy columns are still returned so an older
-- detector image keeps working; new code reads import_status / active_import_id /
-- last_polled_at / upstream_modified_at instead. See
-- Migrations/supplier_import_state_model.sql.

drop function if exists filedetector_get_all_suppliers();

CREATE OR REPLACE FUNCTION public.filedetector_get_all_suppliers()
RETURNS TABLE (
    name text,
    retrievaltype int,
    datatype int,
    polling_rate interval,
    url text,
    last_updated timestamp with time zone,
    download_pending boolean,
    latest_succesfull_import_id uuid,
    last_attempt timestamp with time zone,
    e_tag text,
    last_check timestamp with time zone,
    last_check_failure timestamp with time zone,
    state text,
    last_import_start timestamp with time zone,
    last_import_success timestamp with time zone,
    last_import_failure timestamp with time zone,
    last_duration time,
    delay_import_by time,
    queued_import_id uuid,
    header_key text,
    header_value text,
    import_status text,
    active_import_id uuid,
    import_requested_at timestamp with time zone,
    import_started_at timestamp with time zone,
    current_activity text,
    last_success_at timestamp with time zone,
    last_failure_at timestamp with time zone,
    last_failure_reason text,
    last_polled_at timestamp with time zone,
    last_poll_failed_at timestamp with time zone,
    last_poll_error text,
    upstream_modified_at timestamp with time zone
)
LANGUAGE sql
AS $$
    select 
        name,
        retrieval_type,
        data_type,
        polling_rate,
        url,
        last_updated,
        download_pending,
        latest_succesfull_import_id,
        last_attempt,
        e_tag,
        last_check,
        last_check_failure,
        state,
        last_import_start,
        last_import_success,
        last_import_failure,
        last_duration,
        delay_import_by,
        queued_import_id,
        header_key,
        header_value,
        import_status,
        active_import_id,
        import_requested_at,
        import_started_at,
        current_activity,
        last_success_at,
        last_failure_at,
        last_failure_reason,
        last_polled_at,
        last_poll_failed_at,
        last_poll_error,
        upstream_modified_at
    FROM supplier_configurations
    where enabled = true
    $$;
