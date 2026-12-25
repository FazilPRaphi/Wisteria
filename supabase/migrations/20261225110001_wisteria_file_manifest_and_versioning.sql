-- ============================================================================
-- Project Wisteria — Proposed Migration 0008: Authoritative Cloud File Manifest
-- Target: Supabase PostgreSQL 17 (ref: xcyezpnlnrixqtqjqfvb)
-- Status: PROPOSED — DO NOT APPLY WITHOUT EXPLICIT APPROVAL
--
-- Purpose:
--   1. Separates immutable clinical records (completed examinations, medical
--      images, final reports, credentials) from authoritative file transport
--      metadata.
--   2. Eliminates ambiguous Storage object selection when multiple versions
--      exist by assigning a monotonic `file_version` per (workspace, entity).
--   3. Server-verifies existence, MIME type, byte count, workspace prefix, and
--      content-addressed SHA-256 object path inside `storage.objects` before
--      recording an entry in `public.cloud_file_manifest`.
--   4. Strictly append-only (`prevent_append_only_update` + `prevent_hard_delete`),
--      with RLS enabled and zero direct client write grants.
-- ============================================================================

-- 1. Append-only authoritative file manifest table
CREATE TABLE public.cloud_file_manifest (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  entity_type text NOT NULL CHECK (
    entity_type IN (
      'doctor_profile',
      'medical_document',
      'medical_image',
      'final_report'
    )
  ),
  entity_id uuid NOT NULL,
  file_version integer NOT NULL CHECK (file_version >= 1),
  storage_bucket text NOT NULL CHECK (
    storage_bucket IN (
      'wisteria-medical-media',
      'wisteria-medical-docs',
      'wisteria-reports',
      'wisteria-doctor-assets'
    )
  ),
  storage_object_path text NOT NULL,
  sha256 text NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
  byte_count bigint NOT NULL CHECK (byte_count > 0 AND byte_count <= 52428800),
  mime_type text NOT NULL CHECK (
    mime_type IN (
      'application/pdf',
      'image/jpeg',
      'image/png',
      'image/webp',
      'image/bmp'
    )
  ),
  verification_state text NOT NULL DEFAULT 'VERIFIED'
    CHECK (verification_state IN ('VERIFIED', 'UNAVAILABLE')),
  uploaded_by_user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE RESTRICT,
  uploaded_by_device_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (workspace_id, entity_type, entity_id, file_version),
  UNIQUE (storage_bucket, storage_object_path),
  FOREIGN KEY (workspace_id, uploaded_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id)
    ON DELETE RESTRICT
);

CREATE INDEX idx_cloud_file_manifest_lookup
  ON public.cloud_file_manifest (workspace_id, entity_type, entity_id, file_version DESC);

CREATE INDEX idx_cloud_file_manifest_sha256
  ON public.cloud_file_manifest (workspace_id, sha256);

ALTER TABLE public.cloud_file_manifest ENABLE ROW LEVEL SECURITY;

-- Enforce bucket/MIME/size/path consistency at the table level as defense-in-depth.
ALTER TABLE public.cloud_file_manifest
  ADD CONSTRAINT chk_file_manifest_bucket_rules CHECK (
    (
      storage_bucket = 'wisteria-medical-media'
      AND byte_count <= 26214400
      AND mime_type IN ('image/jpeg', 'image/png', 'image/webp', 'image/bmp')
      AND storage_object_path ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/patients/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/examinations/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/images/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{64}\.(jpg|jpeg|png|webp|bmp)$'
    )
    OR (
      storage_bucket = 'wisteria-medical-docs'
      AND byte_count <= 52428800
      AND mime_type IN ('application/pdf', 'image/jpeg', 'image/png')
      AND storage_object_path ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/patients/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/documents/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{64}\.(pdf|jpg|jpeg|png)$'
    )
    OR (
      storage_bucket = 'wisteria-reports'
      AND byte_count <= 26214400
      AND mime_type = 'application/pdf'
      AND storage_object_path ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/patients/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/examinations/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/reports/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{64}\.pdf$'
    )
    OR (
      storage_bucket = 'wisteria-doctor-assets'
      AND byte_count <= 26214400
      AND mime_type = 'application/pdf'
      AND storage_object_path ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/doctor/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/documents/[0-9a-f]{64}\.pdf$'
    )
  );

-- 2. Strictly append-only & no hard-delete triggers
CREATE TRIGGER trg_cloud_file_manifest_append_only
  BEFORE UPDATE ON public.cloud_file_manifest
  FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.prevent_append_only_update();

CREATE TRIGGER trg_cloud_file_manifest_no_delete
  BEFORE DELETE ON public.cloud_file_manifest
  FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.prevent_hard_delete();

