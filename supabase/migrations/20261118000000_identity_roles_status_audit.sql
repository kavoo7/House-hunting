-- Migration 1: identity, role, account-status, and append-only audit foundation.
-- This migration intentionally does not create founder governance, account
-- suspension/reactivation operations, or account-deletion workflows.

-- PostgreSQL roles are cluster-wide and survive a local database reset. Keep
-- creation repeatable while failing closed if an existing role was weakened.
DO $migration_roles$
DECLARE
  v_role text;
  v_role_oid oid;
  v_existing record;
BEGIN
  FOREACH v_role IN ARRAY ARRAY[
    'app_private_owner',
    'app_profile_provisioner',
    'app_identity_reader',
    'app_admin_role_operator'
  ] LOOP
    SELECT oid, rolsuper, rolcreatedb, rolcreaterole, rolreplication,
           rolcanlogin, rolinherit, rolbypassrls
      INTO v_existing
      FROM pg_catalog.pg_roles
     WHERE rolname = v_role;

    IF NOT FOUND THEN
      EXECUTE pg_catalog.format(
        'CREATE ROLE %I NOLOGIN NOINHERIT NOBYPASSRLS',
        v_role
      );
    ELSE
      v_role_oid := v_existing.oid;
      IF v_existing.rolsuper
         OR v_existing.rolcreatedb
         OR v_existing.rolcreaterole
         OR v_existing.rolreplication
         OR v_existing.rolcanlogin
         OR v_existing.rolinherit
         OR v_existing.rolbypassrls THEN
        RAISE EXCEPTION
          'Existing role % has prohibited security attributes; refusing migration',
          v_role;
      END IF;

      -- The trusted migration principal may be the role creator and may have
      -- its provider-managed ADMIN membership. It must not inherit from or
      -- SET ROLE to this owner before the explicit temporary grant below.
      -- Reject every other incoming member and every outgoing membership.
      IF EXISTS (
        SELECT 1
          FROM pg_catalog.pg_auth_members AS membership
         WHERE membership.roleid = v_role_oid
           AND (
             membership.member <> (SELECT oid FROM pg_catalog.pg_roles WHERE rolname = CURRENT_USER)
             OR membership.set_option
             OR membership.inherit_option
           )
      ) OR EXISTS (
        SELECT 1
          FROM pg_catalog.pg_auth_members AS membership
         WHERE membership.member = v_role_oid
      ) THEN
        RAISE EXCEPTION
          'Existing role % has unexpected role memberships; refusing migration',
          v_role;
      END IF;
    END IF;
  END LOOP;
END;
$migration_roles$;

-- CREATE ROLE gives the managed role creator ADMIN membership, but not SET
-- capability, to postgres. Temporarily grant SET (not ADMIN) to the trusted
-- migration principal so it can create/transfer narrowly owned objects.
GRANT app_private_owner TO postgres WITH SET TRUE;
GRANT app_profile_provisioner TO postgres WITH SET TRUE;
GRANT app_identity_reader TO postgres WITH SET TRUE;
GRANT app_admin_role_operator TO postgres WITH SET TRUE;

DO $migration_role_membership$
DECLARE
  v_role text;
BEGIN
  FOREACH v_role IN ARRAY ARRAY[
    'app_private_owner',
    'app_profile_provisioner',
    'app_identity_reader',
    'app_admin_role_operator'
  ] LOOP
    IF NOT pg_catalog.pg_has_role(CURRENT_USER, v_role, 'SET') THEN
      RAISE EXCEPTION 'Migration principal cannot SET ROLE to %; refusing ownership workaround', v_role;
    END IF;
  END LOOP;
END;
$migration_role_membership$;

REVOKE CREATE ON SCHEMA public FROM PUBLIC, anon, authenticated, service_role;

CREATE SCHEMA app_private AUTHORIZATION app_private_owner;
REVOKE ALL ON SCHEMA app_private FROM PUBLIC, anon, authenticated, service_role;
GRANT USAGE ON SCHEMA app_private TO authenticated;
GRANT USAGE ON SCHEMA app_private TO app_profile_provisioner, app_identity_reader, app_admin_role_operator;

SET ROLE app_private_owner;

ALTER DEFAULT PRIVILEGES IN SCHEMA app_private
  REVOKE ALL ON TABLES FROM PUBLIC, anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA app_private
  REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC, anon, authenticated, service_role;

