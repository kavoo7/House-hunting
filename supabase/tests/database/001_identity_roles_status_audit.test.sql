BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT plan(71);

-- Synthetic Auth identities. Hostile metadata is intentionally supplied to
-- prove that role and status values are not accepted from client metadata.
INSERT INTO auth.users (id, email, raw_user_meta_data)
VALUES
  ('11111111-1111-4111-8111-111111111111', 'migration1-a@example.test',
   '{"full_name":"Test Contributor One","role":"administrator","status":"suspended"}'::jsonb),
  ('22222222-2222-4222-8222-222222222222', 'migration1-b@example.test',
   '{"full_name":"Test Contributor Two","app_role":"contributor","account_status":"closed"}'::jsonb);

SELECT has_type('app_private', 'app_role', 'application roles are private');
SELECT has_type('app_private', 'account_status', 'account statuses are private');
SELECT has_table('app_private', 'profiles', 'private profiles table exists');
SELECT has_table('app_private', 'user_roles', 'private role grants table exists');
SELECT has_table('app_private', 'admin_audit_log', 'private audit table exists');

SELECT ok((SELECT c.relrowsecurity AND c.relforcerowsecurity
             FROM pg_catalog.pg_class AS c
             JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
            WHERE n.nspname = 'app_private' AND c.relname = 'profiles'),
          'profiles has RLS enabled and forced');
SELECT ok((SELECT c.relrowsecurity AND c.relforcerowsecurity
             FROM pg_catalog.pg_class AS c
             JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
            WHERE n.nspname = 'app_private' AND c.relname = 'user_roles'),
          'user_roles has RLS enabled and forced');
SELECT ok((SELECT c.relrowsecurity AND c.relforcerowsecurity
             FROM pg_catalog.pg_class AS c
             JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
            WHERE n.nspname = 'app_private' AND c.relname = 'admin_audit_log'),
          'audit has RLS enabled and forced');

SELECT is((SELECT c.relowner::regrole::text FROM pg_catalog.pg_class AS c
            JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
           WHERE n.nspname = 'app_private' AND c.relname = 'profiles'),
          'app_private_owner', 'profile table owner is dedicated NOLOGIN role');
SELECT is((SELECT c.relowner::regrole::text FROM pg_catalog.pg_class AS c
            JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
           WHERE n.nspname = 'app_private' AND c.relname = 'user_roles'),
          'app_private_owner', 'role table owner is dedicated NOLOGIN role');
SELECT is((SELECT c.relowner::regrole::text FROM pg_catalog.pg_class AS c
            JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
           WHERE n.nspname = 'app_private' AND c.relname = 'admin_audit_log'),
          'app_private_owner', 'audit table owner is dedicated NOLOGIN role');

SELECT ok((SELECT pg_catalog.bool_and(
                    NOT r.rolsuper
                AND NOT r.rolcreatedb
                AND NOT r.rolcreaterole
                AND NOT r.rolreplication
                AND NOT r.rolcanlogin
                AND NOT r.rolinherit
                AND NOT r.rolbypassrls)
             FROM pg_catalog.pg_roles AS r
            WHERE r.rolname IN ('app_private_owner', 'app_profile_provisioner',
                                'app_identity_reader', 'app_admin_role_operator')),
          'all private owner roles have no privileged attributes');

-- Negative guard fixtures are non-login test roles created in this test's
-- transaction and rolled back below. They do not alter application roles.
CREATE ROLE migration1_test_unsafe_login LOGIN;
CREATE ROLE migration1_test_unsafe_inherit NOLOGIN INHERIT;
CREATE ROLE migration1_test_unexpected_owner NOLOGIN NOINHERIT;
CREATE ROLE migration1_test_unexpected_member NOLOGIN NOINHERIT;
GRANT migration1_test_unexpected_owner TO migration1_test_unexpected_member;
CREATE ROLE migration1_test_outgoing_member NOLOGIN NOINHERIT;
CREATE ROLE migration1_test_outgoing_target NOLOGIN NOINHERIT;
GRANT migration1_test_outgoing_target TO migration1_test_outgoing_member;

