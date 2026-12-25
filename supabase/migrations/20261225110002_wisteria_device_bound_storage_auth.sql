-- ============================================================================
-- Project Wisteria — Proposed Migration 0009: Device-Bound Storage Authorization
-- Target: Supabase PostgreSQL 17 (ref: xcyezpnlnrixqtqjqfvb)
-- Status: PROPOSED — DO NOT APPLY WITHOUT EXPLICIT APPROVAL
--
-- Security Problem Closed:
--   In migration 0007, `storage.objects` policies checked
--   `wisteria_private.is_workspace_owner(workspace_id)` only. A revoked device
--   still holding a non-expired Supabase JWT could continue reading or
--   uploading Storage objects even though clinical RPCs blocked it via
--   `is_active_device(workspace_id, p_device_id)`.
--
-- Solution (Zero Client Trust — No Client-Supplied Device Header!):
--   1. Bind each `workspace_devices` row to the server-signed JWT `session_id`
--      claim emitted by Supabase Auth (`auth.sessions.id`).
--   2. Record bindings in an append-only audit table `public.device_session_bindings`.
--   3. Provide `public.bind_current_session_to_device(...)` and
--      `public.revoke_workspace_device(...)` RPCs.
--   4. Enforce `wisteria_private.is_current_session_active_device(workspace_id)`
--      directly on ALL 5 `storage.objects` policies (SELECT + 4 INSERT policies).
--
-- Rollout Warning:
--   Do NOT apply the `DROP POLICY` / `CREATE POLICY` replacement until the
--   updated Flutter client calls `bind_current_session_to_device()` on launch
--   and sync, otherwise existing active sessions without a binding would lose
--   Storage access until re-bound.
-- ============================================================================

-- 1. Track server-verified Auth session_id bound to each device
ALTER TABLE public.workspace_devices
  ADD COLUMN IF NOT EXISTS bound_session_id uuid NULL,
  ADD COLUMN IF NOT EXISTS revoked_at timestamptz NULL,
  ADD COLUMN IF NOT EXISTS revoked_reason text NULL;

CREATE INDEX IF NOT EXISTS idx_workspace_devices_active_session
  ON public.workspace_devices (workspace_id, user_id, bound_session_id)
  WHERE status = 'active' AND bound_session_id IS NOT NULL;

