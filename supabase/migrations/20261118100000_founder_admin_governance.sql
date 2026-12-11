-- Migration 2: founding-admin slots, controlled bootstrap, and role governance.
-- Suspension and account deletion operations remain explicitly out of scope.

DO $migration_roles$
DECLARE
  v_role text;
  v_role_oid oid;
  v_existing record;
BEGIN
  FOREACH v_role IN ARRAY ARRAY[
    'app_founder_bootstrap_operator',
    'app_admin_governance_operator'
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

GRANT app_founder_bootstrap_operator TO postgres WITH SET TRUE;
GRANT app_admin_governance_operator TO postgres WITH SET TRUE;
GRANT app_private_owner TO postgres WITH SET TRUE;

DO $migration_role_membership$
DECLARE
  v_role text;
BEGIN
  FOREACH v_role IN ARRAY ARRAY[
    'app_founder_bootstrap_operator',
    'app_admin_governance_operator'
  ] LOOP
    IF NOT pg_catalog.pg_has_role(CURRENT_USER, v_role, 'SET') THEN
      RAISE EXCEPTION 'Migration principal cannot SET ROLE to %; refusing ownership workaround', v_role;
    END IF;
  END LOOP;
END;
$migration_role_membership$;

SET ROLE app_private_owner;

CREATE TYPE app_private.founder_admin_removal_status AS ENUM (
  'pending',
  'blocked',
  'completed'
);
REVOKE ALL ON TYPE app_private.founder_admin_removal_status
  FROM PUBLIC, anon, authenticated, service_role;
GRANT USAGE ON TYPE app_private.founder_admin_removal_status
  TO app_private_owner, app_admin_governance_operator;

RESET ROLE;

CREATE TABLE app_private.founding_admin_slots (
  slot_no smallint PRIMARY KEY CHECK (slot_no BETWEEN 1 AND 3),
  founder_user_id uuid UNIQUE REFERENCES auth.users(id) ON DELETE SET NULL,
  assigned_at timestamptz,
  CONSTRAINT founding_admin_slot_assignment_time CHECK (
    founder_user_id IS NULL OR assigned_at IS NOT NULL
  )
);
ALTER TABLE app_private.founding_admin_slots OWNER TO app_private_owner;

SET ROLE app_private_owner;
INSERT INTO app_private.founding_admin_slots (slot_no) VALUES (1), (2), (3);

CREATE TABLE app_private.founding_admin_bootstrap_state (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
  completed_at timestamptz NOT NULL,
  executed_by text NOT NULL CHECK (pg_catalog.char_length(pg_catalog.btrim(executed_by)) > 0)
);

CREATE TABLE app_private.founder_admin_removal_requests (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  target_user_id uuid REFERENCES app_private.profiles(id) ON DELETE SET NULL,
  target_slot_no smallint NOT NULL REFERENCES app_private.founding_admin_slots(slot_no) ON DELETE RESTRICT,
  initiator_user_id uuid REFERENCES app_private.profiles(id) ON DELETE SET NULL,
  initiator_slot_no smallint NOT NULL REFERENCES app_private.founding_admin_slots(slot_no) ON DELETE RESTRICT,
  status app_private.founder_admin_removal_status NOT NULL,
  initiated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  blocked_at timestamptz,
  completed_at timestamptz,
  CONSTRAINT founder_removal_request_state_valid CHECK (
    (status = 'pending' AND blocked_at IS NULL AND completed_at IS NULL)
    OR (status = 'blocked' AND blocked_at IS NOT NULL AND completed_at IS NULL)
    OR (status = 'completed' AND blocked_at IS NULL AND completed_at IS NOT NULL)
  ),
  CONSTRAINT founder_removal_target_not_initiator CHECK (
    target_slot_no <> initiator_slot_no
  )
);

CREATE UNIQUE INDEX founder_admin_one_pending_removal_per_slot_idx
  ON app_private.founder_admin_removal_requests (target_slot_no)
  WHERE status = 'pending';
CREATE INDEX founder_admin_removal_requests_created_idx
  ON app_private.founder_admin_removal_requests (initiated_at DESC);

CREATE TABLE app_private.founder_admin_removal_approvals (
  request_id uuid NOT NULL REFERENCES app_private.founder_admin_removal_requests(id) ON DELETE CASCADE,
  approver_slot_no smallint NOT NULL REFERENCES app_private.founding_admin_slots(slot_no) ON DELETE RESTRICT,
  approver_user_id uuid REFERENCES app_private.profiles(id) ON DELETE SET NULL,
  approved_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  PRIMARY KEY (request_id, approver_slot_no)
);
CREATE INDEX founder_admin_removal_approvals_actor_idx
  ON app_private.founder_admin_removal_approvals (approver_user_id, approved_at DESC);

ALTER TABLE app_private.founding_admin_slots ENABLE ROW LEVEL SECURITY;
ALTER TABLE app_private.founding_admin_slots FORCE ROW LEVEL SECURITY;
ALTER TABLE app_private.founding_admin_bootstrap_state ENABLE ROW LEVEL SECURITY;
ALTER TABLE app_private.founding_admin_bootstrap_state FORCE ROW LEVEL SECURITY;
ALTER TABLE app_private.founder_admin_removal_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE app_private.founder_admin_removal_requests FORCE ROW LEVEL SECURITY;
ALTER TABLE app_private.founder_admin_removal_approvals ENABLE ROW LEVEL SECURITY;
ALTER TABLE app_private.founder_admin_removal_approvals FORCE ROW LEVEL SECURITY;

CREATE POLICY founding_slots_bootstrap_select
  ON app_private.founding_admin_slots
  FOR SELECT TO app_founder_bootstrap_operator
  USING (CURRENT_USER = 'app_founder_bootstrap_operator');
CREATE POLICY founding_slots_bootstrap_assign
  ON app_private.founding_admin_slots
  FOR UPDATE TO app_founder_bootstrap_operator
  USING (
    CURRENT_USER = 'app_founder_bootstrap_operator'
    AND founder_user_id IS NULL
    AND assigned_at IS NULL
  )
  WITH CHECK (
    CURRENT_USER = 'app_founder_bootstrap_operator'
    AND founder_user_id IS NOT NULL
    AND assigned_at IS NOT NULL
  );
CREATE POLICY founding_slots_governance_select
  ON app_private.founding_admin_slots
  FOR SELECT TO app_admin_governance_operator
  USING (CURRENT_USER = 'app_admin_governance_operator');

CREATE POLICY profiles_bootstrap_select
  ON app_private.profiles
  FOR SELECT TO app_founder_bootstrap_operator
  USING (CURRENT_USER = 'app_founder_bootstrap_operator');
CREATE POLICY user_roles_bootstrap_select
  ON app_private.user_roles
  FOR SELECT TO app_founder_bootstrap_operator
  USING (CURRENT_USER = 'app_founder_bootstrap_operator');
CREATE POLICY user_roles_bootstrap_insert
  ON app_private.user_roles
  FOR INSERT TO app_founder_bootstrap_operator
  WITH CHECK (
    CURRENT_USER = 'app_founder_bootstrap_operator'
    AND role = 'administrator'
    AND grant_source = 'founder_bootstrap'
    AND granted_by IS NULL
    AND revoked_at IS NULL
    AND revoked_by IS NULL
  );

CREATE POLICY bootstrap_state_operator_select
  ON app_private.founding_admin_bootstrap_state
  FOR SELECT TO app_founder_bootstrap_operator
  USING (CURRENT_USER = 'app_founder_bootstrap_operator');
CREATE POLICY bootstrap_state_operator_insert
  ON app_private.founding_admin_bootstrap_state
  FOR INSERT TO app_founder_bootstrap_operator
  WITH CHECK (
    CURRENT_USER = 'app_founder_bootstrap_operator'
    AND singleton
    AND executed_by = SESSION_USER
  );

CREATE POLICY removal_requests_governance_select
  ON app_private.founder_admin_removal_requests
  FOR SELECT TO app_admin_governance_operator
  USING (CURRENT_USER = 'app_admin_governance_operator');
CREATE POLICY removal_requests_governance_insert
  ON app_private.founder_admin_removal_requests
  FOR INSERT TO app_admin_governance_operator
  WITH CHECK (
    CURRENT_USER = 'app_admin_governance_operator'
    AND initiator_user_id = app_private.request_subject()
    AND status IN ('pending', 'blocked')
  );
CREATE POLICY removal_requests_governance_update
  ON app_private.founder_admin_removal_requests
  FOR UPDATE TO app_admin_governance_operator
  USING (CURRENT_USER = 'app_admin_governance_operator' AND status = 'pending')
  WITH CHECK (
    CURRENT_USER = 'app_admin_governance_operator'
    AND status IN ('blocked', 'completed')
  );

CREATE POLICY removal_approvals_governance_select
  ON app_private.founder_admin_removal_approvals
  FOR SELECT TO app_admin_governance_operator
  USING (CURRENT_USER = 'app_admin_governance_operator');
CREATE POLICY removal_approvals_governance_insert
  ON app_private.founder_admin_removal_approvals
  FOR INSERT TO app_admin_governance_operator
  WITH CHECK (
    CURRENT_USER = 'app_admin_governance_operator'
    AND approver_user_id = app_private.request_subject()
  );

CREATE POLICY profiles_governance_select
  ON app_private.profiles
  FOR SELECT TO app_admin_governance_operator
  USING (CURRENT_USER = 'app_admin_governance_operator');
CREATE POLICY user_roles_governance_select
  ON app_private.user_roles
  FOR SELECT TO app_admin_governance_operator
  USING (CURRENT_USER = 'app_admin_governance_operator');
CREATE POLICY user_roles_governance_insert
  ON app_private.user_roles
  FOR INSERT TO app_admin_governance_operator
  WITH CHECK (
    CURRENT_USER = 'app_admin_governance_operator'
    AND role = 'administrator'
    AND grant_source IN (
      'founding_admin_appointment',
      'administrator_grant',
      'administrator_restoration'
    )
    AND granted_by = app_private.request_subject()
    AND revoked_at IS NULL
    AND revoked_by IS NULL
  );
CREATE POLICY user_roles_governance_revoke
  ON app_private.user_roles
  FOR UPDATE TO app_admin_governance_operator
  USING (
    CURRENT_USER = 'app_admin_governance_operator'
    AND role = 'administrator'
    AND revoked_at IS NULL
  )
  WITH CHECK (
    CURRENT_USER = 'app_admin_governance_operator'
    AND role = 'administrator'
    AND revoked_at IS NOT NULL
    AND revoked_by = app_private.request_subject()
  );

CREATE POLICY audit_founder_bootstrap_insert
  ON app_private.admin_audit_log
  FOR INSERT TO app_founder_bootstrap_operator
  WITH CHECK (
    CURRENT_USER = 'app_founder_bootstrap_operator'
    AND action = 'founding_admin_bootstrap_completed'
    AND target_table = 'founding_admin_slots'
    AND actor_id IS NULL
    AND actor_name_snapshot = 'trusted_database_operator'
  );
CREATE POLICY audit_admin_governance_insert
  ON app_private.admin_audit_log
  FOR INSERT TO app_admin_governance_operator
  WITH CHECK (
    CURRENT_USER = 'app_admin_governance_operator'
    AND action IN (
      'administrator_role_granted',
      'administrator_role_revoked',
      'administrator_role_restored',
      'founding_admin_removal_initiated',
      'founding_admin_removal_approved',
      'founding_admin_removal_blocked',
      'founding_admin_role_revoked'
    )
    AND actor_id = app_private.request_subject()
  );

REVOKE ALL ON ALL TABLES IN SCHEMA app_private
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA app_private
  FROM PUBLIC, anon, authenticated, service_role;

GRANT USAGE ON SCHEMA app_private TO app_founder_bootstrap_operator, app_admin_governance_operator;
GRANT EXECUTE ON FUNCTION app_private.request_subject() TO app_admin_governance_operator;
GRANT EXECUTE ON FUNCTION app_private.request_role() TO app_admin_governance_operator;

GRANT SELECT ON app_private.founding_admin_slots TO app_founder_bootstrap_operator, app_admin_governance_operator;
GRANT UPDATE (founder_user_id, assigned_at)
  ON app_private.founding_admin_slots TO app_founder_bootstrap_operator;
GRANT SELECT (singleton, completed_at, executed_by)
  ON app_private.founding_admin_bootstrap_state TO app_founder_bootstrap_operator;
GRANT INSERT (singleton, completed_at, executed_by)
  ON app_private.founding_admin_bootstrap_state TO app_founder_bootstrap_operator;
GRANT SELECT (id, status)
  ON app_private.profiles TO app_founder_bootstrap_operator;
GRANT SELECT (user_id, role, revoked_at)
  ON app_private.user_roles TO app_founder_bootstrap_operator;
GRANT INSERT (user_id, role, granted_by, grant_source)
  ON app_private.user_roles TO app_founder_bootstrap_operator;
GRANT INSERT (actor_name_snapshot, action, target_table, changed_fields, after_data)
  ON app_private.admin_audit_log TO app_founder_bootstrap_operator;

GRANT SELECT (id, status, display_name)
  ON app_private.profiles TO app_admin_governance_operator;
GRANT SELECT (id, user_id, role, granted_at, grant_source, revoked_at, revoked_by)
  ON app_private.user_roles TO app_admin_governance_operator;
GRANT INSERT (user_id, role, granted_by, grant_source)
  ON app_private.user_roles TO app_admin_governance_operator;
GRANT UPDATE (revoked_at, revoked_by)
  ON app_private.user_roles TO app_admin_governance_operator;
GRANT INSERT (actor_id, action, target_table, target_id, changed_fields, before_data, after_data, request_id)
  ON app_private.admin_audit_log TO app_admin_governance_operator;
GRANT SELECT ON app_private.founder_admin_removal_requests,
                app_private.founder_admin_removal_approvals
  TO app_admin_governance_operator;
GRANT INSERT (id, target_user_id, target_slot_no, initiator_user_id, initiator_slot_no, status, blocked_at)
  ON app_private.founder_admin_removal_requests TO app_admin_governance_operator;
GRANT UPDATE (status, blocked_at, completed_at)
  ON app_private.founder_admin_removal_requests TO app_admin_governance_operator;
GRANT INSERT (request_id, approver_slot_no, approver_user_id)
  ON app_private.founder_admin_removal_approvals TO app_admin_governance_operator;

GRANT CREATE ON SCHEMA app_private TO app_founder_bootstrap_operator;
SET ROLE app_founder_bootstrap_operator;

CREATE FUNCTION app_private.bootstrap_founding_administrators(
  p_founder_one uuid,
  p_founder_two uuid,
  p_founder_three uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_founders uuid[] := ARRAY[p_founder_one, p_founder_two, p_founder_three];
  v_slot smallint;
  v_user_id uuid;
BEGIN
  IF SESSION_USER <> 'postgres' THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Trusted database operator required';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(1212698948, 1);

  IF EXISTS (SELECT 1 FROM app_private.founding_admin_bootstrap_state WHERE singleton) THEN
    RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Founding administrator bootstrap is permanently complete';
  END IF;

  IF p_founder_one IS NULL OR p_founder_two IS NULL OR p_founder_three IS NULL
     OR p_founder_one = p_founder_two
     OR p_founder_one = p_founder_three
     OR p_founder_two = p_founder_three THEN
    RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Exactly three distinct Auth user UUIDs are required';
  END IF;

  IF (SELECT pg_catalog.count(*) FROM app_private.founding_admin_slots) <> 3
     OR EXISTS (
       SELECT 1 FROM app_private.founding_admin_slots
        WHERE founder_user_id IS NOT NULL OR assigned_at IS NOT NULL
     ) THEN
    RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Founding administrator slots are not in the initial vacant state';
  END IF;

  IF EXISTS (
    SELECT 1
      FROM app_private.profiles AS p
     WHERE p.id = ANY (v_founders)
       AND p.status <> 'active'
  ) OR (SELECT pg_catalog.count(*) FROM app_private.profiles WHERE id = ANY (v_founders)) <> 3 THEN
    RAISE EXCEPTION USING ERRCODE = '23503', MESSAGE = 'Every founder must be an active provisioned Auth user';
  END IF;

  IF EXISTS (
    SELECT 1
      FROM pg_catalog.unnest(v_founders) AS candidate(user_id)
     WHERE NOT EXISTS (
       SELECT 1 FROM app_private.user_roles AS r
        WHERE r.user_id = candidate.user_id
          AND r.role = 'registered_user'
          AND r.revoked_at IS NULL
     )
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23503', MESSAGE = 'Every founder must have the provisioned registered-user role';
  END IF;

  IF EXISTS (
    SELECT 1
      FROM app_private.user_roles AS r
     WHERE r.role = 'administrator'
       AND r.revoked_at IS NULL
  ) THEN
    RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Unexpected active administrator exists before founding bootstrap';
  END IF;

  FOR v_slot, v_user_id IN
    SELECT assignment.slot_no, assignment.founder_id
      FROM (VALUES
        (1::smallint, v_founders[1]),
        (2::smallint, v_founders[2]),
        (3::smallint, v_founders[3])
      ) AS assignment(slot_no, founder_id)
     ORDER BY assignment.slot_no
  LOOP
    UPDATE app_private.founding_admin_slots
       SET founder_user_id = v_user_id,
           assigned_at = pg_catalog.clock_timestamp()
     WHERE slot_no = v_slot
       AND founder_user_id IS NULL
       AND assigned_at IS NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Could not assign a vacant founding administrator slot';
    END IF;

    INSERT INTO app_private.user_roles (user_id, role, granted_by, grant_source)
    VALUES (v_user_id, 'administrator', NULL, 'founder_bootstrap');
  END LOOP;

  INSERT INTO app_private.admin_audit_log (
    actor_name_snapshot,
    action,
    target_table,
    changed_fields,
    after_data
  ) VALUES (
    'trusted_database_operator',
    'founding_admin_bootstrap_completed',
    'founding_admin_slots',
    ARRAY['three_designations', 'administrator_grants', 'bootstrap_completion'],
    pg_catalog.jsonb_build_object('founder_slot_count', 3, 'administrator_grant_count', 3)
  );

  INSERT INTO app_private.founding_admin_bootstrap_state (singleton, completed_at, executed_by)
  VALUES (true, pg_catalog.clock_timestamp(), SESSION_USER);
END;
$function$;

REVOKE ALL ON FUNCTION app_private.bootstrap_founding_administrators(uuid, uuid, uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION app_private.bootstrap_founding_administrators(uuid, uuid, uuid)
  TO postgres;
RESET ROLE;
REVOKE CREATE ON SCHEMA app_private FROM app_founder_bootstrap_operator;

GRANT CREATE ON SCHEMA app_private TO app_admin_governance_operator;
SET ROLE app_admin_governance_operator;

CREATE FUNCTION app_private.appoint_ordinary_administrator(
  p_actor_id uuid,
  p_target_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF app_private.request_role() IS DISTINCT FROM 'authenticated'
     OR p_actor_id IS DISTINCT FROM app_private.request_subject() THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authenticated actor identity required';
  END IF;
  PERFORM pg_catalog.pg_advisory_xact_lock(1212698948, 1);

  IF NOT EXISTS (
    SELECT 1
      FROM app_private.founding_admin_slots AS s
      JOIN app_private.profiles AS p ON p.id = s.founder_user_id
      JOIN app_private.user_roles AS r ON r.user_id = p.id
     WHERE s.founder_user_id = p_actor_id
       AND p.status = 'active'
       AND r.role = 'administrator'
       AND r.revoked_at IS NULL
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Active founding administrator authorization required';
  END IF;

  IF p_target_id IS NULL OR p_target_id = p_actor_id
     OR EXISTS (SELECT 1 FROM app_private.founding_admin_slots WHERE founder_user_id = p_target_id) THEN
    RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Target must be an ordinary non-founder account';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM app_private.profiles WHERE id = p_target_id AND status = 'active'
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Target must have an active account';
  END IF;
  IF EXISTS (
    SELECT 1 FROM app_private.user_roles
     WHERE user_id = p_target_id AND role = 'administrator' AND revoked_at IS NULL
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'Target already has active administrator privileges';
  END IF;

  INSERT INTO app_private.user_roles (user_id, role, granted_by, grant_source)
  VALUES (p_target_id, 'administrator', p_actor_id, 'founding_admin_appointment');

  INSERT INTO app_private.admin_audit_log (
    actor_id, action, target_table, target_id, changed_fields, before_data, after_data
  ) VALUES (
    p_actor_id, 'administrator_role_granted', 'user_roles', p_target_id,
    ARRAY['role', 'grant_source'],
    pg_catalog.jsonb_build_object('administrator_active', false),
    pg_catalog.jsonb_build_object('administrator_active', true, 'grant_source', 'founding_admin_appointment')
  );
END;
$function$;

CREATE FUNCTION app_private.revoke_ordinary_administrator(
  p_actor_id uuid,
  p_target_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_active_administrators bigint;
BEGIN
  IF app_private.request_role() IS DISTINCT FROM 'authenticated'
     OR p_actor_id IS DISTINCT FROM app_private.request_subject() THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authenticated actor identity required';
  END IF;
  PERFORM pg_catalog.pg_advisory_xact_lock(1212698948, 1);

  IF NOT EXISTS (
    SELECT 1
      FROM app_private.founding_admin_slots AS s
      JOIN app_private.profiles AS p ON p.id = s.founder_user_id
      JOIN app_private.user_roles AS r ON r.user_id = p.id
     WHERE s.founder_user_id = p_actor_id
       AND p.status = 'active'
       AND r.role = 'administrator'
       AND r.revoked_at IS NULL
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Active founding administrator authorization required';
  END IF;
  IF p_target_id IS NULL OR p_target_id = p_actor_id
     OR EXISTS (SELECT 1 FROM app_private.founding_admin_slots WHERE founder_user_id = p_target_id) THEN
    RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Target must be an ordinary non-founder account';
  END IF;

  PERFORM 1 FROM app_private.user_roles
   WHERE user_id = p_target_id AND role = 'administrator' AND revoked_at IS NULL
   FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Active administrator grant not found';
  END IF;

  SELECT pg_catalog.count(*) INTO v_active_administrators
    FROM app_private.profiles AS p
    JOIN app_private.user_roles AS r ON r.user_id = p.id
   WHERE p.status = 'active' AND r.role = 'administrator' AND r.revoked_at IS NULL;
  IF EXISTS (SELECT 1 FROM app_private.profiles WHERE id = p_target_id AND status = 'active')
     AND v_active_administrators <= 1 THEN
    RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Cannot remove the last active administrator';
  END IF;

  UPDATE app_private.user_roles
     SET revoked_at = pg_catalog.clock_timestamp(), revoked_by = p_actor_id
   WHERE user_id = p_target_id AND role = 'administrator' AND revoked_at IS NULL;

  INSERT INTO app_private.admin_audit_log (
    actor_id, action, target_table, target_id, changed_fields, before_data, after_data
  ) VALUES (
    p_actor_id, 'administrator_role_revoked', 'user_roles', p_target_id,
    ARRAY['revoked_at', 'revoked_by'],
    pg_catalog.jsonb_build_object('administrator_active', true),
    pg_catalog.jsonb_build_object('administrator_active', false)
  );
END;
$function$;

CREATE FUNCTION app_private.restore_administrator(
  p_actor_id uuid,
  p_target_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF app_private.request_role() IS DISTINCT FROM 'authenticated'
     OR p_actor_id IS DISTINCT FROM app_private.request_subject() THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authenticated actor identity required';
  END IF;
  PERFORM pg_catalog.pg_advisory_xact_lock(1212698948, 1);

  IF NOT EXISTS (
    SELECT 1
      FROM app_private.founding_admin_slots AS s
      JOIN app_private.profiles AS p ON p.id = s.founder_user_id
      JOIN app_private.user_roles AS r ON r.user_id = p.id
     WHERE s.founder_user_id = p_actor_id
       AND p.status = 'active'
       AND r.role = 'administrator'
       AND r.revoked_at IS NULL
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Active founding administrator authorization required';
  END IF;
  IF p_target_id IS NULL
     OR NOT EXISTS (SELECT 1 FROM app_private.profiles WHERE id = p_target_id AND status = 'active') THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Target must have an active account';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM app_private.user_roles
     WHERE user_id = p_target_id AND role = 'administrator' AND revoked_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Previously revoked administrator grant not found';
  END IF;
  IF EXISTS (
    SELECT 1 FROM app_private.user_roles
     WHERE user_id = p_target_id AND role = 'administrator' AND revoked_at IS NULL
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'Target already has active administrator privileges';
  END IF;

  INSERT INTO app_private.user_roles (user_id, role, granted_by, grant_source)
  VALUES (p_target_id, 'administrator', p_actor_id, 'administrator_restoration');
  INSERT INTO app_private.admin_audit_log (
    actor_id, action, target_table, target_id, changed_fields, before_data, after_data
  ) VALUES (
    p_actor_id, 'administrator_role_restored', 'user_roles', p_target_id,
    ARRAY['role', 'grant_source'],
    pg_catalog.jsonb_build_object('administrator_active', false),
    pg_catalog.jsonb_build_object('administrator_active', true, 'grant_source', 'administrator_restoration')
  );
END;
$function$;

CREATE FUNCTION app_private.initiate_founder_admin_removal(
  p_actor_id uuid,
  p_target_id uuid
)
RETURNS TABLE (request_id uuid, request_status text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor_slot smallint;
  v_target_slot smallint;
  v_active_other_founders integer;
  v_status app_private.founder_admin_removal_status;
  v_request_id uuid;
BEGIN
  IF app_private.request_role() IS DISTINCT FROM 'authenticated'
     OR p_actor_id IS DISTINCT FROM app_private.request_subject() THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authenticated actor identity required';
  END IF;
  PERFORM pg_catalog.pg_advisory_xact_lock(1212698948, 1);

  SELECT s.slot_no INTO v_actor_slot
    FROM app_private.founding_admin_slots AS s
    JOIN app_private.profiles AS p ON p.id = s.founder_user_id
    JOIN app_private.user_roles AS r ON r.user_id = p.id
   WHERE s.founder_user_id = p_actor_id
     AND p.status = 'active'
     AND r.role = 'administrator'
     AND r.revoked_at IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Active founding administrator authorization required';
  END IF;

  SELECT s.slot_no INTO v_target_slot
    FROM app_private.founding_admin_slots AS s
   WHERE s.founder_user_id = p_target_id;
  IF NOT FOUND OR p_target_id = p_actor_id THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'An active founder cannot initiate removal of themself or a non-founder';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM app_private.user_roles
     WHERE user_id = p_target_id AND role = 'administrator' AND revoked_at IS NULL
  ) THEN
    RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Founder has no active administrator grant to remove';
  END IF;

  SELECT pg_catalog.count(*)::integer INTO v_active_other_founders
    FROM app_private.founding_admin_slots AS s
    JOIN app_private.profiles AS p ON p.id = s.founder_user_id
    JOIN app_private.user_roles AS r ON r.user_id = p.id
   WHERE s.slot_no <> v_target_slot
     AND p.status = 'active'
     AND r.role = 'administrator'
     AND r.revoked_at IS NULL;

  v_status := CASE WHEN v_active_other_founders = 2
                   THEN 'pending'::app_private.founder_admin_removal_status
                   ELSE 'blocked'::app_private.founder_admin_removal_status
              END;
  INSERT INTO app_private.founder_admin_removal_requests (
    target_user_id, target_slot_no, initiator_user_id, initiator_slot_no,
    status, blocked_at
  ) VALUES (
    p_target_id, v_target_slot, p_actor_id, v_actor_slot,
    v_status,
    CASE WHEN v_status = 'blocked' THEN pg_catalog.clock_timestamp() END
  ) RETURNING id INTO v_request_id;

  INSERT INTO app_private.admin_audit_log (
    actor_id, action, target_table, target_id, changed_fields, after_data, request_id
  ) VALUES (
    p_actor_id, 'founding_admin_removal_initiated', 'founding_admin_slots', p_target_id,
    ARRAY['removal_request'],
    pg_catalog.jsonb_build_object('target_slot_no', v_target_slot, 'initiator_slot_no', v_actor_slot),
    v_request_id
  );

  IF v_status = 'blocked' THEN
    INSERT INTO app_private.admin_audit_log (
      actor_id, action, target_table, target_id, changed_fields, after_data, request_id
    ) VALUES (
      p_actor_id, 'founding_admin_removal_blocked', 'founding_admin_slots', p_target_id,
      ARRAY['status'],
      pg_catalog.jsonb_build_object('status', 'blocked', 'reason', 'required_founder_unavailable'),
      v_request_id
    );
  END IF;

  request_id := v_request_id;
  request_status := v_status::text;
  RETURN NEXT;
END;
$function$;

CREATE FUNCTION app_private.approve_founder_admin_removal(
  p_actor_id uuid,
  p_request_id uuid
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_request app_private.founder_admin_removal_requests%ROWTYPE;
  v_actor_slot smallint;
  v_target_status app_private.account_status;
  v_active_administrators bigint;
  v_active_other_founders integer;
  v_approval_count integer;
BEGIN
  IF app_private.request_role() IS DISTINCT FROM 'authenticated'
     OR p_actor_id IS DISTINCT FROM app_private.request_subject() THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authenticated actor identity required';
  END IF;
  PERFORM pg_catalog.pg_advisory_xact_lock(1212698948, 1);

  SELECT * INTO v_request
    FROM app_private.founder_admin_removal_requests
   WHERE id = p_request_id
   FOR UPDATE;
  IF NOT FOUND OR v_request.status <> 'pending' THEN
    RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Pending founder removal request not found';
  END IF;

  SELECT s.slot_no INTO v_actor_slot
    FROM app_private.founding_admin_slots AS s
    JOIN app_private.profiles AS p ON p.id = s.founder_user_id
    JOIN app_private.user_roles AS r ON r.user_id = p.id
   WHERE s.founder_user_id = p_actor_id
     AND p.status = 'active'
     AND r.role = 'administrator'
     AND r.revoked_at IS NULL;
  IF NOT FOUND OR v_actor_slot = v_request.target_slot_no THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Only an active administrator-founder other than the target may approve';
  END IF;

  SELECT pg_catalog.count(*)::integer INTO v_active_other_founders
    FROM app_private.founding_admin_slots AS s
    JOIN app_private.profiles AS p ON p.id = s.founder_user_id
    JOIN app_private.user_roles AS r ON r.user_id = p.id
   WHERE s.slot_no <> v_request.target_slot_no
     AND p.status = 'active'
     AND r.role = 'administrator'
     AND r.revoked_at IS NULL;

  SELECT p.status INTO v_target_status
    FROM app_private.profiles AS p
   WHERE p.id = v_request.target_user_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Founder account is no longer available';
  END IF;

  IF v_active_other_founders <> 2 THEN
    UPDATE app_private.founder_admin_removal_requests
       SET status = 'blocked', blocked_at = pg_catalog.clock_timestamp()
     WHERE id = p_request_id;
    INSERT INTO app_private.admin_audit_log (
      actor_id, action, target_table, target_id, changed_fields, after_data, request_id
    ) VALUES (
      p_actor_id, 'founding_admin_removal_blocked', 'founding_admin_slots', v_request.target_user_id,
      ARRAY['status'],
      pg_catalog.jsonb_build_object('status', 'blocked', 'reason', 'required_founder_unavailable'),
      p_request_id
    );
    RETURN 'blocked';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM app_private.founding_admin_slots AS s
     WHERE s.slot_no = v_actor_slot AND s.slot_no <> v_request.target_slot_no
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Approver is not one of the two required founders';
  END IF;

  INSERT INTO app_private.founder_admin_removal_approvals (
    request_id, approver_slot_no, approver_user_id
  ) VALUES (p_request_id, v_actor_slot, p_actor_id);

  INSERT INTO app_private.admin_audit_log (
    actor_id, action, target_table, target_id, changed_fields, after_data, request_id
  ) VALUES (
    p_actor_id, 'founding_admin_removal_approved', 'founding_admin_slots', v_request.target_user_id,
    ARRAY['approval'],
    pg_catalog.jsonb_build_object('approver_slot_no', v_actor_slot),
    p_request_id
  );

  SELECT pg_catalog.count(*)::integer INTO v_approval_count
    FROM app_private.founder_admin_removal_approvals
   WHERE request_id = p_request_id;

  IF v_approval_count < 2 THEN
    RETURN 'pending';
  END IF;

  SELECT pg_catalog.count(*) INTO v_active_administrators
    FROM app_private.profiles AS p
    JOIN app_private.user_roles AS r ON r.user_id = p.id
   WHERE p.status = 'active'
     AND r.role = 'administrator'
     AND r.revoked_at IS NULL;
  IF v_target_status = 'active' AND v_active_administrators <= 1 THEN
    RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Cannot remove the last active administrator';
  END IF;

  UPDATE app_private.user_roles
     SET revoked_at = pg_catalog.clock_timestamp(), revoked_by = p_actor_id
   WHERE user_id = v_request.target_user_id
     AND role = 'administrator'
     AND revoked_at IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Founder administrator grant is no longer active';
  END IF;

  UPDATE app_private.founder_admin_removal_requests
     SET status = 'completed', completed_at = pg_catalog.clock_timestamp()
   WHERE id = p_request_id;

  INSERT INTO app_private.admin_audit_log (
    actor_id, action, target_table, target_id, changed_fields, before_data, after_data, request_id
  ) VALUES (
    p_actor_id, 'founding_admin_role_revoked', 'user_roles', v_request.target_user_id,
    ARRAY['revoked_at', 'revoked_by'],
    pg_catalog.jsonb_build_object('administrator_active', true, 'target_slot_no', v_request.target_slot_no),
    pg_catalog.jsonb_build_object('administrator_active', false, 'founder_slot_retained', true),
    p_request_id
  );
  RETURN 'completed';
END;
$function$;

CREATE FUNCTION app_private.list_pending_founder_removals(p_actor_id uuid)
RETURNS TABLE (
  request_id uuid,
  target_slot_no smallint,
  target_display_name text,
  initiator_slot_no smallint,
  initiated_at timestamptz,
  approvals_received integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF app_private.request_role() IS DISTINCT FROM 'authenticated'
     OR p_actor_id IS DISTINCT FROM app_private.request_subject() THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authenticated actor identity required';
  END IF;
  IF NOT EXISTS (
    SELECT 1
      FROM app_private.founding_admin_slots AS s
      JOIN app_private.profiles AS p ON p.id = s.founder_user_id
      JOIN app_private.user_roles AS r ON r.user_id = p.id
     WHERE s.founder_user_id = p_actor_id
       AND p.status = 'active'
       AND r.role = 'administrator'
       AND r.revoked_at IS NULL
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Active founding administrator authorization required';
  END IF;

  RETURN QUERY
  SELECT q.id, q.target_slot_no, p.display_name, q.initiator_slot_no, q.initiated_at,
         (SELECT pg_catalog.count(*)::integer
            FROM app_private.founder_admin_removal_approvals AS a
           WHERE a.request_id = q.id)
    FROM app_private.founder_admin_removal_requests AS q
    JOIN app_private.founding_admin_slots AS target_slot
      ON target_slot.slot_no = q.target_slot_no
    JOIN app_private.profiles AS p ON p.id = q.target_user_id
   WHERE q.status = 'pending'
     AND q.target_slot_no <> (SELECT s.slot_no FROM app_private.founding_admin_slots AS s
                               WHERE s.founder_user_id = p_actor_id);
END;
$function$;

REVOKE ALL ON FUNCTION app_private.appoint_ordinary_administrator(uuid, uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION app_private.revoke_ordinary_administrator(uuid, uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION app_private.restore_administrator(uuid, uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION app_private.initiate_founder_admin_removal(uuid, uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION app_private.approve_founder_admin_removal(uuid, uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION app_private.list_pending_founder_removals(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION app_private.appoint_ordinary_administrator(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION app_private.revoke_ordinary_administrator(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION app_private.restore_administrator(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION app_private.initiate_founder_admin_removal(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION app_private.approve_founder_admin_removal(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION app_private.list_pending_founder_removals(uuid) TO authenticated;
RESET ROLE;
REVOKE CREATE ON SCHEMA app_private FROM app_admin_governance_operator;

CREATE FUNCTION public.appoint_ordinary_administrator(p_target_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE v_subject uuid;
BEGIN
  v_subject := auth.uid();
  IF v_subject IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authentication required';
  END IF;
  PERFORM app_private.appoint_ordinary_administrator(v_subject, p_target_id);
END;
$function$;

CREATE FUNCTION public.revoke_ordinary_administrator(p_target_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE v_subject uuid;
BEGIN
  v_subject := auth.uid();
  IF v_subject IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authentication required';
  END IF;
  PERFORM app_private.revoke_ordinary_administrator(v_subject, p_target_id);
END;
$function$;

CREATE FUNCTION public.restore_administrator(p_target_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE v_subject uuid;
BEGIN
  v_subject := auth.uid();
  IF v_subject IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authentication required';
  END IF;
  PERFORM app_private.restore_administrator(v_subject, p_target_id);
END;
$function$;

CREATE FUNCTION public.initiate_founder_admin_removal(p_target_id uuid)
RETURNS TABLE (request_id uuid, request_status text)
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE v_subject uuid;
BEGIN
  v_subject := auth.uid();
  IF v_subject IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authentication required';
  END IF;
  RETURN QUERY SELECT * FROM app_private.initiate_founder_admin_removal(v_subject, p_target_id);
END;
$function$;

CREATE FUNCTION public.approve_founder_admin_removal(p_request_id uuid)
RETURNS text
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE v_subject uuid;
BEGIN
  v_subject := auth.uid();
  IF v_subject IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authentication required';
  END IF;
  RETURN app_private.approve_founder_admin_removal(v_subject, p_request_id);
END;
$function$;

CREATE FUNCTION public.list_pending_founder_removals()
RETURNS TABLE (
  request_id uuid,
  target_slot_no smallint,
  target_display_name text,
  initiator_slot_no smallint,
  initiated_at timestamptz,
  approvals_received integer
)
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE v_subject uuid;
BEGIN
  v_subject := auth.uid();
  IF v_subject IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authentication required';
  END IF;
  RETURN QUERY SELECT * FROM app_private.list_pending_founder_removals(v_subject);
END;
$function$;

REVOKE ALL ON FUNCTION public.appoint_ordinary_administrator(uuid)
  FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.revoke_ordinary_administrator(uuid)
  FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.restore_administrator(uuid)
  FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.initiate_founder_admin_removal(uuid)
  FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.approve_founder_admin_removal(uuid)
  FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.list_pending_founder_removals()
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.appoint_ordinary_administrator(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.revoke_ordinary_administrator(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.restore_administrator(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.initiate_founder_admin_removal(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.approve_founder_admin_removal(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_pending_founder_removals() TO authenticated;

RESET ROLE;
REVOKE app_founder_bootstrap_operator FROM postgres;
REVOKE app_admin_governance_operator FROM postgres;
REVOKE app_private_owner FROM postgres;