CREATE TYPE app_private.app_role AS ENUM (
  'registered_user',
  'contributor',
  'administrator'
);

CREATE TYPE app_private.account_status AS ENUM (
  'active',
  'suspended',
  'closed'
);

RESET ROLE;

-- The migration principal creates this FK while using only its already-granted
-- REFERENCES privilege on auth.users. The table is immediately transferred to
-- the private NOLOGIN owner; no Auth-schema grant is made to an app role.
CREATE TABLE app_private.profiles (
  id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  display_name text NOT NULL,
  phone_e164 text,
  avatar_path text,
  status app_private.account_status NOT NULL DEFAULT 'active',
  status_reason text,
  status_changed_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  closed_at timestamptz,
  CONSTRAINT profiles_display_name_valid CHECK (
    pg_catalog.char_length(pg_catalog.btrim(display_name)) BETWEEN 1 AND 120
    AND display_name !~ '[[:cntrl:]]'
  ),
  CONSTRAINT profiles_closed_at_consistent CHECK (
    (status = 'closed' AND closed_at IS NOT NULL)
    OR (status <> 'closed' AND closed_at IS NULL)
  )
);

ALTER TABLE app_private.profiles OWNER TO app_private_owner;
SET ROLE app_private_owner;

CREATE INDEX profiles_status_idx ON app_private.profiles (status);

CREATE TABLE app_private.user_roles (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES app_private.profiles(id) ON DELETE CASCADE,
  role app_private.app_role NOT NULL,
  granted_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  granted_by uuid REFERENCES app_private.profiles(id) ON DELETE SET NULL,
  revoked_at timestamptz,
  revoked_by uuid REFERENCES app_private.profiles(id) ON DELETE SET NULL,
  grant_source text NOT NULL,
  CONSTRAINT user_roles_grant_source_valid CHECK (
    grant_source IN (
      'signup',
      'contributor_management',
      'founder_bootstrap',
      'founding_admin_appointment',
      'administrator_grant',
      'administrator_restoration',
      'administrator_revocation',
      'self_step_down'
    )
  )
);

CREATE UNIQUE INDEX user_roles_one_active_grant_idx
  ON app_private.user_roles (user_id, role)
  WHERE revoked_at IS NULL;
CREATE INDEX user_roles_active_role_user_idx
  ON app_private.user_roles (role, user_id)
  WHERE revoked_at IS NULL;

CREATE TABLE app_private.admin_audit_log (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  actor_id uuid REFERENCES app_private.profiles(id) ON DELETE SET NULL,
  actor_name_snapshot text,
  action text NOT NULL CHECK (pg_catalog.char_length(pg_catalog.btrim(action)) > 0),
  target_table text NOT NULL CHECK (pg_catalog.char_length(pg_catalog.btrim(target_table)) > 0),
  target_id uuid,
  changed_fields text[] NOT NULL DEFAULT ARRAY[]::text[],
  before_data jsonb,
  after_data jsonb,
  request_id uuid,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE INDEX admin_audit_log_created_at_idx
  ON app_private.admin_audit_log (created_at DESC);
CREATE INDEX admin_audit_log_actor_created_idx
  ON app_private.admin_audit_log (actor_id, created_at DESC);
CREATE INDEX admin_audit_log_target_created_idx
  ON app_private.admin_audit_log (target_table, target_id, created_at DESC);

ALTER TABLE app_private.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE app_private.profiles FORCE ROW LEVEL SECURITY;
ALTER TABLE app_private.user_roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE app_private.user_roles FORCE ROW LEVEL SECURITY;
ALTER TABLE app_private.admin_audit_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE app_private.admin_audit_log FORCE ROW LEVEL SECURITY;

CREATE FUNCTION app_private.set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
BEGIN
  NEW.updated_at := pg_catalog.now();
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION app_private.set_updated_at() FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER profiles_set_updated_at
  BEFORE UPDATE ON app_private.profiles
  FOR EACH ROW
  EXECUTE FUNCTION app_private.set_updated_at();

-- PostgREST versions may set individual claim GUCs or only the JSON claims
-- GUC. Normalize both documented local representations without touching auth.
CREATE FUNCTION app_private.request_subject()
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $function$
  WITH claim AS (
    SELECT COALESCE(
      NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), ''),
      NULLIF(NULLIF(pg_catalog.current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub', '')
    ) AS subject
  )
  SELECT CASE
    WHEN subject ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    THEN subject::uuid
    ELSE NULL
  END
  FROM claim
$function$;

CREATE FUNCTION app_private.request_role()
RETURNS text
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT COALESCE(
    NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), ''),
    NULLIF(NULLIF(pg_catalog.current_setting('request.jwt.claims', true), '')::jsonb ->> 'role', '')
  )
