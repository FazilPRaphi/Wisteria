-- ============================================================================
-- Project Wisteria — Migration 0001: Tenancy & Security Hardening
-- Target: Supabase PostgreSQL 17 (ref: xcyezpnlnrixqtqjqfvb)
-- Status: PROPOSED — DO NOT APPLY WITHOUT EXPLICIT APPROVAL
-- ============================================================================

-- 1. Create non-exposed private helper schema (not served by PostgREST).
CREATE SCHEMA IF NOT EXISTS wisteria_private;
REVOKE ALL ON SCHEMA wisteria_private FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA wisteria_private TO postgres, service_role;

-- 2. Remediate Supabase security advisor warnings (0028 & 0029) on
--    public.rls_auto_enable() without disabling the ensure_rls event trigger.
--    Event triggers execute as the function owner regardless of caller grants.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname = 'rls_auto_enable'
      AND pg_catalog.pg_get_function_identity_arguments(p.oid) = ''
  ) THEN
    REVOKE EXECUTE ON FUNCTION public.rls_auto_enable() FROM PUBLIC, anon, authenticated;
  END IF;
END;
$$;

-- 3. Workspaces table.
--    `sync_revision` is incremented STRICTLY via SELECT ... FOR UPDATE inside
--    write RPCs so concurrent transactions commit revisions in strict order
--    with zero gaps or skipped records during incremental sync.
CREATE TABLE public.workspaces (
  id uuid PRIMARY KEY,
  owner_user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE RESTRICT,
  name text NOT NULL CHECK (char_length(trim(name)) BETWEEN 1 AND 120),
  mode text NOT NULL DEFAULT 'SINGLE_DOCTOR'
    CHECK (mode IN ('SINGLE_DOCTOR', 'MULTI_CLINICIAN')),
  sync_revision bigint NOT NULL DEFAULT 0 CHECK (sync_revision >= 0),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  archived_at timestamptz NULL
);

CREATE INDEX idx_workspaces_owner ON public.workspaces (owner_user_id);

ALTER TABLE public.workspaces ENABLE ROW LEVEL SECURITY;

-- 4. Workspace members table (MVP: single owner; schema ready for future
--    multi-clinician roles without enabling shared clinical access yet).
CREATE TABLE public.workspace_members (
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE RESTRICT,
  role text NOT NULL CHECK (role IN ('owner', 'clinician', 'viewer')),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'revoked')),
  invited_by_user_id uuid NULL REFERENCES auth.users (id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (workspace_id, user_id)
);

CREATE INDEX idx_workspace_members_user ON public.workspace_members (user_id, workspace_id);

-- Enforce single-owner invariant while workspace mode is SINGLE_DOCTOR.
CREATE UNIQUE INDEX idx_workspace_members_single_owner
  ON public.workspace_members (workspace_id)
  WHERE role = 'owner' AND status = 'active';

ALTER TABLE public.workspace_members ENABLE ROW LEVEL SECURITY;

-- 5. Workspace devices table (multi-device tracking for the same doctor).
CREATE TABLE public.workspace_devices (
  id uuid NOT NULL,
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  user_id uuid NOT NULL REFERENCES auth.users (id) ON DELETE RESTRICT,
  device_name text NOT NULL CHECK (char_length(trim(device_name)) BETWEEN 1 AND 120),
  platform text NOT NULL CHECK (platform IN ('windows', 'macos', 'linux', 'android', 'ios', 'web')),
  app_version text NULL CHECK (app_version IS NULL OR char_length(app_version) <= 40),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'revoked')),
  last_sync_at timestamptz NULL,
  last_seen_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  PRIMARY KEY (id),
  UNIQUE (workspace_id, id),
  FOREIGN KEY (workspace_id, user_id)
    REFERENCES public.workspace_members (workspace_id, user_id)
    ON DELETE RESTRICT
);

CREATE INDEX idx_workspace_devices_workspace_user
  ON public.workspace_devices (workspace_id, user_id);

ALTER TABLE public.workspace_devices ENABLE ROW LEVEL SECURITY;

-- 6. Private authorization helper functions (SECURITY DEFINER, pinned search_path).
--    MVP enforces OWNER-only access (`role = 'owner'` and `owner_user_id = auth.uid()`).
--    Future multi-clinician release can relax to `is_workspace_member` explicitly.
CREATE OR REPLACE FUNCTION wisteria_private.is_workspace_owner(p_workspace_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.workspaces w
    JOIN public.workspace_members m
      ON m.workspace_id = w.id
     AND m.user_id = auth.uid()
     AND m.role = 'owner'
     AND m.status = 'active'
    WHERE w.id = p_workspace_id
      AND w.owner_user_id = auth.uid()
      AND w.archived_at IS NULL
  );
$$;

CREATE OR REPLACE FUNCTION wisteria_private.is_active_device(
  p_workspace_id uuid,
  p_device_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.workspace_devices d
    WHERE d.workspace_id = p_workspace_id
      AND d.id = p_device_id
      AND d.user_id = auth.uid()
      AND d.status = 'active'
  );
$$;

REVOKE ALL ON FUNCTION wisteria_private.is_workspace_owner(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION wisteria_private.is_active_device(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION wisteria_private.is_workspace_owner(uuid) TO authenticated, postgres, service_role;
GRANT EXECUTE ON FUNCTION wisteria_private.is_active_device(uuid, uuid) TO authenticated, postgres, service_role;
