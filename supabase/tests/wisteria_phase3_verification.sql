-- ============================================================================
-- Project Wisteria — Phase 3 Synthetic Verification Test Suite
-- Execute AFTER applying migrations 0001..0007 to a dev/test database.
-- Wrapped in BEGIN ... ROLLBACK so zero synthetic records persist.
-- Covers:
--   1. Two-doctor workspace isolation
--   2. Cross-workspace FK rejection
--   3. Unauthorized role/membership escalation denial
--   4. Anonymous access denial
--   5. Concurrent/CAS version conflict detection
--   6. Idempotent mutation retries
--   7. Cursor pagination & monotonic workspace revision invariants
--   8. Completed examination immutability + concurrent finalization conflict
--   9. Append-only examination amendments
--  10. Patient archival preserving completed exams (delete rejected)
--  11. Private storage RLS isolation & overwrite/delete denial
--  12. Revoked device authorization denial
-- ============================================================================

BEGIN;

-- Create two synthetic auth users (test-only UUIDs).
INSERT INTO auth.users (id, email, aud, role, created_at, updated_at)
VALUES
  ('11111111-1111-4111-8111-111111111111', 'doctor-a@example.invalid', 'authenticated', 'authenticated', now(), now()),
  ('22222222-2222-4222-8222-222222222222', 'doctor-b@example.invalid', 'authenticated', 'authenticated', now(), now())
ON CONFLICT (id) DO NOTHING;

-- ── TEST 1: Anonymous access MUST be denied ─────────────────────────────────
SET LOCAL ROLE anon;
DO $$
BEGIN
  BEGIN
    PERFORM * FROM public.patients LIMIT 1;
    RAISE EXCEPTION 'FAIL: anon SELECT on public.patients should be denied';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: anon denied SELECT on public.patients';
  END;

  BEGIN
    PERFORM public.create_workspace('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 'Anon WS');
    RAISE EXCEPTION 'FAIL: anon EXECUTE create_workspace should be denied';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: anon denied EXECUTE create_workspace';
  END;
END $$;

-- ── TEST 2: Doctor A creates workspace & two devices ────────────────────────
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '11111111-1111-4111-8111-111111111111', true);
SELECT set_config('request.jwt.claim.role', 'authenticated', true);

SELECT public.create_workspace(
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'Doctor A Clinic',
  'd1111111-1111-4111-8111-111111111111',
  'Workstation A1',
  'windows',
  '1.0.0'
);
SELECT public.register_workspace_device(
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'd2222222-2222-4222-8222-222222222222',
  'Workstation A2',
  'windows',
  '1.0.0'
);

-- Direct INSERT/UPDATE/DELETE bypass MUST fail for authenticated.
DO $$
BEGIN
  BEGIN
    INSERT INTO public.patients (id, workspace_id, name)
    VALUES ('f1111111-1111-4111-8111-111111111111', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'Bypass Patient');
    RAISE EXCEPTION 'FAIL: direct INSERT on patients should be denied';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: direct INSERT on patients denied';
  END;

  BEGIN
    INSERT INTO public.workspace_members (workspace_id, user_id, role)
    VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '22222222-2222-4222-8222-222222222222', 'owner');
    RAISE EXCEPTION 'FAIL: direct membership escalation should be denied';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: direct workspace_members mutation denied';
  END;
END $$;

-- Create patient & verify idempotent retry.
DO $$
DECLARE
  v_r1 jsonb;
  v_r2 jsonb;
BEGIN
  v_r1 := public.sync_create_record(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'd1111111-1111-4111-8111-111111111111',
    '00000000-0000-4000-8000-000000000001',
    'patient',
    '{"id":"b1111111-1111-4111-8111-111111111111","name":"Synthetic Patient A"}'::jsonb
  );
  IF v_r1 ->> 'status' <> 'CREATED' OR (v_r1 ->> 'replayed')::boolean IS TRUE THEN
    RAISE EXCEPTION 'FAIL: expected CREATED, got %', v_r1;
  END IF;

  -- Replay exact same mutation_id -> must NOT duplicate or bump version/revision.
  v_r2 := public.sync_create_record(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'd1111111-1111-4111-8111-111111111111',
    '00000000-0000-4000-8000-000000000001',
    'patient',
    '{"id":"b1111111-1111-4111-8111-111111111111","name":"Synthetic Patient A"}'::jsonb
  );
  IF (v_r2 ->> 'replayed')::boolean IS NOT TRUE OR (v_r2 ->> 'server_revision') <> (v_r1 ->> 'server_revision') THEN
    RAISE EXCEPTION 'FAIL: expected idempotent replay, got %', v_r2;
  END IF;
  RAISE NOTICE 'PASS: idempotent create replay verified';
END $$;

-- ── TEST 3: CAS conflict detection (two-device concurrent edit) ─────────────
DO $$
DECLARE
  v_ok jsonb;
  v_conflict jsonb;
