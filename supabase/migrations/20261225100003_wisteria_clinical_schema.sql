-- ============================================================================
-- Project Wisteria — Migration 0003: Clinical Schema (Mirrors Drift v6)
-- Target: Supabase PostgreSQL 17 (ref: xcyezpnlnrixqtqjqfvb)
-- Status: PROPOSED — DO NOT APPLY WITHOUT EXPLICIT APPROVAL
-- Notes:
--   - All primary keys (`id`) store the record's persistent cloud UUID v4 from
--     Drift's `cloud_id` / `cloud_id_mappings`.
--   - Every FK between workspace-owned tables is a COMPOSITE FK including
--     `workspace_id`, making cross-workspace references impossible in Postgres.
--   - NO device-specific absolute file paths (`file_path`, `document_path`) are
--     stored in the cloud database.
--   - `medical_documents.pages_json` (raw OCR boxes) and transient `failure`
--     state are intentionally omitted from Postgres rows (documented decision).
-- ============================================================================

-- 1. Doctor Profiles
CREATE TABLE public.doctor_profiles (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  doctor_name text NOT NULL CHECK (char_length(trim(doctor_name)) > 0),
  specialization text NULL,
  clinic_name text NULL,
  clinic_address text NULL,
  clinic_phone_number text NULL,
  email text NULL,
  signature text NULL,
  document_file_name text NULL,
  document_relative_path text NULL,
  document_storage_path text NULL,
  document_checksum text NULL,
  document_byte_count bigint NULL CHECK (document_byte_count IS NULL OR document_byte_count >= 0),
  server_version integer NOT NULL DEFAULT 1 CHECK (server_version >= 1),
  server_revision bigint NOT NULL DEFAULT 0 CHECK (server_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  archived_at timestamptz NULL,
  updated_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_by_device_id uuid NULL,
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, updated_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);
CREATE INDEX idx_doctor_profiles_ws_rev ON public.doctor_profiles (workspace_id, server_revision);
ALTER TABLE public.doctor_profiles ENABLE ROW LEVEL SECURITY;

-- 2. Patients
CREATE TABLE public.patients (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  name text NOT NULL CHECK (char_length(trim(name)) > 0),
  phone_number text NULL,
  age integer NULL CHECK (age IS NULL OR (age >= 0 AND age <= 150)),
  date_of_birth timestamptz NULL,
  blood_group text NULL,
  gender text NULL,
  other_contact text NULL,
  address text NULL,
  server_version integer NOT NULL DEFAULT 1 CHECK (server_version >= 1),
  server_revision bigint NOT NULL DEFAULT 0 CHECK (server_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  archived_at timestamptz NULL,
  updated_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_by_device_id uuid NULL,
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, updated_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);
CREATE INDEX idx_patients_ws_rev ON public.patients (workspace_id, server_revision);
CREATE INDEX idx_patients_ws_active ON public.patients (workspace_id, name) WHERE deleted_at IS NULL AND archived_at IS NULL;
ALTER TABLE public.patients ENABLE ROW LEVEL SECURITY;

-- 3. Previous Medical Informations
CREATE TABLE public.previous_medical_informations (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  patient_id uuid NOT NULL,
  title text NOT NULL,
  description text NOT NULL,
  source text NULL,
  date_or_period timestamptz NULL,
  server_version integer NOT NULL DEFAULT 1 CHECK (server_version >= 1),
  server_revision bigint NOT NULL DEFAULT 0 CHECK (server_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  archived_at timestamptz NULL,
  updated_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_by_device_id uuid NULL,
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, patient_id) REFERENCES public.patients (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, updated_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);
CREATE INDEX idx_prev_med_info_ws_patient ON public.previous_medical_informations (workspace_id, patient_id);
CREATE INDEX idx_prev_med_info_ws_rev ON public.previous_medical_informations (workspace_id, server_revision);
ALTER TABLE public.previous_medical_informations ENABLE ROW LEVEL SECURITY;

-- 4. Previous Medications
CREATE TABLE public.previous_medications (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  patient_id uuid NOT NULL,
  medicine_name text NOT NULL,
  dosage text NULL,
  duration text NULL,
  reason_or_condition text NULL,
  source text NULL,
  date_or_period timestamptz NULL,
  server_version integer NOT NULL DEFAULT 1 CHECK (server_version >= 1),
  server_revision bigint NOT NULL DEFAULT 0 CHECK (server_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  archived_at timestamptz NULL,
  updated_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_by_device_id uuid NULL,
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, patient_id) REFERENCES public.patients (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, updated_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);
CREATE INDEX idx_prev_meds_ws_patient ON public.previous_medications (workspace_id, patient_id);
CREATE INDEX idx_prev_meds_ws_rev ON public.previous_medications (workspace_id, server_revision);
ALTER TABLE public.previous_medications ENABLE ROW LEVEL SECURITY;

-- 5. Previous Test Results
CREATE TABLE public.previous_test_results (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  patient_id uuid NOT NULL,
  test_name text NOT NULL,
  category text NULL,
  date_taken timestamptz NULL,
  hospital_or_clinic text NULL,
  summary text NULL,
  key_findings text NULL,
  server_version integer NOT NULL DEFAULT 1 CHECK (server_version >= 1),
  server_revision bigint NOT NULL DEFAULT 0 CHECK (server_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  archived_at timestamptz NULL,
  updated_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_by_device_id uuid NULL,
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, patient_id) REFERENCES public.patients (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, updated_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);
CREATE INDEX idx_prev_tests_ws_patient ON public.previous_test_results (workspace_id, patient_id);
CREATE INDEX idx_prev_tests_ws_rev ON public.previous_test_results (workspace_id, server_revision);
ALTER TABLE public.previous_test_results ENABLE ROW LEVEL SECURITY;

-- 6. Medical Documents (deduplicated per active patient+checksum in workspace)
CREATE TABLE public.medical_documents (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  patient_id uuid NOT NULL,
  original_name text NOT NULL,
  format text NOT NULL CHECK (lower(format) IN ('pdf', 'jpg', 'jpeg', 'png')),
  byte_count bigint NOT NULL CHECK (byte_count >= 0),
  checksum text NOT NULL CHECK (char_length(checksum) >= 32),
  imported_at timestamptz NOT NULL,
  clinical_date timestamptz NULL,
  title text NOT NULL,
  category text NOT NULL,
  status text NOT NULL,
  extraction_json jsonb NULL,
  reviewed_json jsonb NULL,
  notes text NULL,
  verified_at timestamptz NULL,
  relative_path text NULL,
  storage_object_path text NULL,
  server_version integer NOT NULL DEFAULT 1 CHECK (server_version >= 1),
  server_revision bigint NOT NULL DEFAULT 0 CHECK (server_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  archived_at timestamptz NULL,
  updated_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_by_device_id uuid NULL,
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, patient_id) REFERENCES public.patients (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, updated_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);
CREATE UNIQUE INDEX idx_medical_documents_active_checksum
  ON public.medical_documents (workspace_id, patient_id, checksum)
  WHERE deleted_at IS NULL;
CREATE INDEX idx_medical_documents_ws_patient_date
  ON public.medical_documents (workspace_id, patient_id, clinical_date DESC, imported_at DESC);
CREATE INDEX idx_medical_documents_ws_rev ON public.medical_documents (workspace_id, server_revision);
ALTER TABLE public.medical_documents ENABLE ROW LEVEL SECURITY;

-- 7. Examinations
CREATE TABLE public.examinations (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  patient_id uuid NOT NULL,
  examination_type text NOT NULL,
  examination_date timestamptz NOT NULL,
  doctor_notes text NULL,
  previous_data_range text NOT NULL,
  status text NOT NULL CHECK (upper(status) IN ('DRAFT', 'PENDING', 'IN_PROGRESS', 'PARTIALLY_COMPLETED', 'COMPLETED', 'FAILED')),
  completed_at timestamptz NULL,
  finalized_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  finalized_by_device_id uuid NULL,
  server_version integer NOT NULL DEFAULT 1 CHECK (server_version >= 1),
  server_revision bigint NOT NULL DEFAULT 0 CHECK (server_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  archived_at timestamptz NULL,
  updated_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_by_device_id uuid NULL,
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, patient_id) REFERENCES public.patients (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, finalized_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, updated_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);
CREATE INDEX idx_examinations_ws_patient_date
  ON public.examinations (workspace_id, patient_id, examination_date DESC, id DESC);
CREATE INDEX idx_examinations_ws_rev ON public.examinations (workspace_id, server_revision);
ALTER TABLE public.examinations ENABLE ROW LEVEL SECURITY;

-- 8. Examination Amendments (append-only addenda for completed exams)
CREATE TABLE public.examination_amendments (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  examination_id uuid NOT NULL,
  author_doctor_id uuid NULL,
  author_user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE RESTRICT,
  author_device_id uuid NULL,
  amendment_type text NOT NULL,
  reason text NOT NULL CHECK (char_length(trim(reason)) > 0),
  content text NOT NULL CHECK (char_length(trim(content)) > 0),
  authored_at timestamptz NOT NULL,
  server_version integer NOT NULL DEFAULT 1 CHECK (server_version = 1),
  server_revision bigint NOT NULL DEFAULT 0 CHECK (server_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  archived_at timestamptz NULL,
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, examination_id) REFERENCES public.examinations (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, author_doctor_id) REFERENCES public.doctor_profiles (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, author_device_id) REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);
CREATE INDEX idx_exam_amendments_ws_exam_date
  ON public.examination_amendments (workspace_id, examination_id, authored_at DESC);
CREATE INDEX idx_exam_amendments_ws_rev ON public.examination_amendments (workspace_id, server_revision);
ALTER TABLE public.examination_amendments ENABLE ROW LEVEL SECURITY;

-- 9. Medical Images
CREATE TABLE public.medical_images (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  examination_id uuid NOT NULL,
  original_file_name text NOT NULL,
  file_format text NOT NULL,
  modality text NOT NULL,
  clinical_date timestamptz NOT NULL,
  relative_path text NULL,
  checksum text NULL,
  byte_count bigint NULL CHECK (byte_count IS NULL OR byte_count >= 0),
  storage_object_path text NULL,
  server_version integer NOT NULL DEFAULT 1 CHECK (server_version >= 1),
  server_revision bigint NOT NULL DEFAULT 0 CHECK (server_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  archived_at timestamptz NULL,
  updated_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_by_device_id uuid NULL,
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, examination_id) REFERENCES public.examinations (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, updated_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);
CREATE INDEX idx_medical_images_ws_exam_date
  ON public.medical_images (workspace_id, examination_id, clinical_date);
CREATE INDEX idx_medical_images_ws_rev ON public.medical_images (workspace_id, server_revision);
ALTER TABLE public.medical_images ENABLE ROW LEVEL SECURITY;

-- 10. Model Runs (append-only audit rows)
CREATE TABLE public.model_runs (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  examination_id uuid NOT NULL,
  model_id text NOT NULL REFERENCES public.medical_models (id) ON DELETE RESTRICT,
  model_version_id text NOT NULL,
  input_image_id uuid NOT NULL,
  input_image_date timestamptz NOT NULL,
  execution_timestamp timestamptz NOT NULL,
  server_version integer NOT NULL DEFAULT 1 CHECK (server_version = 1),
  server_revision bigint NOT NULL DEFAULT 0 CHECK (server_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  archived_at timestamptz NULL,
  updated_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_by_device_id uuid NULL,
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, examination_id) REFERENCES public.examinations (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (model_id, model_version_id) REFERENCES public.model_versions (model_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, input_image_id) REFERENCES public.medical_images (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, updated_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);
CREATE INDEX idx_model_runs_ws_exam_ts
  ON public.model_runs (workspace_id, examination_id, execution_timestamp DESC);
CREATE INDEX idx_model_runs_ws_rev ON public.model_runs (workspace_id, server_revision);
ALTER TABLE public.model_runs ENABLE ROW LEVEL SECURITY;

-- 11. Model Run Results (append-only)
CREATE TABLE public.model_run_results (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  model_run_id uuid NOT NULL,
  status text NOT NULL,
  confidence text NULL,
  uncertainty text NULL,
  raw_model_output jsonb NULL,
  server_version integer NOT NULL DEFAULT 1 CHECK (server_version = 1),
  server_revision bigint NOT NULL DEFAULT 0 CHECK (server_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  archived_at timestamptz NULL,
  updated_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_by_device_id uuid NULL,
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, model_run_id) REFERENCES public.model_runs (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, updated_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);
CREATE INDEX idx_model_run_results_ws_run ON public.model_run_results (workspace_id, model_run_id);
CREATE INDEX idx_model_run_results_ws_rev ON public.model_run_results (workspace_id, server_revision);
ALTER TABLE public.model_run_results ENABLE ROW LEVEL SECURITY;

-- 12. Model Findings (append-only)
CREATE TABLE public.model_findings (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  model_run_result_id uuid NOT NULL,
  label text NOT NULL,
  value text NOT NULL,
  confidence text NULL,
  server_version integer NOT NULL DEFAULT 1 CHECK (server_version = 1),
  server_revision bigint NOT NULL DEFAULT 0 CHECK (server_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  archived_at timestamptz NULL,
  updated_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_by_device_id uuid NULL,
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, model_run_result_id) REFERENCES public.model_run_results (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, updated_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);
CREATE INDEX idx_model_findings_ws_result ON public.model_findings (workspace_id, model_run_result_id);
CREATE INDEX idx_model_findings_ws_rev ON public.model_findings (workspace_id, server_revision);
ALTER TABLE public.model_findings ENABLE ROW LEVEL SECURITY;

-- 13. AI Analyses (append-only snapshots from local Ollama)
CREATE TABLE public.ai_analyses (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  examination_id uuid NOT NULL,
  generated_at timestamptz NOT NULL,
  ollama_model text NOT NULL,
  context_window text NOT NULL,
  summary text NULL,
  uncertainty text NULL,
  status text NOT NULL,
  server_version integer NOT NULL DEFAULT 1 CHECK (server_version >= 1),
  server_revision bigint NOT NULL DEFAULT 0 CHECK (server_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  archived_at timestamptz NULL,
  updated_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_by_device_id uuid NULL,
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, examination_id) REFERENCES public.examinations (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, updated_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);
CREATE INDEX idx_ai_analyses_ws_exam ON public.ai_analyses (workspace_id, examination_id, generated_at DESC);
CREATE INDEX idx_ai_analyses_ws_rev ON public.ai_analyses (workspace_id, server_revision);
ALTER TABLE public.ai_analyses ENABLE ROW LEVEL SECURITY;

-- 14. Evidence (supports both AI analyses and mixed examination supporting history)
CREATE TABLE public.evidence (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  analysis_id uuid NULL,
  examination_id uuid NULL,
  source_type text NOT NULL,
  source_id uuid NOT NULL,
  source_date timestamptz NULL,
  content jsonb NOT NULL,
  relevance text NULL,
  server_version integer NOT NULL DEFAULT 1 CHECK (server_version = 1),
  server_revision bigint NOT NULL DEFAULT 0 CHECK (server_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  archived_at timestamptz NULL,
  updated_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_by_device_id uuid NULL,
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  CHECK (analysis_id IS NOT NULL OR examination_id IS NOT NULL),
  FOREIGN KEY (workspace_id, analysis_id) REFERENCES public.ai_analyses (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, examination_id) REFERENCES public.examinations (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, updated_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);
CREATE INDEX idx_evidence_ws_analysis ON public.evidence (workspace_id, analysis_id) WHERE analysis_id IS NOT NULL;
CREATE INDEX idx_evidence_ws_exam ON public.evidence (workspace_id, examination_id) WHERE examination_id IS NOT NULL;
CREATE INDEX idx_evidence_ws_source ON public.evidence (workspace_id, source_id);
CREATE INDEX idx_evidence_ws_rev ON public.evidence (workspace_id, server_revision);
ALTER TABLE public.evidence ENABLE ROW LEVEL SECURITY;

-- 15. Doctor Reviews (append-only)
CREATE TABLE public.doctor_reviews (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  examination_id uuid NOT NULL,
  review_status text NOT NULL,
  reviewed_at timestamptz NOT NULL,
  finalized_analysis jsonb NOT NULL,
  server_version integer NOT NULL DEFAULT 1 CHECK (server_version = 1),
  server_revision bigint NOT NULL DEFAULT 0 CHECK (server_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  archived_at timestamptz NULL,
  updated_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_by_device_id uuid NULL,
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, examination_id) REFERENCES public.examinations (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, updated_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);
CREATE INDEX idx_doctor_reviews_ws_exam_date
  ON public.doctor_reviews (workspace_id, examination_id, reviewed_at DESC);
CREATE INDEX idx_doctor_reviews_ws_rev ON public.doctor_reviews (workspace_id, server_revision);
ALTER TABLE public.doctor_reviews ENABLE ROW LEVEL SECURITY;

-- 16. Final Reports (append-only)
CREATE TABLE public.final_reports (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  examination_id uuid NOT NULL,
  generated_at timestamptz NOT NULL,
  finalized_analysis text NOT NULL,
  relative_path text NULL,
  checksum text NULL,
  byte_count bigint NULL CHECK (byte_count IS NULL OR byte_count >= 0),
  storage_object_path text NULL,
  server_version integer NOT NULL DEFAULT 1 CHECK (server_version = 1),
  server_revision bigint NOT NULL DEFAULT 0 CHECK (server_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  deleted_at timestamptz NULL,
  archived_at timestamptz NULL,
  updated_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  updated_by_device_id uuid NULL,
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, examination_id) REFERENCES public.examinations (workspace_id, id) ON DELETE RESTRICT,
  FOREIGN KEY (workspace_id, updated_by_device_id)
    REFERENCES public.workspace_devices (workspace_id, id) ON DELETE RESTRICT
);
CREATE INDEX idx_final_reports_ws_exam_date
  ON public.final_reports (workspace_id, examination_id, generated_at DESC);
CREATE INDEX idx_final_reports_ws_rev ON public.final_reports (workspace_id, server_revision);
ALTER TABLE public.final_reports ENABLE ROW LEVEL SECURITY;