-- 3. Deterministic latest-version view (security_invoker = true!)
CREATE VIEW public.latest_verified_file_manifest
WITH (security_invoker = true) AS
SELECT DISTINCT ON (workspace_id, entity_type, entity_id)
  id,
  workspace_id,
  entity_type,
  entity_id,
  file_version,
  storage_bucket,
  storage_object_path,
  sha256,
  byte_count,
  mime_type,
  verification_state,
  uploaded_by_user_id,
  uploaded_by_device_id,
  created_at
FROM public.cloud_file_manifest
ORDER BY workspace_id, entity_type, entity_id, file_version DESC;

-- 4. Explicit grants & RLS SELECT-only policies (zero direct client writes)
REVOKE ALL ON public.cloud_file_manifest FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.latest_verified_file_manifest FROM PUBLIC, anon, authenticated;

GRANT SELECT ON public.cloud_file_manifest TO authenticated;
GRANT SELECT ON public.latest_verified_file_manifest TO authenticated;

CREATE POLICY cloud_file_manifest_select_owner
  ON public.cloud_file_manifest
  FOR SELECT
  TO authenticated
  USING ((select wisteria_private.is_workspace_owner(workspace_id)));

-- 5. Idempotent transactional RPC to register a server-verified Storage object
--    in the append-only manifest without modifying immutable clinical records.
CREATE OR REPLACE FUNCTION public.register_verified_file_manifest(
  p_workspace_id uuid,
  p_device_id uuid,
  p_mutation_id uuid,
  p_entity_type text,
  p_entity_id uuid,
  p_storage_bucket text,
  p_storage_object_path text,
  p_sha256 text,
  p_byte_count bigint,
  p_mime_type text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_existing_mut jsonb;
  v_entity_exists boolean := false;
  v_obj_size bigint;
  v_obj_mime text;
  v_obj_ws uuid;
  v_next_version integer;
  v_revision bigint;
  v_manifest_row public.cloud_file_manifest%ROWTYPE;
  v_result jsonb;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required.' USING ERRCODE = '42501';
  END IF;

  IF NOT wisteria_private.is_workspace_owner(p_workspace_id) THEN
    RAISE EXCEPTION 'Not authorized for workspace %.', p_workspace_id USING ERRCODE = '42501';
  END IF;

  IF NOT wisteria_private.is_active_device(p_workspace_id, p_device_id) THEN
    RAISE EXCEPTION 'Device % is not active for workspace %.', p_device_id, p_workspace_id
      USING ERRCODE = '42501';
  END IF;

  -- Idempotency check
  SELECT result_json INTO v_existing_mut
  FROM public.sync_mutations
  WHERE workspace_id = p_workspace_id AND mutation_id = p_mutation_id;
  IF FOUND THEN
    RETURN v_existing_mut;
  END IF;

  -- Validate leading workspace UUID matches p_workspace_id
  v_obj_ws := wisteria_private.storage_object_workspace_id(p_storage_object_path);
  IF v_obj_ws IS DISTINCT FROM p_workspace_id THEN
    RAISE EXCEPTION 'Storage object path does not belong to workspace %.', p_workspace_id
      USING ERRCODE = '42501';
  END IF;

  -- Validate parent clinical entity belongs to this exact workspace
  CASE p_entity_type
    WHEN 'doctor_profile' THEN
      SELECT EXISTS(
        SELECT 1 FROM public.doctor_profiles
        WHERE workspace_id = p_workspace_id AND id = p_entity_id
      ) INTO v_entity_exists;
    WHEN 'medical_document' THEN
      SELECT EXISTS(
        SELECT 1 FROM public.medical_documents
        WHERE workspace_id = p_workspace_id AND id = p_entity_id
      ) INTO v_entity_exists;
    WHEN 'medical_image' THEN
      SELECT EXISTS(
        SELECT 1 FROM public.medical_images
        WHERE workspace_id = p_workspace_id AND id = p_entity_id
      ) INTO v_entity_exists;
    WHEN 'final_report' THEN
      SELECT EXISTS(
        SELECT 1 FROM public.final_reports
        WHERE workspace_id = p_workspace_id AND id = p_entity_id
      ) INTO v_entity_exists;
    ELSE
      RAISE EXCEPTION 'Unsupported entity_type: %', p_entity_type USING ERRCODE = '22023';
  END CASE;

  IF NOT v_entity_exists THEN
    RAISE EXCEPTION 'Clinical entity %:% not found in workspace %.',
      p_entity_type, p_entity_id, p_workspace_id
      USING ERRCODE = 'P0002';
  END IF;

  -- Verify trailing content-addressed digest matches declared SHA-256
  IF p_sha256 IS NULL OR p_sha256 !~* '^[0-9a-f]{64}$' OR
     p_storage_object_path !~* ('/' || p_sha256 || '\.(pdf|jpg|jpeg|png|webp|bmp)$') THEN
    RAISE EXCEPTION 'Storage object filename digest does not match sha256.'
      USING ERRCODE = '22023';
  END IF;

  -- Server-verify object exists in storage.objects with matching size & MIME
  SELECT
    NULLIF(o.metadata->>'size', '')::bigint,
    NULLIF(o.metadata->>'mimetype', '')
  INTO v_obj_size, v_obj_mime
  FROM storage.objects o
  WHERE o.bucket_id = p_storage_bucket
    AND o.name = p_storage_object_path;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Storage object not found in bucket %.', p_storage_bucket
      USING ERRCODE = 'P0002';
  END IF;

  IF v_obj_size IS DISTINCT FROM p_byte_count THEN
    RAISE EXCEPTION 'Storage byte count mismatch (server=%, declared=%).',
      v_obj_size, p_byte_count
      USING ERRCODE = '22023';
  END IF;

  IF lower(COALESCE(v_obj_mime, '')) <> lower(p_mime_type) THEN
    RAISE EXCEPTION 'Storage MIME type mismatch (server=%, declared=%).',
      v_obj_mime, p_mime_type
      USING ERRCODE = '22023';
  END IF;

  -- If the exact object path is already registered in this workspace, return it
  SELECT * INTO v_manifest_row
  FROM public.cloud_file_manifest
  WHERE storage_bucket = p_storage_bucket
    AND storage_object_path = p_storage_object_path;

  IF FOUND THEN
    IF v_manifest_row.workspace_id <> p_workspace_id THEN
      RAISE EXCEPTION 'Cross-workspace manifest collision rejected.' USING ERRCODE = '42501';
    END IF;
    v_result := pg_catalog.jsonb_build_object(
      'status', 'EXISTS',
      'manifest_id', v_manifest_row.id,
      'file_version', v_manifest_row.file_version,
      'storage_bucket', v_manifest_row.storage_bucket,
      'storage_object_path', v_manifest_row.storage_object_path,
      'sha256', v_manifest_row.sha256,
      'byte_count', v_manifest_row.byte_count,
      'mime_type', v_manifest_row.mime_type
    );
    INSERT INTO public.sync_mutations (
      workspace_id, mutation_id, actor_user_id, actor_device_id,
      entity_type, entity_id, operation, result_json
    ) VALUES (
      p_workspace_id, p_mutation_id, v_uid, p_device_id,
      'file_manifest', v_manifest_row.id, 'CREATE', v_result
    );
    RETURN v_result;
  END IF;

  -- Lock workspace revision row atomically to prevent version races
  v_revision := wisteria_private.next_workspace_revision(p_workspace_id);

  SELECT COALESCE(MAX(file_version), 0) + 1 INTO v_next_version
  FROM public.cloud_file_manifest
  WHERE workspace_id = p_workspace_id
    AND entity_type = p_entity_type
    AND entity_id = p_entity_id;

  INSERT INTO public.cloud_file_manifest (
    workspace_id,
    entity_type,
    entity_id,
    file_version,
    storage_bucket,
    storage_object_path,
    sha256,
    byte_count,
    mime_type,
    verification_state,
    uploaded_by_user_id,
    uploaded_by_device_id
  ) VALUES (
    p_workspace_id,
    p_entity_type,
    p_entity_id,
    v_next_version,
    p_storage_bucket,
    p_storage_object_path,
    lower(p_sha256),
    p_byte_count,
    lower(p_mime_type),
    'VERIFIED',
    v_uid,
    p_device_id
  )
  RETURNING * INTO v_manifest_row;

  v_result := pg_catalog.jsonb_build_object(
    'status', 'CREATED',
    'manifest_id', v_manifest_row.id,
    'file_version', v_manifest_row.file_version,
    'revision', v_revision,
    'storage_bucket', v_manifest_row.storage_bucket,
    'storage_object_path', v_manifest_row.storage_object_path,
    'sha256', v_manifest_row.sha256,
    'byte_count', v_manifest_row.byte_count,
    'mime_type', v_manifest_row.mime_type
  );

  PERFORM wisteria_private.append_change_log(
    p_workspace_id,
    v_revision,
    1,
    'file_manifest',
    v_manifest_row.id,
    'CREATE',
    v_manifest_row.file_version,
    pg_catalog.to_jsonb(v_manifest_row),
    p_device_id
  );

  INSERT INTO public.sync_mutations (
    workspace_id, mutation_id, actor_user_id, actor_device_id,
    entity_type, entity_id, operation, result_json
  ) VALUES (
    p_workspace_id, p_mutation_id, v_uid, p_device_id,
    'file_manifest', v_manifest_row.id, 'CREATE', v_result
  );

  RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION public.register_verified_file_manifest(uuid, uuid, uuid, text, uuid, text, text, text, bigint, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_verified_file_manifest(uuid, uuid, uuid, text, uuid, text, text, text, bigint, text) TO authenticated;