CREATE FUNCTION pg_temp.migration1_owner_role_is_safe(p_role name)
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = ''
AS $function$
  SELECT NOT (
           r.rolsuper OR r.rolcreatedb OR r.rolcreaterole OR r.rolreplication
           OR r.rolcanlogin OR r.rolinherit OR r.rolbypassrls
         )
     AND NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_auth_members AS m
        WHERE m.roleid = r.oid
          AND (m.member <> (SELECT oid FROM pg_catalog.pg_roles WHERE rolname = CURRENT_USER)
               OR m.set_option OR m.inherit_option)
     )
     AND NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_auth_members AS m WHERE m.member = r.oid
     )
    FROM pg_catalog.pg_roles AS r
   WHERE r.rolname = p_role
$function$;

SELECT ok(NOT pg_temp.migration1_owner_role_is_safe('migration1_test_unsafe_login'),
          'role-safety predicate rejects an existing LOGIN role');
SELECT ok(NOT pg_temp.migration1_owner_role_is_safe('migration1_test_unsafe_inherit'),
          'role-safety predicate rejects an existing INHERIT role');
SELECT ok(NOT pg_temp.migration1_owner_role_is_safe('migration1_test_unexpected_owner'),
          'role-safety predicate rejects an unexpected incoming role member');
SELECT ok(NOT pg_temp.migration1_owner_role_is_safe('migration1_test_outgoing_member'),
          'role-safety predicate rejects an outgoing role membership');

SELECT ok(NOT pg_catalog.pg_has_role('authenticated', 'app_admin_role_operator', 'MEMBER'),
          'authenticated is not a member of a function-owner role');
SELECT ok(NOT pg_catalog.pg_has_role('service_role', 'app_admin_role_operator', 'MEMBER'),
          'service_role is not a member of a function-owner role');
SELECT ok(NOT pg_catalog.pg_has_role('postgres', 'app_private_owner', 'SET'),
          'temporary migration SET membership is revoked');
SELECT ok(NOT pg_catalog.pg_has_role('authenticated', 'app_private_owner', 'MEMBER')
          AND NOT pg_catalog.pg_has_role('anon', 'app_private_owner', 'MEMBER')
          AND NOT pg_catalog.pg_has_role('service_role', 'app_private_owner', 'MEMBER'),
          'no API or service role is a member of the private owner role');
SELECT ok(NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members AS m
            WHERE m.roleid IN (
              SELECT oid FROM pg_catalog.pg_roles
              WHERE rolname IN ('app_private_owner', 'app_profile_provisioner',
                                'app_identity_reader', 'app_admin_role_operator')
            )
            AND m.member IN (
              SELECT oid FROM pg_catalog.pg_roles
              WHERE rolname IN ('anon', 'authenticated', 'service_role', 'authenticator', 'supabase_auth_admin')
            )
          ) AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members AS m
            WHERE m.member IN (
              SELECT oid FROM pg_catalog.pg_roles
              WHERE rolname IN ('app_private_owner', 'app_profile_provisioner',
                                'app_identity_reader', 'app_admin_role_operator')
            )
          ), 'function owners have no API membership and no outgoing role memberships');
SELECT ok(NOT EXISTS (
            SELECT 1
              FROM pg_catalog.pg_auth_members AS m
              JOIN pg_catalog.pg_roles AS owner_role ON owner_role.oid = m.roleid
             WHERE owner_role.rolname IN ('app_private_owner', 'app_profile_provisioner',
                                          'app_identity_reader', 'app_admin_role_operator')
               AND (m.member <> (SELECT oid FROM pg_catalog.pg_roles WHERE rolname = CURRENT_USER)
                    OR m.set_option OR m.inherit_option)
          ), 'only the trusted migration principal may be an owner-role member, without SET or inherited access');
