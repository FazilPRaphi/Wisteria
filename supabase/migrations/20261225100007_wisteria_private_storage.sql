-- ============================================================================
-- Project Wisteria — Migration 0007: Private Storage Buckets & Path Policies
-- Target: Supabase PostgreSQL 17 (ref: xcyezpnlnrixqtqjqfvb)
-- Status: PROPOSED — DO NOT APPLY WITHOUT EXPLICIT APPROVAL
-- Design:
--   - All 4 buckets are STRICTLY PRIVATE (`public = false`).
--   - Immutable content-addressed object paths prevent accidental overwrites:
--       wisteria-medical-media:  <workspace_uuid>/patients/<patient_uuid>/examinations/<exam_uuid>/images/<image_uuid>/<sha256>.<ext>
--       wisteria-medical-docs:   <workspace_uuid>/patients/<patient_uuid>/documents/<doc_uuid>/<sha256>.<ext>
--       wisteria-reports:        <workspace_uuid>/patients/<patient_uuid>/examinations/<exam_uuid>/reports/<report_uuid>/<sha256>.pdf
--       wisteria-doctor-assets:  <workspace_uuid>/doctor/<doctor_uuid>/documents/<sha256>.pdf
--   - Only SELECT and INSERT policies are granted (NO UPDATE overwrite and NO
--     client DELETE) to preserve medical file immutability and audit integrity.
-- ============================================================================

INSERT INTO storage.buckets (
  id,
  name,
  public,
  file_size_limit,
  allowed_mime_types,
  versioning_status
) VALUES
  (
    'wisteria-medical-media',
    'wisteria-medical-media',
    false,
    26214400, -- 25 MiB
    ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/bmp'],
    'ENABLED'
  ),
  (
    'wisteria-medical-docs',
    'wisteria-medical-docs',
    false,
    52428800, -- 50 MiB
    ARRAY['application/pdf', 'image/jpeg', 'image/png'],
    'ENABLED'
  ),
  (
    'wisteria-reports',
    'wisteria-reports',
    false,
    26214400, -- 25 MiB
    ARRAY['application/pdf'],
    'ENABLED'
  ),
  (
    'wisteria-doctor-assets',
    'wisteria-doctor-assets',
    false,
    26214400, -- 25 MiB
    ARRAY['application/pdf'],
    'ENABLED'
  )
ON CONFLICT (id) DO NOTHING;

-- Helper: safely parse leading workspace UUID folder token without raising
-- cast exceptions on malformed object paths.
CREATE OR REPLACE FUNCTION wisteria_private.storage_object_workspace_id(p_name text)
RETURNS uuid
LANGUAGE plpgsql
IMMUTABLE
SET search_path = ''
AS $$
DECLARE
  v_first text;
BEGIN
  v_first := (storage.foldername(p_name))[1];
  IF v_first IS NULL OR v_first !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    RETURN NULL;
  END IF;
  RETURN v_first::uuid;
END;
$$;

REVOKE ALL ON FUNCTION wisteria_private.storage_object_workspace_id(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION wisteria_private.storage_object_workspace_id(text) TO authenticated, postgres, service_role;

-- ── SELECT policies (private read scoped strictly to workspace owner) ───────

CREATE POLICY wisteria_storage_select_owner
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
    AND (select wisteria_private.is_workspace_owner(wisteria_private.storage_object_workspace_id(name)))
  );

-- ── INSERT policies (immutable upload; strict path shapes; NO overwrite) ────

CREATE POLICY wisteria_media_insert_owner
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'wisteria-medical-media'
    AND (select wisteria_private.is_workspace_owner(wisteria_private.storage_object_workspace_id(name)))
    AND name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/patients/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/examinations/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/images/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{64}\.(jpg|jpeg|png|webp|bmp)$'
  );

CREATE POLICY wisteria_docs_insert_owner
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'wisteria-medical-docs'
    AND (select wisteria_private.is_workspace_owner(wisteria_private.storage_object_workspace_id(name)))
    AND name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/patients/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/documents/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{64}\.(pdf|jpg|jpeg|png)$'
  );

CREATE POLICY wisteria_reports_insert_owner
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'wisteria-reports'
    AND (select wisteria_private.is_workspace_owner(wisteria_private.storage_object_workspace_id(name)))
    AND name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/patients/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/examinations/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/reports/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{64}\.pdf$'
  );

CREATE POLICY wisteria_doctor_assets_insert_owner
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'wisteria-doctor-assets'
    AND (select wisteria_private.is_workspace_owner(wisteria_private.storage_object_workspace_id(name)))
    AND name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/doctor/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/documents/[0-9a-f]{64}\.pdf$'
  );
