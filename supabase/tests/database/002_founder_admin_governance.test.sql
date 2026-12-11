BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT * FROM no_plan();

INSERT INTO auth.users (id, email, raw_user_meta_data)
VALUES
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'm2-founder-a@example.test', '{"full_name":"M2 Founder A"}'::jsonb),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'm2-founder-b@example.test', '{"full_name":"M2 Founder B"}'::jsonb),
  ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 'm2-founder-c@example.test', '{"full_name":"M2 Founder C"}'::jsonb),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'm2-admin-d@example.test', '{"full_name":"M2 Ordinary Admin D"}'::jsonb),
  ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee', 'm2-user-e@example.test', '{"full_name":"M2 User E"}'::jsonb);

SELECT has_table('app_private', 'founding_admin_slots', 'founding slots are private');
SELECT has_table('app_private', 'founding_admin_bootstrap_state', 'bootstrap completion is private');
SELECT has_table('app_private', 'founder_admin_removal_requests', 'founder removal requests are private');
SELECT has_table('app_private', 'founder_admin_removal_approvals', 'founder approvals are private');

SELECT ok((SELECT pg_catalog.bool_and(c.relrowsecurity AND c.relforcerowsecurity)
             FROM pg_catalog.pg_class AS c
             JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
            WHERE n.nspname = 'app_private'
              AND c.relname IN ('founding_admin_slots', 'founding_admin_bootstrap_state',
                                'founder_admin_removal_requests', 'founder_admin_removal_approvals')),
          'all governance tables have RLS enabled and forced');
SELECT ok((SELECT pg_catalog.bool_and(NOT r.rolsuper AND NOT r.rolcreatedb AND NOT r.rolcreaterole
                                      AND NOT r.rolreplication AND NOT r.rolcanlogin
                                      AND NOT r.rolinherit AND NOT r.rolbypassrls)
             FROM pg_catalog.pg_roles AS r
            WHERE r.rolname IN ('app_founder_bootstrap_operator', 'app_admin_governance_operator')),
          'governance owners have no privileged role attributes');
SELECT ok(NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members AS m
            WHERE m.roleid IN (SELECT oid FROM pg_catalog.pg_roles
                               WHERE rolname IN ('app_founder_bootstrap_operator', 'app_admin_governance_operator'))
              AND m.member IN (SELECT oid FROM pg_catalog.pg_roles
                               WHERE rolname IN ('anon', 'authenticated', 'service_role', 'authenticator', 'supabase_auth_admin'))
          ) AND NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_auth_members AS m
            WHERE m.member IN (SELECT oid FROM pg_catalog.pg_roles
                               WHERE rolname IN ('app_founder_bootstrap_operator', 'app_admin_governance_operator'))
          ), 'governance owners have no API memberships or outgoing role memberships');
SELECT is((SELECT c.relowner::regrole::text FROM pg_catalog.pg_class AS c
            JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
           WHERE n.nspname = 'app_private' AND c.relname = 'founding_admin_slots'),
          'app_private_owner', 'slot table is owned by the private table owner');
SELECT is((SELECT p.proowner::regrole::text FROM pg_catalog.pg_proc AS p
            JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
           WHERE n.nspname = 'app_private' AND p.proname = 'bootstrap_founding_administrators'),
          'app_founder_bootstrap_operator', 'bootstrap function has its dedicated owner');
SELECT ok((SELECT p.prosecdef AND p.proconfig @> ARRAY['search_path=""']
             FROM pg_catalog.pg_proc AS p
             JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
            WHERE n.nspname = 'app_private' AND p.proname = 'bootstrap_founding_administrators'),
          'bootstrap function is SECURITY DEFINER with empty search_path');
SELECT ok(NOT pg_catalog.has_function_privilege('authenticated',
                 'app_private.bootstrap_founding_administrators(uuid,uuid,uuid)', 'EXECUTE')
          AND NOT pg_catalog.has_function_privilege('anon',
                 'app_private.bootstrap_founding_administrators(uuid,uuid,uuid)', 'EXECUTE')
          AND pg_catalog.has_function_privilege('postgres',
                 'app_private.bootstrap_founding_administrators(uuid,uuid,uuid)', 'EXECUTE'),
          'only the trusted database operator can execute bootstrap');
SELECT ok(NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_proc AS p
            JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
            CROSS JOIN LATERAL pg_catalog.aclexplode(
              COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))
            ) AS acl
            WHERE n.nspname = 'app_private'
              AND p.proname IN ('appoint_ordinary_administrator', 'revoke_ordinary_administrator',
                                'restore_administrator', 'initiate_founder_admin_removal',
                                'approve_founder_admin_removal', 'list_pending_founder_removals')
              AND acl.grantee = 0 AND acl.privilege_type = 'EXECUTE'
          ), 'private governance functions grant no PUBLIC EXECUTE');