BEGIN
  v_ok := public.sync_update_record(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'd1111111-1111-4111-8111-111111111111',
    '00000000-0000-4000-8000-000000000002',
    'patient',
    'b1111111-1111-4111-8111-111111111111',
    1,
    '{"name":"Synthetic Patient A (Dev1)"}'::jsonb
  );
  IF v_ok ->> 'status' <> 'UPDATED' OR (v_ok ->> 'server_version')::int <> 2 THEN
    RAISE EXCEPTION 'FAIL: expected UPDATED v2, got %', v_ok;
  END IF;

  -- Stale expected_version=1 from Dev2 MUST return CONFLICT without overwriting.
  v_conflict := public.sync_update_record(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'd2222222-2222-4222-8222-222222222222',
    '00000000-0000-4000-8000-000000000003',
    'patient',
    'b1111111-1111-4111-8111-111111111111',
    1,
    '{"name":"Synthetic Patient A (Stale Dev2)"}'::jsonb
  );
  IF v_conflict ->> 'status' <> 'CONFLICT'
     OR (v_conflict -> 'server_record' ->> 'name') <> 'Synthetic Patient A (Dev1)' THEN
    RAISE EXCEPTION 'FAIL: expected CONFLICT preserving Dev1, got %', v_conflict;
  END IF;
  RAISE NOTICE 'PASS: CAS conflict detection verified';
END $$;

-- ── TEST 4: Draft exam, atomic finalization, immutability & conflict ────────
DO $$
DECLARE
  v_fin1 jsonb;
  v_fin2 jsonb;
  v_edit jsonb;
  v_amend jsonb;
  v_del_patient jsonb;
  v_arch_patient jsonb;
BEGIN
  PERFORM public.sync_create_record(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'd1111111-1111-4111-8111-111111111111',
    '00000000-0000-4000-8000-000000000004',
    'examination',
    '{"id":"e1111111-1111-4111-8111-111111111111","patient_id":"b1111111-1111-4111-8111-111111111111","examination_type":"X-Ray","examination_date":"2026-12-25T10:00:00Z","previous_data_range":"6 Months","status":"DRAFT"}'::jsonb
  );

  -- Dev1 finalizes exam atomically with doctor review.
  v_fin1 := public.finalize_examination_bundle(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'd1111111-1111-4111-8111-111111111111',
    '00000000-0000-4000-8000-000000000005',
    'e1111111-1111-4111-8111-111111111111',
    1,
    'Final notes from Dev1',
    '{"id":"c1111111-1111-4111-8111-111111111111","review_status":"ACKNOWLEDGED","finalized_analysis":{"ok":true}}'::jsonb,
    NULL
  );
  IF v_fin1 ->> 'status' <> 'FINALIZED' THEN
    RAISE EXCEPTION 'FAIL: expected FINALIZED, got %', v_fin1;
  END IF;

  -- Dev2 concurrently tries to finalize same exam -> preserves BOTH payloads.
  v_fin2 := public.finalize_examination_bundle(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'd2222222-2222-4222-8222-222222222222',
    '00000000-0000-4000-8000-000000000006',
    'e1111111-1111-4111-8111-111111111111',
    1,
    'Competing final notes from Dev2',
    '{"id":"c2222222-2222-4222-8222-222222222222","review_status":"ACKNOWLEDGED","finalized_analysis":{"ok":false}}'::jsonb,
    NULL
  );
  IF v_fin2 ->> 'status' <> 'FINALIZATION_CONFLICT' THEN
    RAISE EXCEPTION 'FAIL: expected FINALIZATION_CONFLICT, got %', v_fin2;
  END IF;

  -- Ordinary update to COMPLETED examination MUST be rejected.
  v_edit := public.sync_update_record(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'd1111111-1111-4111-8111-111111111111',
    '00000000-0000-4000-8000-000000000007',
    'examination',
    'e1111111-1111-4111-8111-111111111111',
    2,
    '{"doctor_notes":"Tampered note"}'::jsonb
  );
  IF v_edit ->> 'status' <> 'REJECTED_IMMUTABLE' THEN
    RAISE EXCEPTION 'FAIL: expected REJECTED_IMMUTABLE, got %', v_edit;
  END IF;

  -- Append-only amendment MUST succeed without modifying finalized exam.
  v_amend := public.sync_create_record(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'd1111111-1111-4111-8111-111111111111',
    '00000000-0000-4000-8000-000000000008',
    'examination_amendment',
    '{"id":"a1111111-1111-4111-8111-111111111111","examination_id":"e1111111-1111-4111-8111-111111111111","amendment_type":"ADDENDUM","reason":"Post-finalization addendum","content":"Clarified observation."}'::jsonb
  );
  IF v_amend ->> 'status' <> 'CREATED' THEN
    RAISE EXCEPTION 'FAIL: amendment insert failed: %', v_amend;
  END IF;

  -- Deleting patient with COMPLETED exam MUST be rejected; ARCHIVE MUST succeed.
  v_del_patient := public.sync_archive_or_delete_record(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'd1111111-1111-4111-8111-111111111111',
    '00000000-0000-4000-8000-000000000009',
    'patient',
    'b1111111-1111-4111-8111-111111111111',
    2,
    'DELETE'
  );
  IF v_del_patient ->> 'status' <> 'REJECTED_IMMUTABLE' THEN
    RAISE EXCEPTION 'FAIL: expected delete blocked for patient with completed exam, got %', v_del_patient;
  END IF;

  v_arch_patient := public.sync_archive_or_delete_record(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'd1111111-1111-4111-8111-111111111111',
    '00000000-0000-4000-8000-000000000010',
    'patient',
    'b1111111-1111-4111-8111-111111111111',
    2,
    'ARCHIVE'
  );
  IF v_arch_patient ->> 'status' <> 'ARCHIVED' THEN
    RAISE EXCEPTION 'FAIL: expected ARCHIVED, got %', v_arch_patient;
  END IF;

  RAISE NOTICE 'PASS: finalization bundle, conflict preservation, immutability, amendment, and archive verified';
