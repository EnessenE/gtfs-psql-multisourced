
-- Supplier list for the API. The legacy columns are still returned so an older API image
-- keeps working; the import lifecycle fields (import_status, import_requested_at, ...)
-- are the ones new code should read. See Migrations/supplier_import_state_model.sql.

drop function if exists get_all_feeds();

CREATE OR REPLACE FUNCTION public.get_all_feeds()
    RETURNS TABLE(
        name text,
        credits text,
        "interval" interval,
        download_pending boolean,
        last_checked timestamp with time zone,
        "state" text,
        last_check_failure timestamp with time zone,
        last_import_start timestamp with time zone,
        last_import_success timestamp with time zone,
        last_import_failure timestamp with time zone,
		stops int,
		routes int,
		agencies int,
		trips int,
		alerts int,
		vehicles int,
		realtime bool,
        import_status text,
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
        last_polled_at timestamp with time zone,
        last_poll_failed_at timestamp with time zone,
        last_poll_error text,
        upstream_modified_at timestamp with time zone)
    LANGUAGE 'sql'
    COST 100 VOLATILE PARALLEL UNSAFE ROWS 1000
    AS $BODY$
    SELECT
        supplier_configurations.name,
        supplier_configurations.credits,
        supplier_configurations.polling_rate,
        supplier_configurations.download_pending,
        supplier_configurations.last_checked,
        supplier_configurations.state,
        supplier_configurations.last_check_failure,
        supplier_configurations.last_import_start,
        supplier_configurations.last_import_success,
        supplier_configurations.last_import_failure,
		(select count(*) from stops where stops.data_origin = supplier_configurations.name) stops,
		(select count(*) from routes where routes.data_origin = supplier_configurations.name) routes,
		(select count(*) from agencies where agencies.data_origin = supplier_configurations.name) agencies,
		(select count(*) from trips where trips.data_origin = supplier_configurations.name) trips,
		(select count(*) from alerts where alerts.data_origin = supplier_configurations.name) alerts,
		(select count(*) from position_entities where position_entities.data_origin = supplier_configurations.name) vehicles,
		(select count(*) from realtime_configurations where realtime_configurations.supplier_configuration_name = supplier_configurations.name AND realtime_configurations.enabled) > 0,
        supplier_configurations.import_status,
        supplier_configurations.active_import_id,
        supplier_configurations.import_requested_at,
        supplier_configurations.import_started_at,
        supplier_configurations.import_finished_at,
        supplier_configurations.import_duration,
        supplier_configurations.current_activity,
        supplier_configurations.last_success_at,
        supplier_configurations.last_failure_at,
        supplier_configurations.last_failure_reason,
        supplier_configurations.last_successful_import_id,
        supplier_configurations.last_polled_at,
        supplier_configurations.last_poll_failed_at,
        supplier_configurations.last_poll_error,
        supplier_configurations.upstream_modified_at
    FROM
        public.supplier_configurations
$BODY$;


select * from get_all_feeds();