SELECT ok(NOT pg_catalog.has_function_privilege('anon', 'app_private.appoint_ordinary_administrator(uuid,uuid)', 'EXECUTE')
          AND NOT pg_catalog.has_function_privilege('service_role', 'app_private.appoint_ordinary_administrator(uuid,uuid)', 'EXECUTE')
          AND pg_catalog.has_function_privilege('authenticated', 'public.appoint_ordinary_administrator(uuid)', 'EXECUTE')
          AND NOT pg_catalog.has_function_privilege('anon', 'public.appoint_ordinary_administrator(uuid)', 'EXECUTE'),
          'governance API ACLs are limited to authenticated wrappers');
SELECT ok((SELECT pg_catalog.bool_and(NOT p.prosecdef AND p.proconfig @> ARRAY['search_path=""'])
             FROM pg_catalog.pg_proc AS p
             JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
            WHERE n.nspname = 'public'
              AND p.proname IN ('appoint_ordinary_administrator', 'revoke_ordinary_administrator',
                                'restore_administrator', 'initiate_founder_admin_removal',
                                'approve_founder_admin_removal', 'list_pending_founder_removals')),
          'all exposed governance wrappers are SECURITY INVOKER with empty search_path');
SELECT ok((SELECT pg_catalog.count(*) = 6
                  AND pg_catalog.bool_and(p.prosecdef
                    AND p.proconfig @> ARRAY['search_path=""']
                    AND p.proowner = 'app_admin_governance_operator'::regrole)
             FROM pg_catalog.pg_proc AS p
             JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
            WHERE n.nspname = 'app_private'
              AND p.proname IN ('appoint_ordinary_administrator', 'revoke_ordinary_administrator',
                                'restore_administrator', 'initiate_founder_admin_removal',
                                'approve_founder_admin_removal', 'list_pending_founder_removals')),
          'all private governance operations use the dedicated owner and fixed empty search_path');

SELECT throws_ok(
  $$SELECT app_private.bootstrap_founding_administrators(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      'cccccccc-cccc-4ccc-8ccc-cccccccccccc')$$,
  '22023', 'Exactly three distinct Auth user UUIDs are required',
  'bootstrap rejects duplicate founder UUIDs');
SELECT is((SELECT pg_catalog.count(*) FROM app_private.founding_admin_bootstrap_state),
          0::bigint, 'invalid bootstrap does not complete or partially assign');
SELECT lives_ok(
  $$SELECT app_private.bootstrap_founding_administrators(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
      'cccccccc-cccc-4ccc-8ccc-cccccccccccc')$$,
  'trusted operator can bootstrap three provisioned users');
SELECT is((SELECT pg_catalog.count(*) FROM app_private.founding_admin_slots),
          3::bigint, 'there are exactly three permanent founder slots');
SELECT is((SELECT pg_catalog.count(DISTINCT founder_user_id) FROM app_private.founding_admin_slots),
          3::bigint, 'all founder designations are distinct');
SELECT is((SELECT pg_catalog.count(*) FROM app_private.founding_admin_slots
            WHERE founder_user_id IN ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
                                      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
                                      'cccccccc-cccc-4ccc-8ccc-cccccccccccc')),
          3::bigint, 'bootstrap assigns only the three supplied Auth UUIDs');
SELECT is((SELECT pg_catalog.count(*) FROM app_private.user_roles
            WHERE user_id IN ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
                              'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
                              'cccccccc-cccc-4ccc-8ccc-cccccccccccc')
              AND role = 'administrator' AND grant_source = 'founder_bootstrap'
              AND revoked_at IS NULL),
          3::bigint, 'bootstrap grants administrator privileges to all founders');
SELECT is((SELECT pg_catalog.count(*) FROM app_private.founding_admin_bootstrap_state
            WHERE singleton AND executed_by = 'postgres'),
          1::bigint, 'one-time bootstrap marker records trusted operator completion');
SELECT is((SELECT pg_catalog.count(*) FROM app_private.admin_audit_log
            WHERE action = 'founding_admin_bootstrap_completed'
              AND actor_name_snapshot = 'trusted_database_operator'),
          1::bigint, 'bootstrap appends one audit event without embedding founder UUIDs');
SELECT throws_ok(
  $$SELECT app_private.bootstrap_founding_administrators(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
      'cccccccc-cccc-4ccc-8ccc-cccccccccccc')$$,
  'P0001', 'Founding administrator bootstrap is permanently complete',
  'trusted operator cannot repeat bootstrap');

SELECT pg_catalog.set_config('request.jwt.claim.role', 'authenticated', true);
SELECT pg_catalog.set_config('request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT app_private.bootstrap_founding_administrators(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
      'cccccccc-cccc-4ccc-8ccc-cccccccccccc')$$,
  '42501', NULL, 'authenticated users cannot invoke private bootstrap');
