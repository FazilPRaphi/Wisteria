-- ============================================================================
-- Project Wisteria — Migration 0005: Examination Immutability & Audit Guards
-- Target: Supabase PostgreSQL 17 (ref: xcyezpnlnrixqtqjqfvb)
-- Status: PROPOSED — DO NOT APPLY WITHOUT EXPLICIT APPROVAL
-- ============================================================================

-- 1. Block ALL hard deletes on clinical and audit tables.
--    Permitted deletions MUST use soft-delete tombstones (`deleted_at`) via RPC.
CREATE OR REPLACE FUNCTION wisteria_private.prevent_hard_delete()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  RAISE EXCEPTION 'Hard DELETE on %.% is prohibited; use soft-delete tombstone RPCs where permitted.',
    TG_TABLE_SCHEMA, TG_TABLE_NAME
    USING ERRCODE = '55000';
END;
$$;

-- 2. Block ALL updates to strictly append-only tables.
CREATE OR REPLACE FUNCTION wisteria_private.prevent_append_only_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  RAISE EXCEPTION 'Table %.% is append-only; existing records cannot be modified.',
    TG_TABLE_SCHEMA, TG_TABLE_NAME
    USING ERRCODE = '55000';
END;
$$;

-- 3. Enforce COMPLETED examination immutability directly on public.examinations.
CREATE OR REPLACE FUNCTION wisteria_private.enforce_examination_immutability()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF upper(OLD.status) = 'COMPLETED' THEN
    RAISE EXCEPTION 'Examination % is COMPLETED and strictly immutable. Use examination_amendments for addenda.',
      OLD.id
      USING ERRCODE = '55000';
  END IF;

  IF NEW.workspace_id <> OLD.workspace_id OR NEW.id <> OLD.id OR NEW.patient_id <> OLD.patient_id THEN
    RAISE EXCEPTION 'Immutable identity fields (id, workspace_id, patient_id) cannot be changed.'
      USING ERRCODE = '55000';
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_examinations_immutable
  BEFORE UPDATE ON public.examinations
  FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.enforce_examination_immutability();

-- 4. Block mutations to examination child records when parent exam is COMPLETED.
--    Applies to: medical_images, ai_analyses.
CREATE OR REPLACE FUNCTION wisteria_private.enforce_exam_child_immutability()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_status text;
  v_ws uuid;
  v_exam_id uuid;
BEGIN
  IF TG_OP = 'INSERT' THEN
    v_ws := NEW.workspace_id;
    v_exam_id := NEW.examination_id;
  ELSE
    v_ws := OLD.workspace_id;
    v_exam_id := OLD.examination_id;
  END IF;

  SELECT e.status INTO v_status
  FROM public.examinations e
  WHERE e.workspace_id = v_ws
    AND e.id = v_exam_id;

  IF upper(COALESCE(v_status, '')) = 'COMPLETED' THEN
    RAISE EXCEPTION 'Cannot modify %.% belonging to COMPLETED examination %.',
      TG_TABLE_SCHEMA, TG_TABLE_NAME, v_exam_id
      USING ERRCODE = '55000';
  END IF;

  IF TG_OP = 'UPDATE' AND (NEW.workspace_id <> OLD.workspace_id OR NEW.id <> OLD.id) THEN
    RAISE EXCEPTION 'Immutable identity fields cannot be changed on %.%.',
      TG_TABLE_SCHEMA, TG_TABLE_NAME
      USING ERRCODE = '55000';
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_medical_images_exam_immutable
  BEFORE INSERT OR UPDATE ON public.medical_images
  FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.enforce_exam_child_immutability();

CREATE TRIGGER trg_ai_analyses_exam_immutable
  BEFORE INSERT OR UPDATE ON public.ai_analyses
  FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.enforce_exam_child_immutability();