SELECT ok(NOT pg_catalog.has_schema_privilege('app_identity_reader', 'auth', 'USAGE'),
          'function owner has no auth schema access');

SELECT is((SELECT p.proowner::regrole::text FROM pg_catalog.pg_proc AS p
            JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
           WHERE n.nspname = 'app_private' AND p.proname = 'provision_auth_user'),
          'app_profile_provisioner', 'Auth trigger function has dedicated owner');
SELECT ok(EXISTS (
  SELECT 1 FROM pg_catalog.pg_trigger AS t
  JOIN pg_catalog.pg_class AS c ON c.oid = t.tgrelid
  JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
  WHERE n.nspname = 'auth' AND c.relname = 'users'
    AND t.tgname = 'on_auth_user_created_provision_profile' AND NOT t.tgisinternal
), 'Auth user provisioning trigger is installed');
SELECT ok(EXISTS (
  SELECT 1 FROM pg_catalog.pg_trigger AS t
  JOIN pg_catalog.pg_class AS c ON c.oid = t.tgrelid
  JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
  WHERE n.nspname = 'app_private' AND c.relname = 'profiles'
    AND t.tgname = 'profiles_set_updated_at' AND NOT t.tgisinternal
), 'profile update timestamp trigger is installed');
SELECT is((SELECT p.proowner::regrole::text FROM pg_catalog.pg_proc AS p
            JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
           WHERE n.nspname = 'app_private' AND p.proname = 'get_my_account_context'),
          'app_identity_reader', 'identity operation has dedicated owner');
SELECT ok((SELECT p.prosecdef AND p.proconfig @> ARRAY['search_path=""']
             FROM pg_catalog.pg_proc AS p
             JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
            WHERE n.nspname = 'app_private' AND p.proname = 'get_my_account_context'),
          'private identity operation is SECURITY DEFINER with empty search_path');
SELECT is((SELECT p.proowner::regrole::text FROM pg_catalog.pg_proc AS p
            JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
           WHERE n.nspname = 'app_private' AND p.proname = 'step_down_administrator'),
          'app_admin_role_operator', 'role operation has dedicated owner');
SELECT ok((SELECT p.prosecdef AND p.proconfig @> ARRAY['search_path=""']
             FROM pg_catalog.pg_proc AS p
             JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
            WHERE n.nspname = 'app_private' AND p.proname = 'step_down_administrator'),
          'private role operation is SECURITY DEFINER with empty search_path');
SELECT ok((SELECT pg_catalog.count(*) = 2
                  AND pg_catalog.bool_and(NOT p.prosecdef AND p.proconfig @> ARRAY['search_path=""'])
             FROM pg_catalog.pg_proc AS p
             JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
            WHERE n.nspname = 'app_private' AND p.proname IN ('request_subject', 'request_role')),
          'JWT claim helpers are SECURITY INVOKER with empty search_path');
SELECT ok(NOT (SELECT p.prosecdef FROM pg_catalog.pg_proc AS p
                JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
               WHERE n.nspname = 'public' AND p.proname = 'get_my_account_context'),
          'public identity wrapper is SECURITY INVOKER');
SELECT ok(NOT (SELECT p.prosecdef FROM pg_catalog.pg_proc AS p
                JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
               WHERE n.nspname = 'public' AND p.proname = 'step_down_administrator'),
          'public step-down wrapper is SECURITY INVOKER');
SELECT ok(pg_catalog.has_function_privilege('authenticated', 'public.get_my_account_context(uuid)', 'EXECUTE'),
          'authenticated can execute public identity wrapper');
SELECT ok(NOT pg_catalog.has_function_privilege('anon', 'public.get_my_account_context(uuid)', 'EXECUTE'),
          'anonymous cannot execute public identity wrapper');
