-- One-time migration: give supplier_configurations a coherent supplier/import state model.
--
-- After this, (re)deploy the dependent objects from the repo files:
--   Procedures/import_transition.sql              (new single write path)
--   Procedures/filedetector_mark_pending.sql      (legacy wrapper)
--   Procedures/filedetector_mark_checked.sql      (legacy wrapper)
--   Procedures/filedetector_mark_failed.sql       (legacy wrapper)
--   Procedures/harvester_mark_import_start.sql    (legacy wrapper)
--   Procedures/harvester_update_status.sql        (legacy wrapper)
--   Procedures/harvester_import_finished.sql      (legacy wrapper)
--   Procedures/harvester_mark_supplier_failed.sql (legacy wrapper)
--   Functions/filedetector_get_all_suppliers.sql
--   Functions/get_all_feeds.sql
--
-- Why: the table carried configuration, polling state and import lifecycle in one flat
-- row, and three fields lied. `last_checked` duplicated `last_check` in all 57 rows.
-- `download_pending` was only ever cleared on a *successful* import, so one failed
-- import made the file detector skip that supplier forever - which is why
-- komikaan-file-detector grew a PendingImportTimeout that republishes abandoned
-- requests. `queued_import_id` was never cleared, so it could not indicate an
-- outstanding request at all (36 rows held one while nothing was pending).
--
-- The model: `import_status` is the single source of truth for the lifecycle, and
-- `active_import_id` is non-null exactly while a request is queued or running. Every
-- terminal transition clears it, so a failed import returns the supplier to 'failed'
-- with no active request and the detector picks it up again on its own schedule. The
-- progress text the harvester used to write into `state` ("Importing shapes") moves to
-- `current_activity`, which no logic reads.
--
-- The legacy columns are still written by the legacy procedures (which now delegate
-- here) so that already-deployed service images keep working during rollout. They are
-- expected to be dropped in a later release; nothing new writes them.
--
-- Idempotent: yes (guards on the catalogs and on already-backfilled rows), safe to re-run.
-- Deploy order: this script first, then re-deploy the procedures/functions above, then
-- the harvester (2.10.0), the file detector, and finally the API.

-- 1. New columns. ---------------------------------------------------------------

ALTER TABLE public.supplier_configurations
    ADD COLUMN IF NOT EXISTS import_status text,
    ADD COLUMN IF NOT EXISTS active_import_id uuid,
    ADD COLUMN IF NOT EXISTS import_requested_at timestamp with time zone,
    ADD COLUMN IF NOT EXISTS import_started_at timestamp with time zone,
    ADD COLUMN IF NOT EXISTS import_finished_at timestamp with time zone,
    ADD COLUMN IF NOT EXISTS import_duration interval,
    ADD COLUMN IF NOT EXISTS current_activity text,
    ADD COLUMN IF NOT EXISTS last_success_at timestamp with time zone,
    ADD COLUMN IF NOT EXISTS last_failure_at timestamp with time zone,
    ADD COLUMN IF NOT EXISTS last_failure_reason text,
    ADD COLUMN IF NOT EXISTS last_successful_import_id uuid,
    ADD COLUMN IF NOT EXISTS last_polled_at timestamp with time zone,
    ADD COLUMN IF NOT EXISTS last_poll_failed_at timestamp with time zone,
    ADD COLUMN IF NOT EXISTS last_poll_error text,
    ADD COLUMN IF NOT EXISTS upstream_modified_at timestamp with time zone;

-- 2. Backfill from the legacy columns. -----------------------------------------
--
-- Only rows that have not been through this already are touched (import_status is
-- null), so a re-run does not re-derive state and clobber live transitions.