-- 5. Prevent patient deletion/tombstone when COMPLETED examinations exist.
--    Archiving (`archived_at`) IS explicitly allowed and preserves all exams.
CREATE OR REPLACE FUNCTION wisteria_private.enforce_patient_delete_guard()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF NEW.workspace_id <> OLD.workspace_id OR NEW.id <> OLD.id THEN
    RAISE EXCEPTION 'Immutable patient identity fields cannot be changed.'
      USING ERRCODE = '55000';
  END IF;

  IF OLD.deleted_at IS NULL AND NEW.deleted_at IS NOT NULL THEN
    IF EXISTS (
      SELECT 1 FROM public.examinations e
      WHERE e.workspace_id = OLD.workspace_id
        AND e.patient_id = OLD.id
        AND upper(e.status) = 'COMPLETED'
    ) THEN
      RAISE EXCEPTION 'Patient % has COMPLETED examinations and cannot be deleted. Archive instead.',
        OLD.id
        USING ERRCODE = '55000';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_patients_delete_guard
  BEFORE UPDATE ON public.patients
  FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.enforce_patient_delete_guard();

-- 6. Prevent workspace_id/id tampering on mutable tables.
CREATE OR REPLACE FUNCTION wisteria_private.enforce_immutable_identity()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF NEW.workspace_id <> OLD.workspace_id OR NEW.id <> OLD.id THEN
    RAISE EXCEPTION 'Immutable identity fields (id, workspace_id) cannot be changed on %.%.',
      TG_TABLE_SCHEMA, TG_TABLE_NAME
      USING ERRCODE = '55000';
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_doctor_profiles_id_immutable
  BEFORE UPDATE ON public.doctor_profiles FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.enforce_immutable_identity();
CREATE TRIGGER trg_prev_med_info_id_immutable
  BEFORE UPDATE ON public.previous_medical_informations FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.enforce_immutable_identity();
CREATE TRIGGER trg_prev_meds_id_immutable
  BEFORE UPDATE ON public.previous_medications FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.enforce_immutable_identity();
CREATE TRIGGER trg_prev_tests_id_immutable
  BEFORE UPDATE ON public.previous_test_results FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.enforce_immutable_identity();
CREATE TRIGGER trg_medical_documents_id_immutable
  BEFORE UPDATE ON public.medical_documents FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.enforce_immutable_identity();

-- 7. Attach append-only UPDATE guards to immutable clinical/audit tables.
CREATE TRIGGER trg_exam_amendments_append_only
  BEFORE UPDATE ON public.examination_amendments FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.prevent_append_only_update();
CREATE TRIGGER trg_model_runs_append_only
  BEFORE UPDATE ON public.model_runs FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.prevent_append_only_update();
CREATE TRIGGER trg_model_run_results_append_only
  BEFORE UPDATE ON public.model_run_results FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.prevent_append_only_update();
CREATE TRIGGER trg_model_findings_append_only
  BEFORE UPDATE ON public.model_findings FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.prevent_append_only_update();
CREATE TRIGGER trg_evidence_append_only
  BEFORE UPDATE ON public.evidence FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.prevent_append_only_update();
CREATE TRIGGER trg_doctor_reviews_append_only
  BEFORE UPDATE ON public.doctor_reviews FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.prevent_append_only_update();
CREATE TRIGGER trg_final_reports_append_only
  BEFORE UPDATE ON public.final_reports FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.prevent_append_only_update();
CREATE TRIGGER trg_sync_change_log_append_only
  BEFORE UPDATE ON public.sync_change_log FOR EACH ROW
  EXECUTE FUNCTION wisteria_private.prevent_append_only_update();

-- 8. Attach hard-delete blocks across all clinical and audit tables.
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
      'CREATE TRIGGER trg_%I_no_delete BEFORE DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION wisteria_private.prevent_hard_delete()',
      v_table,
      v_table
    );
  END LOOP;
END;
$$;

-- Restrict direct trigger function execution privileges.
REVOKE ALL ON FUNCTION wisteria_private.prevent_hard_delete() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION wisteria_private.prevent_append_only_update() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION wisteria_private.enforce_examination_immutability() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION wisteria_private.enforce_exam_child_immutability() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION wisteria_private.enforce_patient_delete_guard() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION wisteria_private.enforce_immutable_identity() FROM PUBLIC, anon, authenticated;
