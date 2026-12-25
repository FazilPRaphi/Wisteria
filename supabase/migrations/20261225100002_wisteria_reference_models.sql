-- ============================================================================
-- Project Wisteria — Migration 0002: Reference Model Catalog (Read-Only)
-- Target: Supabase PostgreSQL 17 (ref: xcyezpnlnrixqtqjqfvb)
-- Status: PROPOSED — DO NOT APPLY WITHOUT EXPLICIT APPROVAL
-- Note: Preserves deterministic slug IDs from SystemModelCatalog.
--       Does NOT store ONNX binaries, asset file paths, or installation_status.
-- ============================================================================

CREATE TABLE public.medical_models (
  id text PRIMARY KEY,
  name text NOT NULL,
  description text NULL,
  task text NOT NULL,
  modality text NOT NULL,
  runtime text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

ALTER TABLE public.medical_models ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.model_versions (
  id text PRIMARY KEY,
  model_id text NOT NULL REFERENCES public.medical_models (id) ON DELETE RESTRICT,
  version text NOT NULL,
  checksum text NOT NULL,
  compatibility text NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  UNIQUE (model_id, id),
  UNIQUE (model_id, version)
);

CREATE INDEX idx_model_versions_model ON public.model_versions (model_id);

ALTER TABLE public.model_versions ENABLE ROW LEVEL SECURITY;

-- Seed authoritative catalog entries matching lib/core/models/system_model_catalog.dart
INSERT INTO public.medical_models (id, name, description, task, modality, runtime)
VALUES
  (
    'wisteria-pneumonia-resnet18',
    'Pneumonia ResNet18',
    'Binary classification of chest X-ray images for pneumonia detection. Locally bundled ONNX model.',
    'Pneumonia Classification',
    'X-Ray',
    'ONNX Runtime'
  ),
  (
    'wisteria-brain-tumor-resnet18',
    'Brain Tumor ResNet18',
    'Four-class brain tumor classification from MRI images. Classes: Glioma, Meningioma, No Tumor, Pituitary. Locally bundled ONNX model.',
    'Brain Tumor Classification',
    'MRI',
    'ONNX Runtime'
  ),
  (
    'wisteria-diabetic-retinopathy-resnet18',
    'Diabetic Retinopathy — ResNet18',
    'Five-class diabetic retinopathy severity classification from retinal fundus images. Classes: Mild, Moderate, No DR, Proliferative DR, Severe. Locally bundled ONNX model.',
    'DR Classification',
    'Retinal Fundus',
    'ONNX Runtime'
  ),
  (
    'wisteria-skin-lesion-resnet18',
    'Skin Lesion ResNet18 V5',
    'Experimental seven-class skin lesion classification from dermoscopy images. Classes: akiec, bcc, bkl, df, mel, nv, vasc. Locally bundled ONNX model. AI-assisted findings require doctor review and are not definitive diagnoses.',
    'Skin Lesion Classification',
    'Dermoscopy',
    'ONNX Runtime'
  ),
  (
    'wisteria-mura-densenet121',
    'Musculoskeletal Abnormality Detection',
    'MURA · DenseNet121 · Stanford MURA v1.1. One binary classifier for seven X-ray regions. Experimental single-image decision support.',
    'MURA Classification',
    'X-Ray',
    'ONNX Runtime'
  )
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.model_versions (id, model_id, version, checksum, compatibility)
VALUES
  ('wisteria-pneumonia-resnet18-v1', 'wisteria-pneumonia-resnet18', '1.0.0', 'bundled', 'Wisteria 1.0'),
  ('wisteria-brain-tumor-resnet18-v1', 'wisteria-brain-tumor-resnet18', '1.0.0', 'bundled', 'Wisteria 1.0'),
  ('wisteria-diabetic-retinopathy-resnet18-v1', 'wisteria-diabetic-retinopathy-resnet18', '1.0.0', 'bundled', 'Wisteria 1.0'),
  ('wisteria-skin-lesion-resnet18-v1', 'wisteria-skin-lesion-resnet18', '5.0.0', 'bundled', 'Wisteria 1.0'),
  ('wisteria-mura-densenet121-v1', 'wisteria-mura-densenet121', '1.0', 'fe71a78c53ac2982e5d15c28665025814b75d86ab325f98a12fa529e7294fe7d', 'Wisteria 1.0')
ON CONFLICT (id) DO NOTHING;
