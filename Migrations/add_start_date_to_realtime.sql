-- One-time migration: add TripDescriptor.start_date to the realtime tables.
--
-- After this, recreate the dependent objects from the repo files:
--   Types/trip_update_type.sql                    (fresh installs)
--   Types/trip_update_stop_time_type.sql          (fresh installs)
--   Procedures/upsert_trip_updates.sql
--   Procedures/upsert_trip_update_array_stop_time.sql
--   Functions/get_stop_times_for_trip.sql
--   Functions/get_stop_times_from_stop.sql
--
-- Why: a feed can publish the same trip once per service date (OpenOV emits entity ids
-- such as "20261220:399210348" and "20261221:399210348"). Without the start date the read
-- functions cannot tell those apart, so they joined every entity and multiplied each stop
-- (an 11-stop trip rendered as 44 rows, half of them reported as skipped because the next
-- day's times are +24h). The column is nullable: feeds that do not send start_date behave
-- exactly as before, and older irrigator builds keep inserting NULL.
--
-- Idempotent: yes (guards on the catalogs), safe to re-run.
-- Deploy order: this script first, then the irrigator that populates the column.

ALTER TABLE public.trip_updates
    ADD COLUMN IF NOT EXISTS start_date date;

ALTER TABLE public.trip_updates_stop_times
    ADD COLUMN IF NOT EXISTS start_date date;

-- Composite types used by the array upserts. ALTER TYPE ... ADD ATTRIBUTE has no
-- IF NOT EXISTS, so guard manually. Attributes are appended at the end.
--
-- The attribute already being present raises duplicate_column (42701), not
-- duplicate_object (42710) - a re-run on an already migrated database failed with
-- "column "start_date" of relation "trip_update_type" already exists" until both were
-- caught. duplicate_object stays in the list because it is what a name clash on the type
-- itself reports.
DO $$
BEGIN
    ALTER TYPE public.trip_update_type ADD ATTRIBUTE start_date date;
EXCEPTION WHEN duplicate_column OR duplicate_object THEN NULL;
END $$;

DO $$
BEGIN
    ALTER TYPE public.trip_update_stop_time_type ADD ATTRIBUTE start_date date;
EXCEPTION WHEN duplicate_column OR duplicate_object THEN NULL;
END $$;
