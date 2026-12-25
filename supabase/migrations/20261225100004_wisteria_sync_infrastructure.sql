-- ============================================================================
-- Project Wisteria — Migration 0004: Sync Change Log, Idempotency & Conflicts
-- Target: Supabase PostgreSQL 17 (ref: xcyezpnlnrixqtqjqfvb)
-- Status: PROPOSED — DO NOT APPLY WITHOUT EXPLICIT APPROVAL
-- Design:
--   - Per-workspace monotonic `revision` allocated by locking the workspace row
--     (`SELECT ... FOR UPDATE`), guaranteeing concurrent transactions commit
--     strictly in cursor order with ZERO skipped rows.
--   - Multi-row atomic operations (e.g., finalizing an examination bundle)
--     share one `revision` with incrementing `seq_in_revision`.
-- ============================================================================

-- 1. Durable change log (paginated incremental pull cursor source)
CREATE TABLE public.sync_change_log (
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  revision bigint NOT NULL CHECK (revision >= 1),
  seq_in_revision integer NOT NULL CHECK (seq_in_revision >= 1),
  entity_type text NOT NULL,
  entity_id uuid NOT NULL,
  operation text NOT NULL CHECK (operation IN ('CREATE', 'UPDATE', 'ARCHIVE', 'RESTORE', 'DELETE', 'FINALIZE')),
  server_version integer NOT NULL CHECK (server_version >= 1),
  payload jsonb NOT NULL,
  actor_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  actor_device_id uuid NULL,
  occurred_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (workspace_id, revision, seq_in_revision),
  FOREIGN KEY (workspace_id, actor_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);

CREATE INDEX idx_sync_change_log_entity
  ON public.sync_change_log (workspace_id, entity_type, entity_id, revision DESC);

ALTER TABLE public.sync_change_log ENABLE ROW LEVEL SECURITY;

-- 2. Idempotent mutation log (NO direct client privileges)
CREATE TABLE public.sync_mutations (
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  mutation_id uuid NOT NULL,
  actor_user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE RESTRICT,
  actor_device_id uuid NULL,
  entity_type text NOT NULL,
  entity_id uuid NULL,
  operation text NOT NULL,
  result_json jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (workspace_id, mutation_id)
);

CREATE INDEX idx_sync_mutations_created ON public.sync_mutations (workspace_id, created_at DESC);

ALTER TABLE public.sync_mutations ENABLE ROW LEVEL SECURITY;

-- 3. Finalization conflicts table: preserves BOTH devices' payloads when two
--    offline workstations finalize the same examination concurrently.
CREATE TABLE public.examination_finalization_conflicts (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  examination_id uuid NOT NULL,
  winning_revision bigint NOT NULL,
  winning_snapshot jsonb NOT NULL,
  conflicting_user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE RESTRICT,
  conflicting_device_id uuid NULL,
  conflicting_mutation_id uuid NOT NULL,
  conflicting_payload jsonb NOT NULL,
  status text NOT NULL DEFAULT 'OPEN' CHECK (status IN ('OPEN', 'ACKNOWLEDGED')),
  detected_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  acknowledged_at timestamptz NULL,
  acknowledged_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  resolution_note text NULL,
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, examination_id)
    REFERENCES public.examinations (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, conflicting_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);

CREATE INDEX idx_exam_fin_conflicts_ws_status
  ON public.examination_finalization_conflicts (workspace_id, status, detected_at DESC);

ALTER TABLE public.examination_finalization_conflicts ENABLE ROW LEVEL SECURITY;

-- 4. Private helper: atomically lock workspace row & allocate next revision.
CREATE OR REPLACE FUNCTION wisteria_private.next_workspace_revision(p_workspace_id uuid)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_rev bigint;
BEGIN
  UPDATE public.workspaces
  SET sync_revision = sync_revision + 1,
      updated_at = pg_catalog.now()
  WHERE id = p_workspace_id
    AND archived_at IS NULL
  RETURNING sync_revision INTO v_rev;

  IF v_rev IS NULL THEN
    RAISE EXCEPTION 'Workspace % not found or archived', p_workspace_id
      USING ERRCODE = 'P0002';
  END IF;

  RETURN v_rev;
END;
$$;

-- 5. Private helper: append entry to durable change log.
CREATE OR REPLACE FUNCTION wisteria_private.append_change_log(
  p_workspace_id uuid,
  p_revision bigint,
  p_seq integer,
  p_entity_type text,
  p_entity_id uuid,
  p_operation text,
  p_server_version integer,
  p_payload jsonb,
  p_device_id uuid
)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  INSERT INTO public.sync_change_log (
    workspace_id,
    revision,
    seq_in_revision,
    entity_type,
    entity_id,
    operation,
    server_version,
    payload,
    actor_user_id,
    actor_device_id,
    occurred_at
  ) VALUES (
    p_workspace_id,
    p_revision,
    p_seq,
    p_entity_type,
    p_entity_id,
    p_operation,
    p_server_version,
    p_payload,
    auth.uid(),
    p_device_id,
    pg_catalog.now()
  );
$$;

REVOKE ALL ON FUNCTION wisteria_private.next_workspace_revision(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION wisteria_private.append_change_log(uuid, bigint, integer, text, uuid, text, integer, jsonb, uuid) FROM PUBLIC, anon, authenticated;