$function$;

REVOKE ALL ON FUNCTION app_private.request_subject() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION app_private.request_role() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION app_private.request_subject() TO app_identity_reader, app_admin_role_operator;
GRANT EXECUTE ON FUNCTION app_private.request_role() TO app_identity_reader, app_admin_role_operator;

CREATE POLICY profiles_provision_insert
  ON app_private.profiles
  FOR INSERT TO app_profile_provisioner
  WITH CHECK (
    CURRENT_USER = 'app_profile_provisioner'
    AND status = 'active'
    AND status_reason IS NULL
    AND status_changed_by IS NULL
    AND closed_at IS NULL
  );

CREATE POLICY profiles_identity_read
  ON app_private.profiles
  FOR SELECT TO app_identity_reader
  USING (
    CURRENT_USER = 'app_identity_reader'
    AND id = app_private.request_subject()
  );

CREATE POLICY profiles_admin_role_count_read
  ON app_private.profiles
  FOR SELECT TO app_admin_role_operator
  USING (CURRENT_USER = 'app_admin_role_operator');

CREATE POLICY user_roles_provision_insert
  ON app_private.user_roles
  FOR INSERT TO app_profile_provisioner
  WITH CHECK (
    CURRENT_USER = 'app_profile_provisioner'
    AND role = 'registered_user'
    AND grant_source = 'signup'
    AND granted_by IS NULL
    AND revoked_at IS NULL
    AND revoked_by IS NULL
  );

CREATE POLICY user_roles_identity_read
  ON app_private.user_roles
  FOR SELECT TO app_identity_reader
  USING (
    CURRENT_USER = 'app_identity_reader'
    AND user_id = app_private.request_subject()
  );

CREATE POLICY user_roles_admin_role_count_read
  ON app_private.user_roles
  FOR SELECT TO app_admin_role_operator
  USING (CURRENT_USER = 'app_admin_role_operator');

CREATE POLICY user_roles_self_step_down
  ON app_private.user_roles
  FOR UPDATE TO app_admin_role_operator
  USING (
    CURRENT_USER = 'app_admin_role_operator'
    AND user_id = app_private.request_subject()
    AND role = 'administrator'
    AND revoked_at IS NULL
  )
  WITH CHECK (
    CURRENT_USER = 'app_admin_role_operator'
    AND user_id = app_private.request_subject()
    AND role = 'administrator'
    AND revoked_at IS NOT NULL
    AND revoked_by = app_private.request_subject()
  );

CREATE POLICY audit_signup_insert
  ON app_private.admin_audit_log
  FOR INSERT TO app_profile_provisioner
  WITH CHECK (
    CURRENT_USER = 'app_profile_provisioner'
    AND action = 'account_profile_provisioned'
    AND target_table = 'auth.users'
    AND actor_id IS NULL
  );

CREATE POLICY audit_self_step_down_insert
  ON app_private.admin_audit_log
  FOR INSERT TO app_admin_role_operator
  WITH CHECK (
    CURRENT_USER = 'app_admin_role_operator'
    AND action = 'administrator_role_voluntarily_relinquished'
    AND target_table = 'user_roles'
    AND actor_id = app_private.request_subject()
    AND target_id = actor_id
  );

REVOKE ALL ON ALL TABLES IN SCHEMA app_private FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA app_private FROM PUBLIC, anon, authenticated, service_role;

GRANT INSERT (id, display_name)
  ON app_private.profiles TO app_profile_provisioner;
GRANT INSERT (user_id, role, grant_source)
  ON app_private.user_roles TO app_profile_provisioner;
GRANT INSERT (action, target_table, target_id, changed_fields, after_data)
  ON app_private.admin_audit_log TO app_profile_provisioner;

GRANT SELECT (id, display_name, status)
  ON app_private.profiles TO app_identity_reader;
