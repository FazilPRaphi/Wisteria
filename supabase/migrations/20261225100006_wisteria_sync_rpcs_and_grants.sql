-- ============================================================================
-- Project Wisteria — Migration 0006: RLS Policies, Explicit Grants & Sync RPCs
-- Target: Supabase PostgreSQL 17 (ref: xcyezpnlnrixqtqjqfvb)
-- Status: PROPOSED — DO NOT APPLY WITHOUT EXPLICIT APPROVAL
-- Security Model:
--   - Automatic API grants for new tables are disabled in this project.
--   - `anon` and `PUBLIC` get ZERO privileges on all tables and RPCs.
--   - `authenticated` gets `SELECT` ONLY on readable tables (enforced by RLS).
--   - `authenticated` gets ZERO direct INSERT/UPDATE/DELETE/TRUNCATE privileges
--     on clinical, tenancy, or sync tables; ALL writes execute through typed,
--     non-dynamic-SQL transactional RPCs enforcing workspace ownership,
--     idempotency, CAS versions, change-log ordering, and exam immutability.
-- ============================================================================

-- ── 1. Explicit Table Grants ────────────────────────────────────────────────

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC, anon, authenticated;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC, anon, authenticated;

GRANT SELECT ON
  public.workspaces,
  public.workspace_members,
  public.workspace_devices,
  public.medical_models,
  public.model_versions,
  public.doctor_profiles,
  public.patients,
  public.previous_medical_informations,
  public.previous_medications,
  public.previous_test_results,
  public.medical_documents,
  public.examinations,
  public.examination_amendments,
  public.medical_images,
  public.model_runs,
  public.model_run_results,
  public.model_findings,
  public.ai_analyses,
  public.evidence,
  public.doctor_reviews,
  public.final_reports,
  public.sync_change_log,
  public.examination_finalization_conflicts
TO authenticated;

-- Note: public.sync_mutations stays completely inaccessible to clients.

-- ── 2. Row Level Security Policies (SELECT only; zero direct writes) ────────

-- Reference model catalog (read-only for authenticated users)
CREATE POLICY medical_models_select_auth
  ON public.medical_models FOR SELECT TO authenticated
  USING (true);

CREATE POLICY model_versions_select_auth
  ON public.model_versions FOR SELECT TO authenticated
  USING (true);

-- Tenancy tables (MVP: owner-only access via (select auth.uid()))
CREATE POLICY workspaces_select_owner
  ON public.workspaces FOR SELECT TO authenticated
  USING (owner_user_id = (select auth.uid()));

CREATE POLICY workspace_members_select_owner
  ON public.workspace_members FOR SELECT TO authenticated
  USING (
    user_id = (select auth.uid())
    OR wisteria_private.is_workspace_owner(workspace_id)
  );

CREATE POLICY workspace_devices_select_owner
  ON public.workspace_devices FOR SELECT TO authenticated
  USING (
    user_id = (select auth.uid())
    AND wisteria_private.is_workspace_owner(workspace_id)
  );

-- Clinical & sync read policies (owner-only in MVP)
DO $$
DECLARE
  v_table text;
BEGIN
  FOREACH v_table IN ARRAY ARRAY[
    'doctor_profiles',
    'patients',
    'previous_medical_informations',
    'previous_medications',
    'previous_test_results',
    'medical_documents',
    'examinations',
    'examination_amendments',
    'medical_images',
    'model_runs',
    'model_run_results',
    'model_findings',
    'ai_analyses',
    'evidence',
    'doctor_reviews',
    'final_reports',
    'sync_change_log',
    'examination_finalization_conflicts'
  ]
  LOOP
    EXECUTE format(
      'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING ((select wisteria_private.is_workspace_owner(workspace_id)))',
      v_table || '_select_owner',
      v_table
    );
  END LOOP;
END;
$$;

-- ── 3. Tenancy & Device RPCs ────────────────────────────────────────────────