-- A pending request older than this cannot be alive: nothing clears `download_pending`
-- except a finished import, so a request nobody picked up is stuck rather than queued.
-- The same rule the file detector used for its abandoned-request recovery.
WITH derived AS (
    SELECT
        name,
        -- When the last import actually started, and whether it is still the current one.
        last_import_start,
        greatest(coalesce(last_import_success, 'epoch'::timestamp with time zone),
                 coalesce(last_import_failure, 'epoch'::timestamp with time zone)) AS last_finished,
        greatest(polling_rate * 2, interval '6 hours') AS pending_timeout,
        download_pending,
        state
    FROM public.supplier_configurations
    WHERE import_status IS NULL
), classified AS (
    SELECT
        name,
        last_import_start,
        download_pending,
        state,
        --- Start wins over queued: an import that started is 'running' until it ends.
        last_import_start IS NOT NULL
            AND last_import_start > last_finished
            AND now() - last_import_start <= pending_timeout AS is_running,
        now() - coalesce(last_import_start, last_finished) <= pending_timeout AS is_recent,
        CASE
            WHEN NOT download_pending AND state = 'Success' THEN 'succeeded'
            WHEN NOT download_pending AND state IN ('FAILED', 'Couldn''t find a file') THEN 'failed'
            WHEN NOT download_pending THEN 'idle'
            WHEN last_import_start IS NOT NULL
                 AND last_import_start > last_finished
                 AND now() - last_import_start <= pending_timeout THEN 'running'
            WHEN now() - coalesce(last_import_start, last_finished) <= pending_timeout THEN 'queued'
            -- Pending but cold: an abandoned request, which is exactly the wedge.
            ELSE 'failed'
        END AS import_status
    FROM derived
)
UPDATE public.supplier_configurations AS target
SET
    import_status = c.import_status,
    -- Never trust the legacy column here: it is set on every row and cleared on none.
    active_import_id = CASE
        WHEN c.import_status IN ('queued', 'running')
             AND target.queued_import_id IS NOT NULL
             AND target.queued_import_id <> '00000000-0000-0000-0000-000000000000'::uuid
            THEN target.queued_import_id
        -- A request that is queued but never got an id still needs one to be actionable.
        WHEN c.import_status IN ('queued', 'running')
            THEN gen_random_uuid()
        ELSE NULL
    END,
    import_requested_at = CASE
        WHEN c.import_status IN ('queued', 'running')
            THEN coalesce(c.last_import_start, target.last_check)
        ELSE NULL
    END,
    import_started_at = target.last_import_start,
    import_finished_at = nullif(greatest(coalesce(target.last_import_success, 'epoch'::timestamp with time zone),
                                         coalesce(target.last_import_failure, 'epoch'::timestamp with time zone)),
                                'epoch'::timestamp with time zone),
    -- Only a finish that came after the start measures anything. A wedged request can have
    -- last_import_start newer than last_import_success, which would otherwise be negative.
    import_duration = CASE
        WHEN target.last_import_start IS NOT NULL
             AND greatest(coalesce(target.last_import_success, 'epoch'::timestamp with time zone),
                          coalesce(target.last_import_failure, 'epoch'::timestamp with time zone))
                 >= target.last_import_start
            THEN greatest(coalesce(target.last_import_success, 'epoch'::timestamp with time zone),
                          coalesce(target.last_import_failure, 'epoch'::timestamp with time zone))
                 - target.last_import_start
        ELSE NULL
    END,
    -- Progress text only means something while an import is actually running.
    current_activity = CASE
        WHEN c.import_status = 'running'
             AND c.state NOT IN ('Import pending', 'Success', 'FAILED', 'Couldn''t find a file')
            THEN c.state
        ELSE NULL
    END,
    last_success_at = target.last_import_success,
    last_failure_at = CASE
        WHEN c.import_status = 'failed' AND target.last_import_failure IS NULL
            THEN coalesce(c.last_import_start, target.last_check)
        ELSE target.last_import_failure
    END,
    last_failure_reason = CASE
        WHEN c.state IN ('FAILED', 'Couldn''t find a file') THEN c.state
        WHEN c.import_status = 'failed' THEN 'abandoned request'
        ELSE NULL
    END,
    last_successful_import_id = CASE
        WHEN target.latest_succesfull_import_id = '00000000-0000-0000-0000-000000000000'::uuid THEN NULL
        ELSE target.latest_succesfull_import_id
    END,
    last_polled_at = coalesce(target.last_check, target.last_checked),
    last_poll_failed_at = target.last_check_failure,
    last_poll_error = CASE
        WHEN c.state = 'Couldn''t find a file' THEN c.state
        ELSE NULL
    END,
    -- The 1970 default means "never recorded", not "modified in 1970".
    upstream_modified_at = CASE
        WHEN target.last_updated > '1970-01-02'::timestamp with time zone THEN target.last_updated
        ELSE NULL
    END
FROM classified AS c
WHERE target.name = c.name;

-- 3. Defaults and the invariant. ----------------------------------------------

UPDATE public.supplier_configurations
SET import_status = 'idle'
WHERE import_status IS NULL;

ALTER TABLE public.supplier_configurations
    ALTER COLUMN import_status SET DEFAULT 'idle',
    ALTER COLUMN import_status SET NOT NULL;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conname = 'ck_supplier_configurations_import_status'
          AND conrelid = 'public.supplier_configurations'::regclass)
    THEN
        ALTER TABLE public.supplier_configurations
            ADD CONSTRAINT ck_supplier_configurations_import_status
            CHECK (import_status IN ('idle', 'queued', 'running', 'succeeded', 'failed'));
    END IF;

    -- The core invariant: an active request exists exactly while queued or running.
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conname = 'ck_supplier_configurations_active_import'
          AND conrelid = 'public.supplier_configurations'::regclass)
    THEN
        ALTER TABLE public.supplier_configurations
            ADD CONSTRAINT ck_supplier_configurations_active_import
            CHECK (
                (active_import_id IS NULL AND import_status IN ('idle', 'succeeded', 'failed'))
                OR (active_import_id IS NOT NULL AND import_status IN ('queued', 'running'))
            );
    END IF;
END
$$;

-- 4. Lookup index for "what is in the queue". ---------------------------------

CREATE INDEX IF NOT EXISTS ix_supplier_configurations_import_status
    ON public.supplier_configurations (import_status)
    WHERE import_status IN ('queued', 'running');