-- 2. Audit log for device <-> auth.session bindings & revocations
CREATE TABLE IF NOT EXISTS public.device_session_bindings (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  device_id uuid NOT NULL,
  user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE RESTRICT,
  session_id uuid NOT NULL,
  bound_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  revoked_at timestamptz NULL,
  revoked_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  FOREIGN KEY (workspace_id, device_id)
    REFERENCES public.workspace_devices (workspace_id, id)
    ON DELETE RESTRICT
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_device_session_bindings_unique_active
  ON public.device_session_bindings (workspace_id, session_id)
  WHERE revoked_at IS NULL;

ALTER TABLE public.device_session_bindings ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.device_session_bindings FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.device_session_bindings TO authenticated;

CREATE POLICY device_session_bindings_select_owner
  ON public.device_session_bindings
  FOR SELECT
  TO authenticated
  USING ((select wisteria_private.is_workspace_owner(workspace_id)));

-- 3. Private helper: validate workspace ownership AND server-signed JWT
--    `session_id` bound to an ACTIVE, non-revoked device (zero client trust!).
CREATE OR REPLACE FUNCTION wisteria_private.is_current_session_active_device(
  p_workspace_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_session_text text;
  v_session_id uuid;
BEGIN
  IF auth.uid() IS NULL OR p_workspace_id IS NULL THEN
    RETURN false;
  END IF;

  IF NOT wisteria_private.is_workspace_owner(p_workspace_id) THEN
    RETURN false;
  END IF;

  v_session_text := NULLIF(pg_catalog.current_setting('request.jwt.claims', true)::jsonb ->> 'session_id', '');
  IF v_session_text IS NULL OR
     v_session_text !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    RETURN false;
  END IF;

  v_session_id := v_session_text::uuid;

  RETURN EXISTS (
    SELECT 1
    FROM public.workspace_devices d
    JOIN public.device_session_bindings b
      ON b.workspace_id = d.workspace_id
     AND b.device_id = d.id
     AND b.session_id = v_session_id
     AND b.revoked_at IS NULL
    WHERE d.workspace_id = p_workspace_id
      AND d.user_id = auth.uid()
      AND d.status = 'active'
      AND d.bound_session_id = v_session_id
  );
END;
$$;

REVOKE ALL ON FUNCTION wisteria_private.is_current_session_active_device(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION wisteria_private.is_current_session_active_device(uuid) TO authenticated, postgres, service_role;

-- 4. RPC: Bind the current server-signed Auth session_id to an active device
CREATE OR REPLACE FUNCTION public.bind_current_session_to_device(
  p_workspace_id uuid,
  p_device_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_session_text text;
  v_session_id uuid;
  v_device public.workspace_devices%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required.' USING ERRCODE = '42501';
  END IF;

  IF NOT wisteria_private.is_workspace_owner(p_workspace_id) THEN
    RAISE EXCEPTION 'Not authorized for workspace %.', p_workspace_id USING ERRCODE = '42501';
  END IF;

  v_session_text := NULLIF(pg_catalog.current_setting('request.jwt.claims', true)::jsonb ->> 'session_id', '');
  IF v_session_text IS NULL OR
     v_session_text !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    RAISE EXCEPTION 'Verified auth session_id claim missing from token.' USING ERRCODE = '42501';
  END IF;
  v_session_id := v_session_text::uuid;

  SELECT * INTO v_device
  FROM public.workspace_devices
  WHERE workspace_id = p_workspace_id
    AND id = p_device_id
    AND user_id = v_uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Device % not registered in workspace %.', p_device_id, p_workspace_id
      USING ERRCODE = 'P0002';
  END IF;

  IF v_device.status <> 'active' THEN
    RAISE EXCEPTION 'Device % is revoked and cannot bind a session.', p_device_id
      USING ERRCODE = '42501';
  END IF;

  -- Close any prior active binding for this session_id inside the workspace
  UPDATE public.device_session_bindings
  SET revoked_at = pg_catalog.now()
  WHERE workspace_id = p_workspace_id
    AND session_id = v_session_id
    AND revoked_at IS NULL
    AND device_id <> p_device_id;

  INSERT INTO public.device_session_bindings (
    workspace_id, device_id, user_id, session_id
  ) VALUES (
    p_workspace_id, p_device_id, v_uid, v_session_id
  )
  ON CONFLICT (workspace_id, session_id) WHERE revoked_at IS NULL
  DO NOTHING;

  UPDATE public.workspace_devices
  SET bound_session_id = v_session_id,
      last_seen_at = pg_catalog.now(),
      updated_at = pg_catalog.now()
  WHERE workspace_id = p_workspace_id
    AND id = p_device_id;

  RETURN pg_catalog.jsonb_build_object(
    'status', 'BOUND',
    'workspace_id', p_workspace_id,
    'device_id', p_device_id
  );
END;
$$;

REVOKE ALL ON FUNCTION public.bind_current_session_to_device(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.bind_current_session_to_device(uuid, uuid) TO authenticated;

-- 5. RPC: Revoke a device and immediately sever its Storage & RPC access
CREATE OR REPLACE FUNCTION public.revoke_workspace_device(
  p_workspace_id uuid,
  p_target_device_id uuid,
  p_reason text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_revision bigint;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required.' USING ERRCODE = '42501';
  END IF;

  IF NOT wisteria_private.is_current_session_active_device(p_workspace_id) THEN
    RAISE EXCEPTION 'Only an active, session-bound owner device may revoke devices.'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.workspace_devices
  SET status = 'revoked',
      revoked_at = pg_catalog.now(),
      revoked_reason = NULLIF(trim(COALESCE(p_reason, '')), ''),
      updated_at = pg_catalog.now()
  WHERE workspace_id = p_workspace_id
    AND id = p_target_device_id
    AND user_id = v_uid
    AND status = 'active';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Active device % not found in workspace %.', p_target_device_id, p_workspace_id
      USING ERRCODE = 'P0002';
  END IF;

  UPDATE public.device_session_bindings
  SET revoked_at = pg_catalog.now(),
      revoked_by_user_id = v_uid
  WHERE workspace_id = p_workspace_id
    AND device_id = p_target_device_id
    AND revoked_at IS NULL;

  v_revision := wisteria_private.next_workspace_revision(p_workspace_id);
  PERFORM wisteria_private.append_change_log(
    p_workspace_id,
    v_revision,
    1,
    'workspace_device',
    p_target_device_id,
    'ARCHIVE',
    1,
    pg_catalog.jsonb_build_object('device_id', p_target_device_id, 'status', 'revoked'),
    NULL
  );

  RETURN pg_catalog.jsonb_build_object(
    'status', 'REVOKED',
    'workspace_id', p_workspace_id,
    'device_id', p_target_device_id,
    'revision', v_revision
  );
END;
$$;

REVOKE ALL ON FUNCTION public.revoke_workspace_device(uuid, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.revoke_workspace_device(uuid, uuid, text) TO authenticated;

-- 6. Upgrade ALL 5 Storage RLS policies to require active bound session
DROP POLICY IF EXISTS wisteria_storage_select_owner ON storage.objects;
DROP POLICY IF EXISTS wisteria_media_insert_owner ON storage.objects;
DROP POLICY IF EXISTS wisteria_docs_insert_owner ON storage.objects;
DROP POLICY IF EXISTS wisteria_reports_insert_owner ON storage.objects;
DROP POLICY IF EXISTS wisteria_doctor_assets_insert_owner ON storage.objects;

CREATE POLICY wisteria_storage_select_active_device
  ON storage.objects
  FOR SELECT
  TO authenticated
  USING (
    bucket_id IN (
      'wisteria-medical-media',
      'wisteria-medical-docs',
      'wisteria-reports',
      'wisteria-doctor-assets'
    )
    AND (select wisteria_private.is_current_session_active_device(wisteria_private.storage_object_workspace_id(name)))
  );

CREATE POLICY wisteria_media_insert_active_device
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'wisteria-medical-media'
    AND (select wisteria_private.is_current_session_active_device(wisteria_private.storage_object_workspace_id(name)))
    AND name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/patients/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/examinations/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/images/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{64}\.(jpg|jpeg|png|webp|bmp)$'
  );

CREATE POLICY wisteria_docs_insert_active_device
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'wisteria-medical-docs'
    AND (select wisteria_private.is_current_session_active_device(wisteria_private.storage_object_workspace_id(name)))
    AND name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/patients/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/documents/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{64}\.(pdf|jpg|jpeg|png)$'
  );

CREATE POLICY wisteria_reports_insert_active_device
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'wisteria-reports'
    AND (select wisteria_private.is_current_session_active_device(wisteria_private.storage_object_workspace_id(name)))
    AND name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/patients/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/examinations/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/reports/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{64}\.pdf$'
  );

CREATE POLICY wisteria_doctor_assets_insert_active_device
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'wisteria-doctor-assets'
    AND (select wisteria_private.is_current_session_active_device(wisteria_private.storage_object_workspace_id(name)))
    AND name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/doctor/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/documents/[0-9a-f]{64}\.pdf$'
  );