RESET ROLE;

SELECT pg_catalog.set_config('request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true);
SET LOCAL ROLE authenticated;
SELECT lives_ok(
  $$SELECT public.appoint_ordinary_administrator('dddddddd-dddd-4ddd-8ddd-dddddddddddd')$$,
  'active founding administrator appoints ordinary administrator');
SELECT throws_ok(
  $$SELECT public.appoint_ordinary_administrator('dddddddd-dddd-4ddd-8ddd-dddddddddddd')$$,
  '23505', 'Target already has active administrator privileges',
  'duplicate administrator appointment is rejected');
RESET ROLE;

SELECT pg_catalog.set_config('request.jwt.claim.sub', 'dddddddd-dddd-4ddd-8ddd-dddddddddddd', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.appoint_ordinary_administrator('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee')$$,
  '42501', NULL, 'ordinary administrator cannot appoint another administrator');
SELECT throws_ok(
  $$SELECT public.revoke_ordinary_administrator('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa')$$,
  '42501', NULL, 'ordinary administrator cannot revoke a founder');
RESET ROLE;

SELECT pg_catalog.set_config('request.jwt.claim.sub', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', true);
SET LOCAL ROLE authenticated;
SELECT lives_ok(
  $$SELECT public.revoke_ordinary_administrator('dddddddd-dddd-4ddd-8ddd-dddddddddddd')$$,
  'active founding administrator revokes ordinary administrator');
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.sub', 'cccccccc-cccc-4ccc-8ccc-cccccccccccc', true);
SET LOCAL ROLE authenticated;
SELECT lives_ok(
  $$SELECT public.restore_administrator('dddddddd-dddd-4ddd-8ddd-dddddddddddd')$$,
  'one active founder restores a former ordinary administrator');
RESET ROLE;

SELECT pg_catalog.set_config('request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true);
SET LOCAL ROLE authenticated;
SELECT lives_ok(
  $$SELECT public.step_down_administrator('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa')$$,
  'founder voluntarily steps down through Migration 1 operation');
RESET ROLE;
SELECT is((SELECT pg_catalog.count(*) FROM app_private.founding_admin_slots
            WHERE founder_user_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
          1::bigint, 'founder designation and slot survive voluntary step-down');
SELECT pg_catalog.set_config('request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.appoint_ordinary_administrator('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee')$$,
  '42501', 'Active founding administrator authorization required',
  'founder designation alone grants no administrator permissions');
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.sub', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', true);
SET LOCAL ROLE authenticated;
SELECT lives_ok(
  $$SELECT public.restore_administrator('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa')$$,
  'active founder restores a stepped-down founder');
RESET ROLE;

SELECT pg_catalog.set_config('request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT * FROM public.initiate_founder_admin_removal('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa')$$,
  '42501', NULL, 'founding administrator cannot initiate own removal');
RESET ROLE;

CREATE TEMP TABLE migration2_requests (
  label text PRIMARY KEY,
  id uuid NOT NULL,
  status text NOT NULL
);
GRANT INSERT, SELECT ON migration2_requests TO authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', 'cccccccc-cccc-4ccc-8ccc-cccccccccccc', true);
SET LOCAL ROLE authenticated;
INSERT INTO migration2_requests
SELECT 'target_a', request_id, request_status
  FROM public.initiate_founder_admin_removal('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
SELECT is((SELECT status FROM migration2_requests WHERE label = 'target_a'),
          'pending', 'eligible founder can initiate removal with both other founders active');
RESET ROLE;

SELECT pg_catalog.set_config('request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format('SELECT public.approve_founder_admin_removal(%L::uuid)', (SELECT id FROM migration2_requests WHERE label = 'target_a')),
  '42501', NULL, 'affected founder cannot approve own removal');
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.sub', 'cccccccc-cccc-4ccc-8ccc-cccccccccccc', true);
SET LOCAL ROLE authenticated;
SELECT is(public.approve_founder_admin_removal((SELECT id FROM migration2_requests WHERE label = 'target_a')),
          'pending', 'first required founder approval leaves request pending');
SELECT ok(EXISTS (SELECT 1 FROM public.list_pending_founder_removals()
                  WHERE request_id = (SELECT id FROM migration2_requests WHERE label = 'target_a')
                    AND target_display_name = 'M2 Founder A'
                    AND approvals_received = 1),
          'active required founders can list pending requests and review progress');
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.sub', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', true);
SET LOCAL ROLE authenticated;
SELECT is(public.approve_founder_admin_removal((SELECT id FROM migration2_requests WHERE label = 'target_a')),
          'completed', 'second independent founder approval completes removal');
RESET ROLE;
SELECT is((SELECT pg_catalog.count(*) FROM app_private.user_roles
            WHERE user_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
              AND role = 'administrator' AND revoked_at IS NULL),
          0::bigint, 'founder administrator role is revoked only after both approvals');
SELECT is((SELECT pg_catalog.count(*) FROM app_private.founding_admin_slots
            WHERE founder_user_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
          1::bigint, 'involuntary role removal preserves founder designation and slot');
SELECT is((SELECT pg_catalog.count(*) FROM app_private.founder_admin_removal_approvals
            WHERE request_id = (SELECT id FROM migration2_requests WHERE label = 'target_a')),
          2::bigint, 'removal has two distinct slot approvals');
SELECT is((SELECT pg_catalog.count(*) FROM app_private.admin_audit_log
            WHERE request_id = (SELECT id FROM migration2_requests WHERE label = 'target_a')
              AND action IN ('founding_admin_removal_initiated', 'founding_admin_removal_approved',
                             'founding_admin_role_revoked')),
          4::bigint, 'audit records initiation, both approvals, and final removal');

SELECT pg_catalog.set_config('request.jwt.claim.sub', 'cccccccc-cccc-4ccc-8ccc-cccccccccccc', true);
SET LOCAL ROLE authenticated;
INSERT INTO migration2_requests
SELECT 'missing_a', request_id, request_status
  FROM public.initiate_founder_admin_removal('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb');
SELECT is((SELECT status FROM migration2_requests WHERE label = 'missing_a'),
          'blocked', 'request is blocked when a required founder is inactive');
SELECT throws_ok(
  format('SELECT public.approve_founder_admin_removal(%L::uuid)', (SELECT id FROM migration2_requests WHERE label = 'missing_a')),
  'P0002', 'Pending founder removal request not found',
  'blocked founder-removal request cannot receive approvals');
RESET ROLE;
SELECT is((SELECT pg_catalog.count(*) FROM app_private.admin_audit_log
            WHERE request_id = (SELECT id FROM migration2_requests WHERE label = 'missing_a')
              AND action = 'founding_admin_removal_blocked'),
          1::bigint, 'unavailable-founder block is audit-recorded');

-- A second unavailable-slot case exercises the other required founder after
-- restoring A and having C voluntarily step down.
SELECT pg_catalog.set_config('request.jwt.claim.sub', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', true);
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.restore_administrator('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa')$$,
                'active founder can restore removed founder role');
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.sub', 'cccccccc-cccc-4ccc-8ccc-cccccccccccc', true);
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.step_down_administrator('cccccccc-cccc-4ccc-8ccc-cccccccccccc')$$,
                'required founder can voluntarily become unavailable');
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true);
SET LOCAL ROLE authenticated;
INSERT INTO migration2_requests
SELECT 'missing_c', request_id, request_status
  FROM public.initiate_founder_admin_removal('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb');
SELECT is((SELECT status FROM migration2_requests WHERE label = 'missing_c'),
          'blocked', 'request is blocked when the other required founder is inactive');
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.sub', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', true);
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.revoke_ordinary_administrator('dddddddd-dddd-4ddd-8ddd-dddddddddddd')$$,
                'founder revokes the restored ordinary administrator before last-admin checks');
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true);
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.restore_administrator('cccccccc-cccc-4ccc-8ccc-cccccccccccc')$$,
                'active founder restores stepped-down required founder');