GRANT SELECT (user_id, role, revoked_at)
  ON app_private.user_roles TO app_identity_reader;

GRANT SELECT (id, status)
  ON app_private.profiles TO app_admin_role_operator;
GRANT SELECT (user_id, role, revoked_at)
  ON app_private.user_roles TO app_admin_role_operator;
GRANT UPDATE (revoked_at, revoked_by)
  ON app_private.user_roles TO app_admin_role_operator;
GRANT INSERT (actor_id, action, target_table, target_id, changed_fields, before_data, after_data, request_id)
  ON app_private.admin_audit_log TO app_admin_role_operator;

-- The account-context function is read-only and returns only the caller's
-- profile/status and assigned roles. The private definer validates the
-- PostgREST-verified JWT subject independently of the API wrapper.
GRANT CREATE ON SCHEMA app_private TO app_identity_reader;
SET ROLE app_identity_reader;

CREATE FUNCTION app_private.get_my_account_context(p_actor_id uuid)
RETURNS TABLE (
  profile_id uuid,
  display_name text,
  account_status text,
  roles text[]
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_claim_role text;
  v_subject uuid;
BEGIN
  v_claim_role := app_private.request_role();
  v_subject := app_private.request_subject();

  IF v_claim_role IS DISTINCT FROM 'authenticated' OR v_subject IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authentication required';
  END IF;

  IF p_actor_id IS DISTINCT FROM v_subject THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Identity mismatch';
  END IF;

  RETURN QUERY
  SELECT
    p.id,
    p.display_name,
    p.status::text,
    COALESCE(
      pg_catalog.array_agg(r.role::text ORDER BY r.role::text)
        FILTER (WHERE r.role IS NOT NULL AND r.revoked_at IS NULL),
      ARRAY[]::text[]
    )
  FROM app_private.profiles AS p
  LEFT JOIN app_private.user_roles AS r ON r.user_id = p.id
  WHERE p.id = v_subject
  GROUP BY p.id, p.display_name, p.status;
END;
$function$;

REVOKE ALL ON FUNCTION app_private.get_my_account_context(uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION app_private.get_my_account_context(uuid) TO authenticated;
RESET ROLE;
REVOKE CREATE ON SCHEMA app_private FROM app_identity_reader;

-- This is the only administrator-role mutation in Migration 1: voluntary
-- self-step-down. It shares the lock key reserved for all later operations
-- that can reduce the active-administrator count (HHAD, key 1).
GRANT CREATE ON SCHEMA app_private TO app_admin_role_operator;
SET ROLE app_admin_role_operator;

CREATE FUNCTION app_private.step_down_administrator(p_actor_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_claim_role text;
  v_subject uuid;
  v_active_administrators bigint;
BEGIN
  v_claim_role := app_private.request_role();
  v_subject := app_private.request_subject();

  IF v_claim_role IS DISTINCT FROM 'authenticated' OR v_subject IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authentication required';
  END IF;

  IF p_actor_id IS DISTINCT FROM v_subject THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Identity mismatch';
  END IF;

  -- All future role/status transitions that can reduce active administrator
  -- count must acquire this same transaction-scoped lock before row locks.
  PERFORM pg_catalog.pg_advisory_xact_lock(1212698948, 1);

  PERFORM 1
    FROM app_private.profiles AS p
   WHERE p.id = v_subject
     AND p.status = 'active'
  ;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Active account required';
  END IF;

  PERFORM 1
    FROM app_private.user_roles AS r
   WHERE r.user_id = v_subject
     AND r.role = 'administrator'
     AND r.revoked_at IS NULL
   FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Administrator role required';
  END IF;

  SELECT pg_catalog.count(*)
    INTO v_active_administrators
    FROM app_private.profiles AS p
    JOIN app_private.user_roles AS r ON r.user_id = p.id
   WHERE p.status = 'active'
     AND r.role = 'administrator'
     AND r.revoked_at IS NULL;

  IF v_active_administrators <= 1 THEN
    RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Cannot remove the last active administrator';
  END IF;

  UPDATE app_private.user_roles AS r
     SET revoked_at = pg_catalog.clock_timestamp(),
         revoked_by = v_subject
   WHERE r.user_id = v_subject
     AND r.role = 'administrator'
     AND r.revoked_at IS NULL;

  INSERT INTO app_private.admin_audit_log (
    actor_id,
    action,
    target_table,
    target_id,
    changed_fields,
    before_data,
    after_data
  ) VALUES (
    v_subject,
    'administrator_role_voluntarily_relinquished',
    'user_roles',
    v_subject,
    ARRAY['revoked_at', 'revoked_by'],
    pg_catalog.jsonb_build_object('role', 'administrator', 'active', true),
    pg_catalog.jsonb_build_object('role', 'administrator', 'active', false)
  );
END;
$function$;

REVOKE ALL ON FUNCTION app_private.step_down_administrator(uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION app_private.step_down_administrator(uuid) TO authenticated;
RESET ROLE;
REVOKE CREATE ON SCHEMA app_private FROM app_admin_role_operator;

-- Auth trigger provisioning derives the immutable Auth UUID from NEW.id,
-- allowlists name metadata only, and hard-codes active/registered_user.
GRANT CREATE ON SCHEMA app_private TO app_profile_provisioner;
SET ROLE app_profile_provisioner;

CREATE FUNCTION app_private.provision_auth_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_display_name text;
  v_metadata jsonb;
BEGIN
  v_metadata := COALESCE(NEW.raw_user_meta_data, '{}'::jsonb);
  v_display_name := COALESCE(
    NULLIF(pg_catalog.btrim(v_metadata ->> 'full_name'), ''),
    NULLIF(pg_catalog.btrim(v_metadata ->> 'display_name'), ''),
    NULLIF(pg_catalog.btrim(v_metadata ->> 'name'), '')
  );

  IF v_display_name IS NULL
     OR pg_catalog.char_length(v_display_name) > 120
     OR v_display_name ~ '[[:cntrl:]]' THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'A valid full name is required';
  END IF;

  INSERT INTO app_private.profiles (id, display_name)
  VALUES (NEW.id, v_display_name);

  INSERT INTO app_private.user_roles (user_id, role, grant_source)
  VALUES (NEW.id, 'registered_user', 'signup');

  INSERT INTO app_private.admin_audit_log (
    action,
    target_table,
    target_id,
    changed_fields,
    after_data
  ) VALUES (
    'account_profile_provisioned',
    'auth.users',
    NEW.id,
    ARRAY['profile', 'registered_user_role'],
    pg_catalog.jsonb_build_object('status', 'active', 'role', 'registered_user')
  );

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION app_private.provision_auth_user() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION app_private.provision_auth_user() TO postgres;
RESET ROLE;

CREATE TRIGGER on_auth_user_created_provision_profile
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION app_private.provision_auth_user();

SET ROLE app_profile_provisioner;
REVOKE EXECUTE ON FUNCTION app_private.provision_auth_user() FROM postgres;
RESET ROLE;
REVOKE CREATE ON SCHEMA app_private FROM app_profile_provisioner;

-- SECURITY INVOKER public entry points are the only API-exposed application
-- functions. Private schema itself remains absent from api.schemas.
CREATE FUNCTION public.get_my_account_context(p_actor_id uuid)
RETURNS TABLE (
  profile_id uuid,
  display_name text,
  account_status text,
  roles text[]
)
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  v_subject uuid;
BEGIN
  v_subject := auth.uid();
  IF v_subject IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authentication required';
  END IF;
  IF p_actor_id IS DISTINCT FROM v_subject THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Identity mismatch';
  END IF;
  RETURN QUERY
    SELECT * FROM app_private.get_my_account_context(v_subject);
END;
$function$;

CREATE FUNCTION public.step_down_administrator(p_actor_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  v_subject uuid;
BEGIN
  v_subject := auth.uid();
  IF v_subject IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authentication required';
  END IF;
  IF p_actor_id IS DISTINCT FROM v_subject THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Identity mismatch';
  END IF;
  PERFORM app_private.step_down_administrator(v_subject);
END;
$function$;

REVOKE ALL ON FUNCTION public.get_my_account_context(uuid) FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.step_down_administrator(uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_account_context(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.step_down_administrator(uuid) TO authenticated;

-- Revoke only the temporary SET grants. The provider-managed ADMIN membership
-- from supabase_admin has SET disabled; no API/service role is a member.
REVOKE app_private_owner FROM postgres;
REVOKE app_profile_provisioner FROM postgres;
REVOKE app_identity_reader FROM postgres;
REVOKE app_admin_role_operator FROM postgres;