-- Transactional, idempotent workspace creation. Ownership derives strictly
-- from auth.uid(); clients cannot assign arbitrary owner IDs or elevated roles.
CREATE OR REPLACE FUNCTION public.create_workspace(
  p_workspace_id uuid,
  p_name text,
  p_device_id uuid DEFAULT NULL,
  p_device_name text DEFAULT NULL,
  p_platform text DEFAULT 'windows',
  p_app_version text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_existing public.workspaces%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required.' USING ERRCODE = '42501';
  END IF;

  IF p_workspace_id IS NULL OR char_length(trim(COALESCE(p_name, ''))) = 0 THEN
    RAISE EXCEPTION 'Valid workspace_id and name are required.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_existing
  FROM public.workspaces
  WHERE id = p_workspace_id;

  IF FOUND THEN
    IF v_existing.owner_user_id <> v_uid THEN
      RAISE EXCEPTION 'Workspace ID is already owned by another account.' USING ERRCODE = '42501';
    END IF;
    RETURN pg_catalog.jsonb_build_object(
      'status', 'EXISTS',
      'workspace_id', v_existing.id,
      'sync_revision', v_existing.sync_revision,
      'name', v_existing.name
    );
  END IF;

  INSERT INTO public.workspaces (id, owner_user_id, name, mode, sync_revision)
  VALUES (p_workspace_id, v_uid, trim(p_name), 'SINGLE_DOCTOR', 0);

  INSERT INTO public.workspace_members (workspace_id, user_id, role, status, invited_by_user_id)
  VALUES (p_workspace_id, v_uid, 'owner', 'active', v_uid);

  IF p_device_id IS NOT NULL AND char_length(trim(COALESCE(p_device_name, ''))) > 0 THEN
    INSERT INTO public.workspace_devices (
      id, workspace_id, user_id, device_name, platform, app_version, status
    ) VALUES (
      p_device_id, p_workspace_id, v_uid, trim(p_device_name), p_platform, p_app_version, 'active'
    )
    ON CONFLICT (id) DO NOTHING;
  END IF;

  RETURN pg_catalog.jsonb_build_object(
    'status', 'CREATED',
    'workspace_id', p_workspace_id,
    'sync_revision', 0,
    'name', trim(p_name)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.register_workspace_device(
  p_workspace_id uuid,
  p_device_id uuid,
  p_device_name text,
  p_platform text DEFAULT 'windows',
  p_app_version text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_existing public.workspace_devices%ROWTYPE;
BEGIN
  IF v_uid IS NULL OR NOT wisteria_private.is_workspace_owner(p_workspace_id) THEN
    RAISE EXCEPTION 'Not authorized for workspace %.', p_workspace_id USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_existing FROM public.workspace_devices WHERE id = p_device_id;
  IF FOUND THEN
    IF v_existing.workspace_id <> p_workspace_id OR v_existing.user_id <> v_uid THEN
      RAISE EXCEPTION 'Device ID is already bound to another workspace or user.' USING ERRCODE = '42501';
    END IF;
    UPDATE public.workspace_devices
    SET device_name = trim(p_device_name),
        platform = p_platform,
        app_version = p_app_version,
        last_seen_at = pg_catalog.now(),
        updated_at = pg_catalog.now()
    WHERE id = p_device_id;
  ELSE
    INSERT INTO public.workspace_devices (
      id, workspace_id, user_id, device_name, platform, app_version, status
    ) VALUES (
      p_device_id, p_workspace_id, v_uid, trim(p_device_name), p_platform, p_app_version, 'active'
    );
  END IF;

  RETURN pg_catalog.jsonb_build_object(
    'status', 'REGISTERED',
    'workspace_id', p_workspace_id,
    'device_id', p_device_id
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.list_my_workspaces()
RETURNS TABLE (
  workspace_id uuid,
  name text,
  mode text,
  sync_revision bigint,
  created_at timestamptz,
  updated_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT w.id, w.name, w.mode, w.sync_revision, w.created_at, w.updated_at
  FROM public.workspaces w
  WHERE w.owner_user_id = (select auth.uid())
    AND w.archived_at IS NULL
  ORDER BY w.created_at ASC;
$$;

-- ── 4. Incremental Change Log Pull RPC ──────────────────────────────────────

CREATE OR REPLACE FUNCTION public.fetch_workspace_changes(
  p_workspace_id uuid,
  p_after_revision bigint DEFAULT 0,
  p_after_seq integer DEFAULT 0,
  p_limit integer DEFAULT 200
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_limit integer := LEAST(GREATEST(COALESCE(p_limit, 200), 1), 500);
  v_ws_rev bigint;
  v_rows jsonb;
  v_count integer;
  v_last_rev bigint := COALESCE(p_after_revision, 0);
  v_last_seq integer := COALESCE(p_after_seq, 0);
  v_has_more boolean := false;
BEGIN
  IF auth.uid() IS NULL OR NOT wisteria_private.is_workspace_owner(p_workspace_id) THEN
    RAISE EXCEPTION 'Not authorized for workspace %.', p_workspace_id USING ERRCODE = '42501';
  END IF;

  SELECT sync_revision INTO v_ws_rev
  FROM public.workspaces
  WHERE id = p_workspace_id;

  WITH page AS (
    SELECT
      c.revision,
      c.seq_in_revision,
      c.entity_type,
      c.entity_id,
      c.operation,
      c.server_version,
      c.payload,
      c.actor_user_id,
      c.actor_device_id,
      c.occurred_at
    FROM public.sync_change_log c
    WHERE c.workspace_id = p_workspace_id
      AND (c.revision, c.seq_in_revision) > (COALESCE(p_after_revision, 0), COALESCE(p_after_seq, 0))
    ORDER BY c.revision ASC, c.seq_in_revision ASC
    LIMIT v_limit + 1
  ),
  trimmed AS (
    SELECT * FROM page
    ORDER BY revision ASC, seq_in_revision ASC
    LIMIT v_limit
  )
  SELECT
    COALESCE(pg_catalog.jsonb_agg(pg_catalog.to_jsonb(t) ORDER BY t.revision ASC, t.seq_in_revision ASC), '[]'::jsonb),
    COUNT(*)::integer,
    (SELECT COUNT(*) > v_limit FROM page)
  INTO v_rows, v_count, v_has_more
  FROM trimmed t;

  IF v_count > 0 THEN
    v_last_rev := (v_rows -> (v_count - 1) ->> 'revision')::bigint;
    v_last_seq := (v_rows -> (v_count - 1) ->> 'seq_in_revision')::integer;
  END IF;

  RETURN pg_catalog.jsonb_build_object(
    'workspace_id', p_workspace_id,
    'workspace_revision', COALESCE(v_ws_rev, 0),
    'changes', v_rows,
    'count', v_count,
    'has_more', v_has_more,
    'next_revision', v_last_rev,
    'next_seq', v_last_seq
  );
END;
$$;

-- ── 5. Idempotent Sync Create RPC (typed CASE dispatch; zero dynamic SQL) ──

CREATE OR REPLACE FUNCTION public.sync_create_record(
  p_workspace_id uuid,
  p_device_id uuid,
  p_mutation_id uuid,
  p_entity_type text,
  p_record jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_prev jsonb;
  v_rev bigint;
  v_id uuid := (p_record ->> 'id')::uuid;
  v_result jsonb;
  v_stored jsonb;
BEGIN
  IF v_uid IS NULL OR NOT wisteria_private.is_workspace_owner(p_workspace_id) THEN
    RAISE EXCEPTION 'Not authorized for workspace %.', p_workspace_id USING ERRCODE = '42501';
  END IF;

  IF p_device_id IS NOT NULL AND NOT wisteria_private.is_active_device(p_workspace_id, p_device_id) THEN
    RAISE EXCEPTION 'Device % is not registered/active for workspace.', p_device_id USING ERRCODE = '42501';
  END IF;

  IF p_mutation_id IS NULL OR v_id IS NULL THEN
    RAISE EXCEPTION 'mutation_id and record.id are required.' USING ERRCODE = '22023';
  END IF;

  -- Lock workspace row FIRST so idempotency checks & revision ordering are atomic.
  SELECT result_json INTO v_prev
  FROM public.sync_mutations
  WHERE workspace_id = p_workspace_id
    AND mutation_id = p_mutation_id;
  IF FOUND THEN
    RETURN v_prev || pg_catalog.jsonb_build_object('replayed', true);
  END IF;

  v_rev := wisteria_private.next_workspace_revision(p_workspace_id);

  -- Re-check idempotency after acquiring workspace write lock.
  SELECT result_json INTO v_prev
  FROM public.sync_mutations
  WHERE workspace_id = p_workspace_id
    AND mutation_id = p_mutation_id;
  IF FOUND THEN
    RETURN v_prev || pg_catalog.jsonb_build_object('replayed', true);
  END IF;

  CASE p_entity_type
    WHEN 'doctor_profile' THEN
      INSERT INTO public.doctor_profiles (
        id, workspace_id, doctor_name, specialization, clinic_name, clinic_address,
        clinic_phone_number, email, signature, document_file_name,
        document_relative_path, document_storage_path, document_checksum, document_byte_count,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        v_id, p_workspace_id, p_record ->> 'doctor_name', p_record ->> 'specialization',
        p_record ->> 'clinic_name', p_record ->> 'clinic_address',
        p_record ->> 'clinic_phone_number', p_record ->> 'email', p_record ->> 'signature',
        p_record ->> 'document_file_name', p_record ->> 'document_relative_path',
        p_record ->> 'document_storage_path', p_record ->> 'document_checksum',
        NULLIF(p_record ->> 'document_byte_count', '')::bigint,
        1, v_rev, COALESCE((p_record ->> 'created_at')::timestamptz, pg_catalog.now()),
        pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(doctor_profiles.*) INTO v_stored;

    WHEN 'patient' THEN
      INSERT INTO public.patients (
        id, workspace_id, name, phone_number, age, date_of_birth, blood_group,
        gender, other_contact, address,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        v_id, p_workspace_id, p_record ->> 'name', p_record ->> 'phone_number',
        NULLIF(p_record ->> 'age', '')::integer, NULLIF(p_record ->> 'date_of_birth', '')::timestamptz,
        p_record ->> 'blood_group', p_record ->> 'gender', p_record ->> 'other_contact',
        p_record ->> 'address',
        1, v_rev, COALESCE((p_record ->> 'created_at')::timestamptz, pg_catalog.now()),
        pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(patients.*) INTO v_stored;

    WHEN 'previous_medical_information' THEN
      INSERT INTO public.previous_medical_informations (
        id, workspace_id, patient_id, title, description, source, date_or_period,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        v_id, p_workspace_id, (p_record ->> 'patient_id')::uuid, p_record ->> 'title',
        p_record ->> 'description', p_record ->> 'source',
        NULLIF(p_record ->> 'date_or_period', '')::timestamptz,
        1, v_rev, COALESCE((p_record ->> 'created_at')::timestamptz, pg_catalog.now()),
        pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(previous_medical_informations.*) INTO v_stored;

    WHEN 'previous_medication' THEN
      INSERT INTO public.previous_medications (
        id, workspace_id, patient_id, medicine_name, dosage, duration,
        reason_or_condition, source, date_or_period,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        v_id, p_workspace_id, (p_record ->> 'patient_id')::uuid, p_record ->> 'medicine_name',
        p_record ->> 'dosage', p_record ->> 'duration', p_record ->> 'reason_or_condition',
        p_record ->> 'source', NULLIF(p_record ->> 'date_or_period', '')::timestamptz,
        1, v_rev, COALESCE((p_record ->> 'created_at')::timestamptz, pg_catalog.now()),
        pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(previous_medications.*) INTO v_stored;

    WHEN 'previous_test_result' THEN
      INSERT INTO public.previous_test_results (
        id, workspace_id, patient_id, test_name, category, date_taken,
        hospital_or_clinic, summary, key_findings,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        v_id, p_workspace_id, (p_record ->> 'patient_id')::uuid, p_record ->> 'test_name',
        p_record ->> 'category', NULLIF(p_record ->> 'date_taken', '')::timestamptz,
        p_record ->> 'hospital_or_clinic', p_record ->> 'summary', p_record ->> 'key_findings',
        1, v_rev, COALESCE((p_record ->> 'created_at')::timestamptz, pg_catalog.now()),
        pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(previous_test_results.*) INTO v_stored;

    WHEN 'medical_document' THEN
      INSERT INTO public.medical_documents (
        id, workspace_id, patient_id, original_name, format, byte_count, checksum,
        imported_at, clinical_date, title, category, status, extraction_json,
        reviewed_json, notes, verified_at, relative_path, storage_object_path,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        v_id, p_workspace_id, (p_record ->> 'patient_id')::uuid, p_record ->> 'original_name',
        p_record ->> 'format', (p_record ->> 'byte_count')::bigint, p_record ->> 'checksum',
        (p_record ->> 'imported_at')::timestamptz, NULLIF(p_record ->> 'clinical_date', '')::timestamptz,
        p_record ->> 'title', p_record ->> 'category', p_record ->> 'status',
        p_record -> 'extraction_json', p_record -> 'reviewed_json', p_record ->> 'notes',
        NULLIF(p_record ->> 'verified_at', '')::timestamptz,
        p_record ->> 'relative_path', p_record ->> 'storage_object_path',
        1, v_rev, COALESCE((p_record ->> 'created_at')::timestamptz, pg_catalog.now()),
        pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(medical_documents.*) INTO v_stored;

    WHEN 'examination' THEN
      IF upper(COALESCE(p_record ->> 'status', 'DRAFT')) = 'COMPLETED' THEN
        RAISE EXCEPTION 'Completed examinations must be finalized via finalize_examination_bundle.'
          USING ERRCODE = '22023';
      END IF;
      INSERT INTO public.examinations (
        id, workspace_id, patient_id, examination_type, examination_date,
        doctor_notes, previous_data_range, status,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        v_id, p_workspace_id, (p_record ->> 'patient_id')::uuid,
        p_record ->> 'examination_type', (p_record ->> 'examination_date')::timestamptz,
        p_record ->> 'doctor_notes', p_record ->> 'previous_data_range',
        upper(COALESCE(p_record ->> 'status', 'DRAFT')),
        1, v_rev, COALESCE((p_record ->> 'created_at')::timestamptz, pg_catalog.now()),
        pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(examinations.*) INTO v_stored;

    WHEN 'examination_amendment' THEN
      INSERT INTO public.examination_amendments (
        id, workspace_id, examination_id, author_doctor_id, author_user_id,
        author_device_id, amendment_type, reason, content, authored_at,
        server_version, server_revision, created_at, updated_at
      ) VALUES (
        v_id, p_workspace_id, (p_record ->> 'examination_id')::uuid,
        NULLIF(p_record ->> 'author_doctor_id', '')::uuid, v_uid, p_device_id,
        p_record ->> 'amendment_type', p_record ->> 'reason', p_record ->> 'content',
        COALESCE((p_record ->> 'authored_at')::timestamptz, pg_catalog.now()),
        1, v_rev, COALESCE((p_record ->> 'created_at')::timestamptz, pg_catalog.now()),
        pg_catalog.now()
      ) RETURNING pg_catalog.to_jsonb(examination_amendments.*) INTO v_stored;

    WHEN 'medical_image' THEN
      INSERT INTO public.medical_images (
        id, workspace_id, examination_id, original_file_name, file_format,
        modality, clinical_date, relative_path, checksum, byte_count, storage_object_path,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        v_id, p_workspace_id, (p_record ->> 'examination_id')::uuid,
        p_record ->> 'original_file_name', p_record ->> 'file_format',
        p_record ->> 'modality', (p_record ->> 'clinical_date')::timestamptz,
        p_record ->> 'relative_path', p_record ->> 'checksum',
        NULLIF(p_record ->> 'byte_count', '')::bigint, p_record ->> 'storage_object_path',
        1, v_rev, COALESCE((p_record ->> 'created_at')::timestamptz, pg_catalog.now()),
        pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(medical_images.*) INTO v_stored;

    WHEN 'model_run' THEN
      INSERT INTO public.model_runs (
        id, workspace_id, examination_id, model_id, model_version_id,
        input_image_id, input_image_date, execution_timestamp,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        v_id, p_workspace_id, (p_record ->> 'examination_id')::uuid,
        p_record ->> 'model_id', p_record ->> 'model_version_id',
        (p_record ->> 'input_image_id')::uuid,
        (p_record ->> 'input_image_date')::timestamptz,
        (p_record ->> 'execution_timestamp')::timestamptz,
        1, v_rev, COALESCE((p_record ->> 'created_at')::timestamptz, pg_catalog.now()),
        pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(model_runs.*) INTO v_stored;

    WHEN 'model_run_result' THEN
      INSERT INTO public.model_run_results (
        id, workspace_id, model_run_id, status, confidence, uncertainty, raw_model_output,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        v_id, p_workspace_id, (p_record ->> 'model_run_id')::uuid,
        p_record ->> 'status', p_record ->> 'confidence', p_record ->> 'uncertainty',
        p_record -> 'raw_model_output',
        1, v_rev, COALESCE((p_record ->> 'created_at')::timestamptz, pg_catalog.now()),
        pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(model_run_results.*) INTO v_stored;

    WHEN 'model_finding' THEN
      INSERT INTO public.model_findings (
        id, workspace_id, model_run_result_id, label, value, confidence,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        v_id, p_workspace_id, (p_record ->> 'model_run_result_id')::uuid,
        p_record ->> 'label', p_record ->> 'value', p_record ->> 'confidence',
        1, v_rev, COALESCE((p_record ->> 'created_at')::timestamptz, pg_catalog.now()),
        pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(model_findings.*) INTO v_stored;

    WHEN 'ai_analysis' THEN
      INSERT INTO public.ai_analyses (
        id, workspace_id, examination_id, generated_at, ollama_model,
        context_window, summary, uncertainty, status,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        v_id, p_workspace_id, (p_record ->> 'examination_id')::uuid,
        (p_record ->> 'generated_at')::timestamptz, p_record ->> 'ollama_model',
        p_record ->> 'context_window', p_record ->> 'summary',
        p_record ->> 'uncertainty', p_record ->> 'status',
        1, v_rev, COALESCE((p_record ->> 'created_at')::timestamptz, pg_catalog.now()),
        pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(ai_analyses.*) INTO v_stored;

    WHEN 'evidence' THEN
      INSERT INTO public.evidence (
        id, workspace_id, analysis_id, examination_id, source_type, source_id,
        source_date, content, relevance,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        v_id, p_workspace_id,
        NULLIF(p_record ->> 'analysis_id', '')::uuid,
        NULLIF(p_record ->> 'examination_id', '')::uuid,
        p_record ->> 'source_type', (p_record ->> 'source_id')::uuid,
        NULLIF(p_record ->> 'source_date', '')::timestamptz,
        COALESCE(p_record -> 'content', '{}'::jsonb), p_record ->> 'relevance',
        1, v_rev, COALESCE((p_record ->> 'created_at')::timestamptz, pg_catalog.now()),
        pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(evidence.*) INTO v_stored;

    WHEN 'doctor_review' THEN
      INSERT INTO public.doctor_reviews (
        id, workspace_id, examination_id, review_status, reviewed_at, finalized_analysis,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        v_id, p_workspace_id, (p_record ->> 'examination_id')::uuid,
        p_record ->> 'review_status', (p_record ->> 'reviewed_at')::timestamptz,
        COALESCE(p_record -> 'finalized_analysis', '{}'::jsonb),
        1, v_rev, COALESCE((p_record ->> 'created_at')::timestamptz, pg_catalog.now()),
        pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(doctor_reviews.*) INTO v_stored;

    WHEN 'final_report' THEN
      INSERT INTO public.final_reports (
        id, workspace_id, examination_id, generated_at, finalized_analysis,
        relative_path, checksum, byte_count, storage_object_path,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        v_id, p_workspace_id, (p_record ->> 'examination_id')::uuid,
        (p_record ->> 'generated_at')::timestamptz, p_record ->> 'finalized_analysis',
        p_record ->> 'relative_path', p_record ->> 'checksum',
        NULLIF(p_record ->> 'byte_count', '')::bigint, p_record ->> 'storage_object_path',
        1, v_rev, COALESCE((p_record ->> 'created_at')::timestamptz, pg_catalog.now()),
        pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(final_reports.*) INTO v_stored;

    ELSE
      RAISE EXCEPTION 'Unsupported entity_type: %', p_entity_type USING ERRCODE = '22023';
  END CASE;

  PERFORM wisteria_private.append_change_log(
    p_workspace_id, v_rev, 1, p_entity_type, v_id, 'CREATE', 1, v_stored, p_device_id
  );

  v_result := pg_catalog.jsonb_build_object(
    'status', 'CREATED',
    'entity_type', p_entity_type,
    'entity_id', v_id,
    'server_version', 1,
    'server_revision', v_rev,
    'record', v_stored,
    'replayed', false
  );

  INSERT INTO public.sync_mutations (
    workspace_id, mutation_id, actor_user_id, actor_device_id,
    entity_type, entity_id, operation, result_json
  ) VALUES (
    p_workspace_id, p_mutation_id, v_uid, p_device_id,
    p_entity_type, v_id, 'CREATE', v_result
  );

  RETURN v_result;
END;
$$;

-- ── 6. Atomic Compare-and-Set Update RPC ────────────────────────────────────

CREATE OR REPLACE FUNCTION public.sync_update_record(
  p_workspace_id uuid,
  p_device_id uuid,
  p_mutation_id uuid,
  p_entity_type text,
  p_entity_id uuid,
  p_expected_version integer,
  p_patch jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_prev jsonb;
  v_rev bigint;
  v_cur_ver integer;
  v_cur_json jsonb;
  v_stored jsonb;
  v_result jsonb;
BEGIN
  IF v_uid IS NULL OR NOT wisteria_private.is_workspace_owner(p_workspace_id) THEN
    RAISE EXCEPTION 'Not authorized for workspace %.', p_workspace_id USING ERRCODE = '42501';
  END IF;

  IF p_device_id IS NOT NULL AND NOT wisteria_private.is_active_device(p_workspace_id, p_device_id) THEN
    RAISE EXCEPTION 'Device % is not registered/active for workspace.', p_device_id USING ERRCODE = '42501';
  END IF;

  -- Lock workspace row FIRST so concurrent CAS checks serialize deterministically.
  v_rev := wisteria_private.next_workspace_revision(p_workspace_id);

  SELECT result_json INTO v_prev
  FROM public.sync_mutations
  WHERE workspace_id = p_workspace_id AND mutation_id = p_mutation_id;
  IF FOUND THEN
    RETURN v_prev || pg_catalog.jsonb_build_object('replayed', true);
  END IF;

  CASE p_entity_type
    WHEN 'doctor_profile' THEN
      SELECT server_version, pg_catalog.to_jsonb(t.*) INTO v_cur_ver, v_cur_json
      FROM public.doctor_profiles t
      WHERE t.workspace_id = p_workspace_id AND t.id = p_entity_id FOR UPDATE;
      IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object('status', 'NOT_FOUND', 'entity_type', p_entity_type, 'entity_id', p_entity_id);
      END IF;
      IF v_cur_ver <> p_expected_version THEN
        v_result := pg_catalog.jsonb_build_object('status', 'CONFLICT', 'entity_type', p_entity_type, 'entity_id', p_entity_id, 'expected_version', p_expected_version, 'server_version', v_cur_ver, 'server_record', v_cur_json);
      ELSE
        UPDATE public.doctor_profiles SET
          doctor_name = COALESCE(p_patch ->> 'doctor_name', doctor_name),
          specialization = CASE WHEN p_patch ? 'specialization' THEN p_patch ->> 'specialization' ELSE specialization END,
          clinic_name = CASE WHEN p_patch ? 'clinic_name' THEN p_patch ->> 'clinic_name' ELSE clinic_name END,
          clinic_address = CASE WHEN p_patch ? 'clinic_address' THEN p_patch ->> 'clinic_address' ELSE clinic_address END,
          clinic_phone_number = CASE WHEN p_patch ? 'clinic_phone_number' THEN p_patch ->> 'clinic_phone_number' ELSE clinic_phone_number END,
          email = CASE WHEN p_patch ? 'email' THEN p_patch ->> 'email' ELSE email END,
          signature = CASE WHEN p_patch ? 'signature' THEN p_patch ->> 'signature' ELSE signature END,
          document_file_name = CASE WHEN p_patch ? 'document_file_name' THEN p_patch ->> 'document_file_name' ELSE document_file_name END,
          document_relative_path = CASE WHEN p_patch ? 'document_relative_path' THEN p_patch ->> 'document_relative_path' ELSE document_relative_path END,
          document_storage_path = CASE WHEN p_patch ? 'document_storage_path' THEN p_patch ->> 'document_storage_path' ELSE document_storage_path END,
          document_checksum = CASE WHEN p_patch ? 'document_checksum' THEN p_patch ->> 'document_checksum' ELSE document_checksum END,
          document_byte_count = CASE WHEN p_patch ? 'document_byte_count' THEN NULLIF(p_patch ->> 'document_byte_count', '')::bigint ELSE document_byte_count END,
          server_version = v_cur_ver + 1,
          server_revision = v_rev,
          updated_at = pg_catalog.now(),
          updated_by_user_id = v_uid,
          updated_by_device_id = p_device_id
        WHERE workspace_id = p_workspace_id AND id = p_entity_id
        RETURNING pg_catalog.to_jsonb(doctor_profiles.*) INTO v_stored;
      END IF;

    WHEN 'patient' THEN
      SELECT server_version, pg_catalog.to_jsonb(t.*) INTO v_cur_ver, v_cur_json
      FROM public.patients t
      WHERE t.workspace_id = p_workspace_id AND t.id = p_entity_id FOR UPDATE;
      IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object('status', 'NOT_FOUND', 'entity_type', p_entity_type, 'entity_id', p_entity_id);
      END IF;
      IF v_cur_ver <> p_expected_version THEN
        v_result := pg_catalog.jsonb_build_object('status', 'CONFLICT', 'entity_type', p_entity_type, 'entity_id', p_entity_id, 'expected_version', p_expected_version, 'server_version', v_cur_ver, 'server_record', v_cur_json);
      ELSE
        UPDATE public.patients SET
          name = COALESCE(p_patch ->> 'name', name),
          phone_number = CASE WHEN p_patch ? 'phone_number' THEN p_patch ->> 'phone_number' ELSE phone_number END,
          age = CASE WHEN p_patch ? 'age' THEN NULLIF(p_patch ->> 'age', '')::integer ELSE age END,
          date_of_birth = CASE WHEN p_patch ? 'date_of_birth' THEN NULLIF(p_patch ->> 'date_of_birth', '')::timestamptz ELSE date_of_birth END,
          blood_group = CASE WHEN p_patch ? 'blood_group' THEN p_patch ->> 'blood_group' ELSE blood_group END,
          gender = CASE WHEN p_patch ? 'gender' THEN p_patch ->> 'gender' ELSE gender END,
          other_contact = CASE WHEN p_patch ? 'other_contact' THEN p_patch ->> 'other_contact' ELSE other_contact END,
          address = CASE WHEN p_patch ? 'address' THEN p_patch ->> 'address' ELSE address END,
          server_version = v_cur_ver + 1,
          server_revision = v_rev,
          updated_at = pg_catalog.now(),
          updated_by_user_id = v_uid,
          updated_by_device_id = p_device_id
        WHERE workspace_id = p_workspace_id AND id = p_entity_id
        RETURNING pg_catalog.to_jsonb(patients.*) INTO v_stored;
      END IF;

    WHEN 'previous_medical_information' THEN
      SELECT server_version, pg_catalog.to_jsonb(t.*) INTO v_cur_ver, v_cur_json
      FROM public.previous_medical_informations t
      WHERE t.workspace_id = p_workspace_id AND t.id = p_entity_id FOR UPDATE;
      IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object('status', 'NOT_FOUND', 'entity_type', p_entity_type, 'entity_id', p_entity_id);
      END IF;
      IF v_cur_ver <> p_expected_version THEN
        v_result := pg_catalog.jsonb_build_object('status', 'CONFLICT', 'entity_type', p_entity_type, 'entity_id', p_entity_id, 'expected_version', p_expected_version, 'server_version', v_cur_ver, 'server_record', v_cur_json);
      ELSE
        UPDATE public.previous_medical_informations SET
          title = COALESCE(p_patch ->> 'title', title),
          description = COALESCE(p_patch ->> 'description', description),
          source = CASE WHEN p_patch ? 'source' THEN p_patch ->> 'source' ELSE source END,
          date_or_period = CASE WHEN p_patch ? 'date_or_period' THEN NULLIF(p_patch ->> 'date_or_period', '')::timestamptz ELSE date_or_period END,
          server_version = v_cur_ver + 1,
          server_revision = v_rev,
          updated_at = pg_catalog.now(),
          updated_by_user_id = v_uid,
          updated_by_device_id = p_device_id
        WHERE workspace_id = p_workspace_id AND id = p_entity_id
        RETURNING pg_catalog.to_jsonb(previous_medical_informations.*) INTO v_stored;
      END IF;

    WHEN 'previous_medication' THEN
      SELECT server_version, pg_catalog.to_jsonb(t.*) INTO v_cur_ver, v_cur_json
      FROM public.previous_medications t
      WHERE t.workspace_id = p_workspace_id AND t.id = p_entity_id FOR UPDATE;
      IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object('status', 'NOT_FOUND', 'entity_type', p_entity_type, 'entity_id', p_entity_id);
      END IF;
      IF v_cur_ver <> p_expected_version THEN
        v_result := pg_catalog.jsonb_build_object('status', 'CONFLICT', 'entity_type', p_entity_type, 'entity_id', p_entity_id, 'expected_version', p_expected_version, 'server_version', v_cur_ver, 'server_record', v_cur_json);
      ELSE
        UPDATE public.previous_medications SET
          medicine_name = COALESCE(p_patch ->> 'medicine_name', medicine_name),
          dosage = CASE WHEN p_patch ? 'dosage' THEN p_patch ->> 'dosage' ELSE dosage END,
          duration = CASE WHEN p_patch ? 'duration' THEN p_patch ->> 'duration' ELSE duration END,
          reason_or_condition = CASE WHEN p_patch ? 'reason_or_condition' THEN p_patch ->> 'reason_or_condition' ELSE reason_or_condition END,
          source = CASE WHEN p_patch ? 'source' THEN p_patch ->> 'source' ELSE source END,
          date_or_period = CASE WHEN p_patch ? 'date_or_period' THEN NULLIF(p_patch ->> 'date_or_period', '')::timestamptz ELSE date_or_period END,
          server_version = v_cur_ver + 1,
          server_revision = v_rev,
          updated_at = pg_catalog.now(),
          updated_by_user_id = v_uid,
          updated_by_device_id = p_device_id
        WHERE workspace_id = p_workspace_id AND id = p_entity_id
        RETURNING pg_catalog.to_jsonb(previous_medications.*) INTO v_stored;
      END IF;

    WHEN 'previous_test_result' THEN
      SELECT server_version, pg_catalog.to_jsonb(t.*) INTO v_cur_ver, v_cur_json
      FROM public.previous_test_results t
      WHERE t.workspace_id = p_workspace_id AND t.id = p_entity_id FOR UPDATE;
      IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object('status', 'NOT_FOUND', 'entity_type', p_entity_type, 'entity_id', p_entity_id);
      END IF;
      IF v_cur_ver <> p_expected_version THEN
        v_result := pg_catalog.jsonb_build_object('status', 'CONFLICT', 'entity_type', p_entity_type, 'entity_id', p_entity_id, 'expected_version', p_expected_version, 'server_version', v_cur_ver, 'server_record', v_cur_json);
      ELSE
        UPDATE public.previous_test_results SET
          test_name = COALESCE(p_patch ->> 'test_name', test_name),
          category = CASE WHEN p_patch ? 'category' THEN p_patch ->> 'category' ELSE category END,
          date_taken = CASE WHEN p_patch ? 'date_taken' THEN NULLIF(p_patch ->> 'date_taken', '')::timestamptz ELSE date_taken END,
          hospital_or_clinic = CASE WHEN p_patch ? 'hospital_or_clinic' THEN p_patch ->> 'hospital_or_clinic' ELSE hospital_or_clinic END,
          summary = CASE WHEN p_patch ? 'summary' THEN p_patch ->> 'summary' ELSE summary END,
          key_findings = CASE WHEN p_patch ? 'key_findings' THEN p_patch ->> 'key_findings' ELSE key_findings END,
          server_version = v_cur_ver + 1,
          server_revision = v_rev,
          updated_at = pg_catalog.now(),
          updated_by_user_id = v_uid,
          updated_by_device_id = p_device_id
        WHERE workspace_id = p_workspace_id AND id = p_entity_id
        RETURNING pg_catalog.to_jsonb(previous_test_results.*) INTO v_stored;
      END IF;

    WHEN 'medical_document' THEN
      SELECT server_version, pg_catalog.to_jsonb(t.*) INTO v_cur_ver, v_cur_json
      FROM public.medical_documents t
      WHERE t.workspace_id = p_workspace_id AND t.id = p_entity_id FOR UPDATE;
      IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object('status', 'NOT_FOUND', 'entity_type', p_entity_type, 'entity_id', p_entity_id);
      END IF;
      IF v_cur_ver <> p_expected_version THEN
        v_result := pg_catalog.jsonb_build_object('status', 'CONFLICT', 'entity_type', p_entity_type, 'entity_id', p_entity_id, 'expected_version', p_expected_version, 'server_version', v_cur_ver, 'server_record', v_cur_json);
      ELSE
        UPDATE public.medical_documents SET
          title = COALESCE(p_patch ->> 'title', title),
          category = COALESCE(p_patch ->> 'category', category),
          status = COALESCE(p_patch ->> 'status', status),
          clinical_date = CASE WHEN p_patch ? 'clinical_date' THEN NULLIF(p_patch ->> 'clinical_date', '')::timestamptz ELSE clinical_date END,
          extraction_json = CASE WHEN p_patch ? 'extraction_json' THEN p_patch -> 'extraction_json' ELSE extraction_json END,
          reviewed_json = CASE WHEN p_patch ? 'reviewed_json' THEN p_patch -> 'reviewed_json' ELSE reviewed_json END,
          notes = CASE WHEN p_patch ? 'notes' THEN p_patch ->> 'notes' ELSE notes END,
          verified_at = CASE WHEN p_patch ? 'verified_at' THEN NULLIF(p_patch ->> 'verified_at', '')::timestamptz ELSE verified_at END,
          storage_object_path = CASE WHEN p_patch ? 'storage_object_path' THEN p_patch ->> 'storage_object_path' ELSE storage_object_path END,
          server_version = v_cur_ver + 1,
          server_revision = v_rev,
          updated_at = pg_catalog.now(),
          updated_by_user_id = v_uid,
          updated_by_device_id = p_device_id
        WHERE workspace_id = p_workspace_id AND id = p_entity_id
        RETURNING pg_catalog.to_jsonb(medical_documents.*) INTO v_stored;
      END IF;

    WHEN 'examination' THEN
      SELECT server_version, pg_catalog.to_jsonb(t.*) INTO v_cur_ver, v_cur_json
      FROM public.examinations t
      WHERE t.workspace_id = p_workspace_id AND t.id = p_entity_id FOR UPDATE;
      IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object('status', 'NOT_FOUND', 'entity_type', p_entity_type, 'entity_id', p_entity_id);
      END IF;
      IF upper(v_cur_json ->> 'status') = 'COMPLETED' THEN
        RETURN pg_catalog.jsonb_build_object(
          'status', 'REJECTED_IMMUTABLE',
          'entity_type', p_entity_type,
          'entity_id', p_entity_id,
          'server_version', v_cur_ver,
          'server_record', v_cur_json
        );
      END IF;
      IF upper(COALESCE(p_patch ->> 'status', '')) = 'COMPLETED' THEN
        RAISE EXCEPTION 'Completed examinations must be finalized via finalize_examination_bundle.'
          USING ERRCODE = '22023';
      END IF;
      IF v_cur_ver <> p_expected_version THEN
        v_result := pg_catalog.jsonb_build_object('status', 'CONFLICT', 'entity_type', p_entity_type, 'entity_id', p_entity_id, 'expected_version', p_expected_version, 'server_version', v_cur_ver, 'server_record', v_cur_json);
      ELSE
        UPDATE public.examinations SET
          doctor_notes = CASE WHEN p_patch ? 'doctor_notes' THEN p_patch ->> 'doctor_notes' ELSE doctor_notes END,
          previous_data_range = COALESCE(p_patch ->> 'previous_data_range', previous_data_range),
          status = COALESCE(upper(p_patch ->> 'status'), status),
          server_version = v_cur_ver + 1,
          server_revision = v_rev,
          updated_at = pg_catalog.now(),
          updated_by_user_id = v_uid,
          updated_by_device_id = p_device_id
        WHERE workspace_id = p_workspace_id AND id = p_entity_id
        RETURNING pg_catalog.to_jsonb(examinations.*) INTO v_stored;
      END IF;

    ELSE
      RETURN pg_catalog.jsonb_build_object(
        'status', 'REJECTED_IMMUTABLE',
        'entity_type', p_entity_type,
        'entity_id', p_entity_id,
        'message', 'Entity type does not permit in-place updates.'
      );
  END CASE;

  IF v_result IS NULL THEN
    PERFORM wisteria_private.append_change_log(
      p_workspace_id, v_rev, 1, p_entity_type, p_entity_id, 'UPDATE', v_cur_ver + 1, v_stored, p_device_id
    );
    v_result := pg_catalog.jsonb_build_object(
      'status', 'UPDATED',
      'entity_type', p_entity_type,
      'entity_id', p_entity_id,
      'server_version', v_cur_ver + 1,
      'server_revision', v_rev,
      'record', v_stored,
      'replayed', false
    );
  END IF;

  INSERT INTO public.sync_mutations (
    workspace_id, mutation_id, actor_user_id, actor_device_id,
    entity_type, entity_id, operation, result_json
  ) VALUES (
    p_workspace_id, p_mutation_id, v_uid, p_device_id,
    p_entity_type, p_entity_id, 'UPDATE', v_result
  );

  RETURN v_result;
END;
$$;

-- ── 7. Archive / Restore / Permitted Tombstone Delete RPC ───────────────────

CREATE OR REPLACE FUNCTION public.sync_archive_or_delete_record(
  p_workspace_id uuid,
  p_device_id uuid,
  p_mutation_id uuid,
  p_entity_type text,
  p_entity_id uuid,
  p_expected_version integer,
  p_action text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_action text := upper(COALESCE(p_action, ''));
  v_prev jsonb;
  v_rev bigint;
  v_cur_ver integer;
  v_cur_json jsonb;
  v_stored jsonb;
  v_result jsonb;
BEGIN
  IF v_uid IS NULL OR NOT wisteria_private.is_workspace_owner(p_workspace_id) THEN
    RAISE EXCEPTION 'Not authorized for workspace %.', p_workspace_id USING ERRCODE = '42501';
  END IF;
  IF p_device_id IS NOT NULL AND NOT wisteria_private.is_active_device(p_workspace_id, p_device_id) THEN
    RAISE EXCEPTION 'Device % is not registered/active for workspace.', p_device_id USING ERRCODE = '42501';
  END IF;
  IF v_action NOT IN ('ARCHIVE', 'RESTORE', 'DELETE') THEN
    RAISE EXCEPTION 'Invalid action: %', p_action USING ERRCODE = '22023';
  END IF;

  v_rev := wisteria_private.next_workspace_revision(p_workspace_id);

  SELECT result_json INTO v_prev
  FROM public.sync_mutations
  WHERE workspace_id = p_workspace_id AND mutation_id = p_mutation_id;
  IF FOUND THEN
    RETURN v_prev || pg_catalog.jsonb_build_object('replayed', true);
  END IF;

  IF p_entity_type = 'patient' THEN
    SELECT server_version, pg_catalog.to_jsonb(t.*) INTO v_cur_ver, v_cur_json
    FROM public.patients t
    WHERE t.workspace_id = p_workspace_id AND t.id = p_entity_id FOR UPDATE;
    IF NOT FOUND THEN
      RETURN pg_catalog.jsonb_build_object('status', 'NOT_FOUND', 'entity_type', p_entity_type, 'entity_id', p_entity_id);
    END IF;
    IF v_cur_ver <> p_expected_version THEN
      v_result := pg_catalog.jsonb_build_object('status', 'CONFLICT', 'entity_type', p_entity_type, 'entity_id', p_entity_id, 'expected_version', p_expected_version, 'server_version', v_cur_ver, 'server_record', v_cur_json);
    ELSIF v_action = 'DELETE' AND EXISTS (
      SELECT 1 FROM public.examinations e
      WHERE e.workspace_id = p_workspace_id AND e.patient_id = p_entity_id AND upper(e.status) = 'COMPLETED'
    ) THEN
      v_result := pg_catalog.jsonb_build_object('status', 'REJECTED_IMMUTABLE', 'message', 'Patient has COMPLETED examinations. Use ARCHIVE instead.');
    ELSE
      UPDATE public.patients SET
        archived_at = CASE WHEN v_action = 'ARCHIVE' THEN pg_catalog.now() WHEN v_action = 'RESTORE' THEN NULL ELSE archived_at END,
        deleted_at = CASE WHEN v_action = 'DELETE' THEN pg_catalog.now() ELSE deleted_at END,
        server_version = v_cur_ver + 1,
        server_revision = v_rev,
        updated_at = pg_catalog.now(),
        updated_by_user_id = v_uid,
        updated_by_device_id = p_device_id
      WHERE workspace_id = p_workspace_id AND id = p_entity_id
      RETURNING pg_catalog.to_jsonb(patients.*) INTO v_stored;
    END IF;
  ELSIF p_entity_type = 'medical_document' THEN
    SELECT server_version, pg_catalog.to_jsonb(t.*) INTO v_cur_ver, v_cur_json
    FROM public.medical_documents t
    WHERE t.workspace_id = p_workspace_id AND t.id = p_entity_id FOR UPDATE;
    IF NOT FOUND THEN
      RETURN pg_catalog.jsonb_build_object('status', 'NOT_FOUND');
    END IF;
    IF v_cur_ver <> p_expected_version THEN
      v_result := pg_catalog.jsonb_build_object('status', 'CONFLICT', 'server_version', v_cur_ver, 'server_record', v_cur_json);
    ELSIF v_action = 'DELETE' AND EXISTS (
      SELECT 1 FROM public.evidence ev
      WHERE ev.workspace_id = p_workspace_id AND ev.source_id = p_entity_id
    ) THEN
      v_result := pg_catalog.jsonb_build_object('status', 'REJECTED_IMMUTABLE', 'message', 'Document is cited by examination evidence.');
    ELSE
      UPDATE public.medical_documents SET
        archived_at = CASE WHEN v_action = 'ARCHIVE' THEN pg_catalog.now() WHEN v_action = 'RESTORE' THEN NULL ELSE archived_at END,
        deleted_at = CASE WHEN v_action = 'DELETE' THEN pg_catalog.now() ELSE deleted_at END,
        server_version = v_cur_ver + 1,
        server_revision = v_rev,
        updated_at = pg_catalog.now(),
        updated_by_user_id = v_uid,
        updated_by_device_id = p_device_id
      WHERE workspace_id = p_workspace_id AND id = p_entity_id
      RETURNING pg_catalog.to_jsonb(medical_documents.*) INTO v_stored;
    END IF;
  ELSE
    v_result := pg_catalog.jsonb_build_object(
      'status', 'REJECTED_IMMUTABLE',
      'entity_type', p_entity_type,
      'message', 'Archive/delete action is not permitted for this entity type.'
    );
  END IF;

  IF v_result IS NULL THEN
    PERFORM wisteria_private.append_change_log(
      p_workspace_id, v_rev, 1, p_entity_type, p_entity_id, v_action, v_cur_ver + 1, v_stored, p_device_id
    );
    v_result := pg_catalog.jsonb_build_object(
      'status', v_action || 'D',
      'entity_type', p_entity_type,
      'entity_id', p_entity_id,
      'server_version', v_cur_ver + 1,
      'server_revision', v_rev,
      'record', v_stored,
      'replayed', false
    );
  END IF;

  INSERT INTO public.sync_mutations (
    workspace_id, mutation_id, actor_user_id, actor_device_id,
    entity_type, entity_id, operation, result_json
  ) VALUES (
    p_workspace_id, p_mutation_id, v_uid, p_device_id,
    p_entity_type, p_entity_id, v_action, v_result
  );

  RETURN v_result;
END;
$$;

-- ── 8. Atomic Examination Finalization Bundle RPC ───────────────────────────

-- Finalizes an examination and attaches its review/report inside ONE atomic
-- transaction and ONE workspace revision (incrementing seq_in_revision).
-- If another device already finalized the examination offline, BOTH finalized
-- snapshots are preserved in examination_finalization_conflicts for explicit
-- clinical review — the existing completed examination is NEVER overwritten.
CREATE OR REPLACE FUNCTION public.finalize_examination_bundle(
  p_workspace_id uuid,
  p_device_id uuid,
  p_mutation_id uuid,
  p_examination_id uuid,
  p_expected_exam_version integer,
  p_final_notes text DEFAULT NULL,
  p_doctor_review jsonb DEFAULT NULL,
  p_final_report jsonb DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_prev jsonb;
  v_rev bigint;
  v_seq integer := 0;
  v_exam public.examinations%ROWTYPE;
  v_stored_exam jsonb;
  v_stored_review jsonb;
  v_stored_report jsonb;
  v_conflict_id uuid;
  v_result jsonb;
BEGIN
  IF v_uid IS NULL OR NOT wisteria_private.is_workspace_owner(p_workspace_id) THEN
    RAISE EXCEPTION 'Not authorized for workspace %.', p_workspace_id USING ERRCODE = '42501';
  END IF;
  IF p_device_id IS NOT NULL AND NOT wisteria_private.is_active_device(p_workspace_id, p_device_id) THEN
    RAISE EXCEPTION 'Device % is not registered/active for workspace.', p_device_id USING ERRCODE = '42501';
  END IF;

  v_rev := wisteria_private.next_workspace_revision(p_workspace_id);

  SELECT result_json INTO v_prev
  FROM public.sync_mutations
  WHERE workspace_id = p_workspace_id AND mutation_id = p_mutation_id;
  IF FOUND THEN
    RETURN v_prev || pg_catalog.jsonb_build_object('replayed', true);
  END IF;

  SELECT * INTO v_exam
  FROM public.examinations
  WHERE workspace_id = p_workspace_id AND id = p_examination_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RETURN pg_catalog.jsonb_build_object('status', 'NOT_FOUND', 'examination_id', p_examination_id);
  END IF;

  -- Preserve both devices' data when two devices finalize concurrently.
  IF upper(v_exam.status) = 'COMPLETED' THEN
    INSERT INTO public.examination_finalization_conflicts (
      workspace_id, examination_id, winning_revision, winning_snapshot,
      conflicting_user_id, conflicting_device_id, conflicting_mutation_id,
      conflicting_payload, status
    ) VALUES (
      p_workspace_id, p_examination_id, v_exam.server_revision, pg_catalog.to_jsonb(v_exam),
      v_uid, p_device_id, p_mutation_id,
      pg_catalog.jsonb_build_object(
        'expected_exam_version', p_expected_exam_version,
        'final_notes', p_final_notes,
        'doctor_review', p_doctor_review,
        'final_report', p_final_report
      ),
      'OPEN'
    )
    RETURNING id INTO v_conflict_id;

    v_result := pg_catalog.jsonb_build_object(
      'status', 'FINALIZATION_CONFLICT',
      'conflict_id', v_conflict_id,
      'examination_id', p_examination_id,
      'winning_version', v_exam.server_version,
      'winning_record', pg_catalog.to_jsonb(v_exam),
      'replayed', false
    );
  ELSIF v_exam.server_version <> p_expected_exam_version THEN
    v_result := pg_catalog.jsonb_build_object(
      'status', 'CONFLICT',
      'examination_id', p_examination_id,
      'expected_version', p_expected_exam_version,
      'server_version', v_exam.server_version,
      'server_record', pg_catalog.to_jsonb(v_exam),
      'replayed', false
    );
  ELSE
    IF p_doctor_review IS NOT NULL THEN
      INSERT INTO public.doctor_reviews (
        id, workspace_id, examination_id, review_status, reviewed_at, finalized_analysis,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        (p_doctor_review ->> 'id')::uuid, p_workspace_id, p_examination_id,
        p_doctor_review ->> 'review_status',
        COALESCE((p_doctor_review ->> 'reviewed_at')::timestamptz, pg_catalog.now()),
        COALESCE(p_doctor_review -> 'finalized_analysis', '{}'::jsonb),
        1, v_rev, pg_catalog.now(), pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(doctor_reviews.*) INTO v_stored_review;
      v_seq := v_seq + 1;
      PERFORM wisteria_private.append_change_log(
        p_workspace_id, v_rev, v_seq, 'doctor_review', (p_doctor_review ->> 'id')::uuid, 'CREATE', 1, v_stored_review, p_device_id
      );
    END IF;

    IF p_final_report IS NOT NULL THEN
      INSERT INTO public.final_reports (
        id, workspace_id, examination_id, generated_at, finalized_analysis,
        relative_path, checksum, byte_count, storage_object_path,
        server_version, server_revision, created_at, updated_at, updated_by_user_id, updated_by_device_id
      ) VALUES (
        (p_final_report ->> 'id')::uuid, p_workspace_id, p_examination_id,
        COALESCE((p_final_report ->> 'generated_at')::timestamptz, pg_catalog.now()),
        p_final_report ->> 'finalized_analysis',
        p_final_report ->> 'relative_path', p_final_report ->> 'checksum',
        NULLIF(p_final_report ->> 'byte_count', '')::bigint, p_final_report ->> 'storage_object_path',
        1, v_rev, pg_catalog.now(), pg_catalog.now(), v_uid, p_device_id
      ) RETURNING pg_catalog.to_jsonb(final_reports.*) INTO v_stored_report;
      v_seq := v_seq + 1;
      PERFORM wisteria_private.append_change_log(
        p_workspace_id, v_rev, v_seq, 'final_report', (p_final_report ->> 'id')::uuid, 'CREATE', 1, v_stored_report, p_device_id
      );
    END IF;

    UPDATE public.examinations SET
      doctor_notes = COALESCE(p_final_notes, doctor_notes),
      status = 'COMPLETED',
      completed_at = pg_catalog.now(),
      finalized_by_user_id = v_uid,
      finalized_by_device_id = p_device_id,
      server_version = v_exam.server_version + 1,
      server_revision = v_rev,
      updated_at = pg_catalog.now(),
      updated_by_user_id = v_uid,
      updated_by_device_id = p_device_id
    WHERE workspace_id = p_workspace_id AND id = p_examination_id
    RETURNING pg_catalog.to_jsonb(examinations.*) INTO v_stored_exam;

    v_seq := v_seq + 1;
    PERFORM wisteria_private.append_change_log(
      p_workspace_id, v_rev, v_seq, 'examination', p_examination_id, 'FINALIZE', v_exam.server_version + 1, v_stored_exam, p_device_id
    );

    v_result := pg_catalog.jsonb_build_object(
      'status', 'FINALIZED',
      'examination_id', p_examination_id,
      'server_version', v_exam.server_version + 1,
      'server_revision', v_rev,
      'examination', v_stored_exam,
      'doctor_review', v_stored_review,
      'final_report', v_stored_report,
      'replayed', false
    );
  END IF;

  INSERT INTO public.sync_mutations (
    workspace_id, mutation_id, actor_user_id, actor_device_id,
    entity_type, entity_id, operation, result_json
  ) VALUES (
    p_workspace_id, p_mutation_id, v_uid, p_device_id,
    'examination', p_examination_id, 'FINALIZE', v_result
  );

  RETURN v_result;
END;
$$;

-- ── 9. Explicit Function Execute Grants ─────────────────────────────────────

REVOKE ALL ON FUNCTION public.create_workspace(uuid, text, uuid, text, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.register_workspace_device(uuid, uuid, text, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_workspaces() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fetch_workspace_changes(uuid, bigint, integer, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.sync_create_record(uuid, uuid, uuid, text, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.sync_update_record(uuid, uuid, uuid, text, uuid, integer, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.sync_archive_or_delete_record(uuid, uuid, uuid, text, uuid, integer, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.finalize_examination_bundle(uuid, uuid, uuid, uuid, integer, text, jsonb, jsonb) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.create_workspace(uuid, text, uuid, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.register_workspace_device(uuid, uuid, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_workspaces() TO authenticated;
GRANT EXECUTE ON FUNCTION public.fetch_workspace_changes(uuid, bigint, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.sync_create_record(uuid, uuid, uuid, text, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.sync_update_record(uuid, uuid, uuid, text, uuid, integer, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.sync_archive_or_delete_record(uuid, uuid, uuid, text, uuid, integer, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_examination_bundle(uuid, uuid, uuid, uuid, integer, text, jsonb, jsonb) TO authenticated;