RESET ROLE;

SELECT pg_catalog.set_config('request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true);
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.step_down_administrator('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa')$$,
                'founder may step down while other active administrators remain');
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.sub', 'cccccccc-cccc-4ccc-8ccc-cccccccccccc', true);
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.step_down_administrator('cccccccc-cccc-4ccc-8ccc-cccccccccccc')$$,
                'second founder may step down while one remains');
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.sub', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT public.step_down_administrator('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb')$$,
  'P0001', 'Cannot remove the last active administrator',
  'the last active administrator remains protected');
SELECT throws_ok(
  $$UPDATE app_private.admin_audit_log SET action = 'tampered'$$,
  '42501', NULL, 'authenticated cannot mutate immutable audit records');
SELECT throws_ok(
  $$DELETE FROM app_private.admin_audit_log$$,
  '42501', NULL, 'authenticated cannot delete immutable audit records');
SELECT throws_ok(
  $$INSERT INTO app_private.admin_audit_log (action, target_table) VALUES ('forged', 'user_roles')$$,
  '42501', NULL, 'authenticated cannot forge audit records');
RESET ROLE;

SELECT ok(NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_proc AS p
            JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
            WHERE n.nspname = 'public'
              AND p.proname IN ('bootstrap_founding_administrators', 'founding_admin_slots',
                                'founder_admin_removal_requests', 'founder_admin_removal_approvals')
          ), 'bootstrap and governance tables are not exposed as public API objects');

SELECT * FROM finish();
ROLLBACK;
