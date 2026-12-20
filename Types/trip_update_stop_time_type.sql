-- Type: trip_update_stop_time_type
--
-- Must stay identical to the declaration at the top of
-- Procedures/upsert_trip_update_array_stop_time.sql (which drops and recreates it).

-- DROP TYPE IF EXISTS public.trip_update_stop_time_type;

CREATE TYPE trip_update_stop_time_type AS (
    data_origin text,
    id text,
    last_updated timestamp WITH time zone,
    stop_sequence int,
    stop_id text,
    trip_id text,
    arrival_delay int,
    arrival_time timestamp with time zone,
    arrival_uncertainty int,
    departure_delay int,
    departure_time timestamp with time zone,
    departure_uncertainty int,
    schedule_relationship text,
    start_date date
);