SELECT ok(NOT pg_catalog.has_function_privilege('anon', 'app_private.get_my_account_context(uuid)', 'EXECUTE'),
          'anonymous cannot execute private identity operation');
SELECT ok(NOT pg_catalog.has_function_privilege('anon', 'app_private.request_subject()', 'EXECUTE'),
          'anonymous cannot execute private JWT claim helper');
SELECT ok(NOT pg_catalog.has_function_privilege('authenticated', 'app_private.provision_auth_user()', 'EXECUTE'),
          'authenticated cannot execute Auth trigger function');
SELECT ok(NOT EXISTS (
            SELECT 1
              FROM pg_catalog.pg_proc AS p
              JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
              CROSS JOIN LATERAL pg_catalog.aclexplode(
                COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))
              ) AS acl
             WHERE n.nspname = 'app_private'
               AND acl.grantee = 0
               AND acl.privilege_type = 'EXECUTE'
          ), 'no private function grants EXECUTE to PUBLIC');
SELECT is((SELECT pg_catalog.array_agg(p.proname ORDER BY p.proname)
             FROM pg_catalog.pg_proc AS p
             JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
            WHERE n.nspname = 'app_private'
              AND pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')),
          ARRAY['appoint_ordinary_administrator', 'approve_founder_admin_removal',
                'get_my_account_context', 'initiate_founder_admin_removal',
                'list_location_suggestions', 'list_my_location_suggestions',
                'list_pending_founder_removals', 'moderate_location_suggestion',
                'restore_administrator', 'revoke_ordinary_administrator',
                'step_down_administrator', 'submit_location_suggestion']::name[],
          'authenticated has EXECUTE only on the explicit private operations required by exposed wrappers');
SELECT ok(NOT EXISTS (
            SELECT 1
              FROM pg_catalog.pg_proc AS p
              JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
             WHERE n.nspname = 'app_private'
               AND (pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
                    OR pg_catalog.has_function_privilege('service_role', p.oid, 'EXECUTE'))
          ), 'anon and service_role cannot execute private functions');

-- Trusted test-only inspection/fixture privileges. They are transaction
-- scoped and rolled back with this file; they are not migration grants.
GRANT app_private_owner TO postgres WITH SET TRUE;
SET LOCAL ROLE app_private_owner;
GRANT SELECT ON app_private.profiles, app_private.user_roles, app_private.admin_audit_log TO postgres;
GRANT INSERT (user_id, role, grant_source) ON app_private.user_roles TO postgres;
RESET ROLE;

SELECT is((SELECT p.display_name FROM app_private.profiles AS p
           WHERE p.id = '11111111-1111-4111-8111-111111111111'),
          'Test Contributor One', 'profile is provisioned from allowlisted name metadata');
SELECT is((SELECT p.status::text FROM app_private.profiles AS p
           WHERE p.id = '11111111-1111-4111-8111-111111111111'),
          'active', 'hostile metadata cannot change default active status');
SELECT is((SELECT pg_catalog.array_agg(r.role::text ORDER BY r.role::text)
             FROM app_private.user_roles AS r
            WHERE r.user_id = '11111111-1111-4111-8111-111111111111' AND r.revoked_at IS NULL),
          ARRAY['registered_user']::text[], 'hostile metadata cannot grant administrator or contributor role');
SELECT is((SELECT pg_catalog.count(*)::integer FROM app_private.admin_audit_log AS a
            WHERE a.action = 'account_profile_provisioned'
              AND a.target_id = '11111111-1111-4111-8111-111111111111'),
          1, 'profile and default role provisioning is audited');

SELECT throws_ok(
  $$INSERT INTO auth.users (id, email, raw_user_meta_data)
    VALUES ('33333333-3333-4333-8333-333333333333', 'migration1-invalid@example.test', '{"full_name":""}'::jsonb)$$,
  '23514', 'A valid full name is required', 'invalid profile data aborts Auth insertion');
SELECT is((SELECT pg_catalog.count(*)::integer FROM auth.users
            WHERE id = '33333333-3333-4333-8333-333333333333'),
          0, 'failed provisioning rolls back Auth user insertion');
SELECT is((SELECT pg_catalog.count(*)::integer FROM app_private.profiles
            WHERE id = '33333333-3333-4333-8333-333333333333'),
          0, 'failed provisioning leaves no profile');
SELECT is((SELECT pg_catalog.count(*)::integer FROM app_private.user_roles
            WHERE user_id = '33333333-3333-4333-8333-333333333333'),
          0, 'failed provisioning leaves no role grant');

-- Force a late insert failure after the profile and role statements have
-- succeeded. This proves the AFTER INSERT trigger shares Auth's transaction.
SET LOCAL ROLE app_private_owner;
ALTER TABLE app_private.admin_audit_log
  ADD CONSTRAINT migration1_test_force_audit_failure
  CHECK (target_id IS DISTINCT FROM '44444444-4444-4444-8444-444444444444'::uuid);
RESET ROLE;
SELECT throws_ok(
  $$INSERT INTO auth.users (id, email, raw_user_meta_data)
    VALUES ('44444444-4444-4444-8444-444444444444', 'migration1-atomic@example.test', '{"full_name":"Valid Synthetic User"}'::jsonb)$$,
  '23514', NULL, 'late provisioning failure aborts the Auth transaction');
SET LOCAL ROLE app_private_owner;
ALTER TABLE app_private.admin_audit_log
  DROP CONSTRAINT migration1_test_force_audit_failure;
RESET ROLE;
SELECT is((SELECT pg_catalog.count(*)::integer FROM auth.users
            WHERE id = '44444444-4444-4444-8444-444444444444'),
          0, 'late failure rolls back Auth user');
SELECT is((SELECT pg_catalog.count(*)::integer FROM app_private.profiles
            WHERE id = '44444444-4444-4444-8444-444444444444'),
          0, 'late failure rolls back profile');
SELECT is((SELECT pg_catalog.count(*)::integer FROM app_private.user_roles
            WHERE user_id = '44444444-4444-4444-8444-444444444444'),
          0, 'late failure rolls back default role');
SELECT is((SELECT pg_catalog.count(*)::integer FROM app_private.admin_audit_log
            WHERE target_id = '44444444-4444-4444-8444-444444444444'),
          0, 'late failure rolls back audit event');

SELECT throws_ok(
  $$INSERT INTO app_private.user_roles (user_id, role, grant_source)
    VALUES ('11111111-1111-4111-8111-111111111111', 'registered_user', 'signup')$$,
  '23505', NULL, 'duplicate active role grant is prevented');

-- The application roles have no direct table access. The invoker wrapper is
-- tested with simulated claims here; real JWT/PostgREST identity is covered by
-- the local HTTP test script.
SELECT pg_catalog.set_config('request.jwt.claim.role', 'authenticated', true);
SELECT pg_catalog.set_config('request.jwt.claim.sub', '11111111-1111-4111-8111-111111111111', true);
SET LOCAL ROLE authenticated;

SELECT is((SELECT display_name FROM public.get_my_account_context('11111111-1111-4111-8111-111111111111')),
          'Test Contributor One', 'authenticated caller reads own context');
SELECT is((SELECT roles FROM public.get_my_account_context('11111111-1111-4111-8111-111111111111')),
          ARRAY['registered_user']::text[], 'identity wrapper returns only assigned active roles');
SELECT throws_ok(
  $$SELECT * FROM public.get_my_account_context('22222222-2222-4222-8222-222222222222')$$,
  '42501', 'Identity mismatch', 'wrapper rejects substituted user UUID');
SELECT throws_ok(
  $$SELECT * FROM app_private.get_my_account_context('22222222-2222-4222-8222-222222222222')$$,
  '42501', 'Identity mismatch', 'private operation independently rejects substituted UUID');
SELECT throws_ok($$SELECT id FROM app_private.profiles$$, '42501', NULL,
                 'authenticated cannot directly read private profile table');
SELECT throws_ok(
  $$INSERT INTO app_private.user_roles (user_id, role, grant_source)
    VALUES ('11111111-1111-4111-8111-111111111111', 'administrator', 'administrator_grant')$$,
  '42501', NULL, 'authenticated cannot grant itself a role');
SELECT throws_ok($$UPDATE app_private.admin_audit_log SET action = 'tampered'$$,
                 '42501', NULL, 'authenticated cannot update audit history');
SELECT throws_ok($$DELETE FROM app_private.admin_audit_log$$,
                 '42501', NULL, 'authenticated cannot delete audit history');
SELECT throws_ok(
  $$INSERT INTO app_private.admin_audit_log (action, target_table) VALUES ('forged', 'user_roles')$$,
  '42501', NULL, 'authenticated cannot append forged audit history');
SELECT throws_ok(
  $$SELECT public.step_down_administrator('11111111-1111-4111-8111-111111111111')$$,
  '42501', 'Administrator role required', 'registered user cannot invoke privileged role transition');

RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.role', 'anon', true);
SELECT pg_catalog.set_config('request.jwt.claim.sub', '', true);
SET LOCAL ROLE anon;
SELECT throws_ok(
  $$SELECT * FROM public.get_my_account_context('11111111-1111-4111-8111-111111111111')$$,
  '42501', NULL, 'anonymous caller is denied account context');
RESET ROLE;

-- Trusted fixture setup for role-operation tests; application roles cannot do
-- these inserts. Two administrators allow one step-down while proving the
-- last-admin guard denies the second.
INSERT INTO app_private.user_roles (user_id, role, grant_source)
VALUES
  ('11111111-1111-4111-8111-111111111111', 'administrator', 'founder_bootstrap'),
  ('22222222-2222-4222-8222-222222222222', 'administrator', 'founder_bootstrap');

SELECT pg_catalog.set_config('request.jwt.claim.role', 'authenticated', true);
SELECT pg_catalog.set_config('request.jwt.claim.sub', '11111111-1111-4111-8111-111111111111', true);
SET LOCAL ROLE authenticated;
SELECT lives_ok(
  $$SELECT public.step_down_administrator('11111111-1111-4111-8111-111111111111')$$,
  'administrator may voluntarily step down when another active administrator remains');
RESET ROLE;
SELECT is((SELECT revoked_by FROM app_private.user_roles
            WHERE user_id = '11111111-1111-4111-8111-111111111111'
              AND role = 'administrator' ORDER BY granted_at DESC LIMIT 1),
          '11111111-1111-4111-8111-111111111111'::uuid,
          'self-step-down records the authenticated actor');
SELECT is((SELECT pg_catalog.count(*)::integer FROM app_private.admin_audit_log
            WHERE action = 'administrator_role_voluntarily_relinquished'
              AND actor_id = '11111111-1111-4111-8111-111111111111'),
          1, 'self-step-down appends audit event');

RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.role', 'authenticated', true);
SELECT pg_catalog.set_config('request.jwt.claim.sub', '22222222-2222-4222-8222-222222222222', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.step_down_administrator('22222222-2222-4222-8222-222222222222')$$,
  'P0001', 'Cannot remove the last active administrator',
  'last active administrator cannot step down');

RESET ROLE;
SELECT is((SELECT pg_catalog.count(*)::integer FROM app_private.user_roles
            WHERE user_id = '22222222-2222-4222-8222-222222222222'
              AND role = 'administrator' AND revoked_at IS NULL),
          1, 'denied last-admin step-down leaves grant active');

SELECT * FROM finish();
ROLLBACK;