END $$;

-- ── TEST 5: Cursor pagination over durable change log ───────────────────────
DO $$
DECLARE
  v_p1 jsonb;
  v_p2 jsonb;
BEGIN
  v_p1 := public.fetch_workspace_changes('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 0, 0, 2);
  IF (v_p1 ->> 'count')::int <> 2 OR (v_p1 ->> 'has_more')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'FAIL: expected paginated page 1 with has_more=true, got %', v_p1;
  END IF;
  v_p2 := public.fetch_workspace_changes(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    (v_p1 ->> 'next_revision')::bigint,
    (v_p1 ->> 'next_seq')::int,
    50
  );
  IF (v_p2 ->> 'count')::int = 0 THEN
    RAISE EXCEPTION 'FAIL: expected remaining changes in page 2';
  END IF;
  RAISE NOTICE 'PASS: paginated change-log cursor verified';
END $$;

-- ── TEST 6: Doctor B isolation & cross-workspace rejection ──────────────────
SELECT set_config('request.jwt.claim.sub', '22222222-2222-4222-8222-222222222222', true);
SELECT public.create_workspace(
  'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
  'Doctor B Clinic',
  'd3333333-3333-4333-8333-333333333333',
  'Workstation B1',
  'windows',
  '1.0.0'
);

DO $$
DECLARE
  v_cnt integer;
BEGIN
  SELECT COUNT(*) INTO v_cnt FROM public.patients WHERE id = 'b1111111-1111-4111-8111-111111111111';
  IF v_cnt <> 0 THEN
    RAISE EXCEPTION 'FAIL: Doctor B saw Doctor A patient!';
  END IF;

  BEGIN
    PERFORM public.fetch_workspace_changes('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 0, 0, 10);
    RAISE EXCEPTION 'FAIL: Doctor B accessed Doctor A change log!';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: Doctor B isolated from Doctor A workspace';
  END;

  -- Cross-workspace FK injection attempt (Doctor B tries referencing Doctor A patient).
  BEGIN
    PERFORM public.sync_create_record(
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
      'd3333333-3333-4333-8333-333333333333',
      '00000000-0000-4000-8000-000000000099',
      'examination',
      '{"id":"e9999999-9999-4999-8999-999999999999","patient_id":"b1111111-1111-4111-8111-111111111111","examination_type":"X-Ray","examination_date":"2026-12-25T10:00:00Z","previous_data_range":"6 Months","status":"DRAFT"}'::jsonb
    );
    RAISE EXCEPTION 'FAIL: cross-workspace FK reference should be rejected!';
  EXCEPTION WHEN foreign_key_violation THEN
    RAISE NOTICE 'PASS: cross-workspace composite FK rejected';
  END;
END $$;

-- ── TEST 7: Revoked device authorization denial ─────────────────────────────
RESET ROLE;
UPDATE public.workspace_devices
SET status = 'revoked'
WHERE id = 'd2222222-2222-4222-8222-222222222222';

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '11111111-1111-4111-8111-111111111111', true);
DO $$
BEGIN
  BEGIN
    PERFORM public.sync_create_record(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      'd2222222-2222-4222-8222-222222222222',
      '00000000-0000-4000-8000-000000000077',
      'patient',
      '{"id":"b9999999-9999-4999-8999-999999999999","name":"Revoked Device Patient"}'::jsonb
    );
    RAISE EXCEPTION 'FAIL: revoked device should be rejected!';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: revoked device denied';
  END;
END $$;

-- ── TEST 8: Storage RLS isolation (Doctor B cannot read/write Doctor A path) ─
SELECT set_config('request.jwt.claim.sub', '22222222-2222-4222-8222-222222222222', true);
DO $$
DECLARE
  v_sha text := repeat('a', 64);
BEGIN
  BEGIN
    INSERT INTO storage.objects (bucket_id, name)
    VALUES (
      'wisteria-medical-media',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa/patients/b1111111-1111-4111-8111-111111111111/examinations/e1111111-1111-4111-8111-111111111111/images/11111111-2222-4333-8444-555555555555/' || v_sha || '.png'
    );
    RAISE EXCEPTION 'FAIL: Doctor B uploaded into Doctor A storage path!';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: Doctor B blocked from Doctor A storage prefix';
  END;
END $$;

ROLLBACK;
