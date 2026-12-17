BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT * FROM no_plan();

SELECT has_table('app_private','location_catalog','location catalogue exists');
SELECT has_table('app_private','location_suggestions','location suggestions exist');
SELECT is((SELECT count(*)::integer FROM app_private.location_catalog WHERE kind='county'),47,'all 47 counties are seeded');
SELECT is((SELECT count(*)::integer FROM app_private.location_catalog WHERE kind='county' AND parent_location_id IS NULL),47,'all counties are roots');
SELECT is((SELECT count(*)::integer FROM app_private.location_catalog WHERE status='active'),47,'all seeded counties are active');
SELECT ok((SELECT bool_and(normalized_name = lower(regexp_replace(regexp_replace(name,'^[[:space:]]+|[[:space:]]+$','','g'),'[[:space:]]+',' ','g'))) FROM app_private.location_catalog),'county normalization is deterministic');
SELECT ok((SELECT bool_and(parent_location_id IS NULL) FROM app_private.location_catalog WHERE kind='county'),'county parents are null');
SELECT ok((SELECT bool_and(c.relrowsecurity AND c.relforcerowsecurity) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='app_private' AND c.relname IN ('location_catalog','location_suggestions')),'location tables use forced RLS');
SELECT ok(NOT has_table_privilege('anon','app_private.location_catalog','SELECT'),'anon cannot read private catalogue table');
SELECT ok(has_table_privilege('anon','public.active_location_catalog','SELECT'),'anon can read safe catalogue view');
SELECT ok(NOT has_function_privilege('anon','app_private.submit_location_suggestion(uuid,uuid,app_private.location_kind,text)','EXECUTE'),'anon cannot execute private submit');
SELECT ok(has_function_privilege('authenticated','public.submit_location_suggestion(uuid,uuid,text,text)','EXECUTE'),'authenticated can execute submit wrapper');
SELECT ok(NOT has_function_privilege('service_role','public.moderate_location_suggestion(uuid,uuid,text,text)','EXECUTE'),'service role has no explicit moderation grant');
SELECT ok(has_schema_privilege('app_private_owner','extensions','USAGE'),'private owner can use extensions schema');
SELECT ok(has_schema_privilege('app_admin_governance_operator','extensions','USAGE'),'governance owner can use extensions schema');
SELECT ok(NOT has_schema_privilege('app_private_owner','extensions','CREATE'),'private owner cannot create extensions objects');
SELECT ok(NOT has_schema_privilege('app_admin_governance_operator','extensions','CREATE'),'governance owner cannot create extensions objects');
SELECT ok((SELECT p.prosecdef AND p.proconfig @> ARRAY['search_path=""'] FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='app_private' AND p.proname='moderate_location_suggestion'),'moderation is definer with fixed search path');
SELECT is((SELECT c.relowner::regrole::text FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='app_private' AND c.relname='location_catalog'),'app_private_owner','catalogue table has dedicated owner');
SELECT is((SELECT p.proowner::regrole::text FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='app_private' AND p.proname='submit_location_suggestion'),'app_admin_governance_operator','submit function has governance owner');
SELECT ok(has_table_privilege('app_admin_governance_operator','app_private.location_catalog','SELECT'),'governance owner can read catalogue');
SELECT ok(has_table_privilege('app_admin_governance_operator','app_private.location_catalog','INSERT'),'governance owner can insert catalogue rows');
SELECT ok(has_table_privilege('app_admin_governance_operator','app_private.location_catalog','UPDATE'),'governance owner can update catalogue rows');
SELECT ok(NOT has_table_privilege('app_admin_governance_operator','app_private.location_catalog','DELETE'),'governance owner cannot delete catalogue rows');
SELECT ok(has_table_privilege('app_admin_governance_operator','app_private.location_suggestions','SELECT,INSERT,UPDATE'),'governance owner has minimum suggestion privileges');
SELECT ok(NOT has_table_privilege('authenticated','app_private.location_catalog','SELECT,INSERT,UPDATE,DELETE'),'authenticated has no catalogue table privileges');
SELECT ok(NOT has_table_privilege('anon','app_private.location_suggestions','SELECT,INSERT,UPDATE,DELETE'),'anon has no suggestion table privileges');
SELECT ok(NOT has_function_privilege('authenticated','app_private.normalize_location_name(text)','EXECUTE'),'authenticated cannot execute private normalization helper');
SELECT ok(has_function_privilege('app_admin_governance_operator','app_private.normalize_location_name(text)','EXECUTE'),'trusted submit owner can execute normalization helper');
SELECT ok(NOT EXISTS (
  SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
   WHERE n.nspname='public' AND c.relname IN ('location_catalog','location_suggestions')
),'private catalogue tables are not duplicated into the exposed schema');
GRANT app_private_owner TO postgres WITH SET TRUE;
SET LOCAL ROLE app_private_owner;
SELECT throws_ok($$INSERT INTO app_private.location_catalog(id,kind,name,normalized_name,source) VALUES ('20000000-0000-4000-8000-000000000001','estate','Bad root','bad root','seeded')$$,'23514',NULL,'child root is rejected');
INSERT INTO app_private.location_catalog (id,parent_location_id,kind,name,normalized_name,source)
VALUES ('20000000-0000-4000-8000-000000000003','10000000-0000-4000-8000-000000000001','estate','Temporary Parent','temporary parent','approved_suggestion');
SELECT throws_ok($$INSERT INTO app_private.location_catalog(id,parent_location_id,kind,name,normalized_name,source) VALUES ('20000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000003','neighbourhood','Bad parent','bad parent','seeded')$$,'23514',NULL,'non-county parent is rejected');
DELETE FROM app_private.location_catalog WHERE id='20000000-0000-4000-8000-000000000003';
RESET ROLE;
SELECT ok(NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='app_private' AND p.proname LIKE '%property%'),'migration 3 creates no property functions');
SELECT ok(NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE c.relname IN ('properties','property_versions') AND n.nspname='app_private'),'migration 3 creates no property tables');
SELECT ok(NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname='get_property'),'no property API is exposed');
SELECT ok((SELECT count(*)=47 FROM app_private.location_catalog WHERE parent_location_id IS NULL),'root count remains stable');
SELECT ok((SELECT count(*)=0 FROM app_private.location_catalog WHERE kind<>'county'),'no speculative child seed data');
SELECT ok((SELECT count(*)=0 FROM app_private.location_suggestions),'suggestion table starts empty');
SELECT ok((SELECT count(*)=1 FROM pg_indexes WHERE schemaname='app_private' AND indexname='location_catalog_root_name_uq'),'root uniqueness index exists');
SELECT ok((SELECT count(*)=1 FROM pg_indexes WHERE schemaname='app_private' AND indexname='location_catalog_child_name_uq'),'child uniqueness index exists');
SELECT ok((SELECT count(*)=1 FROM pg_indexes WHERE schemaname='app_private' AND indexname='location_suggestions_status_parent_name_idx'),'suggestion lookup index exists');
SELECT ok((SELECT count(*)=1 FROM pg_indexes WHERE schemaname='app_private' AND indexname='location_suggestions_equivalent_uq'),'equivalent suggestions use a unique constraint');
SELECT ok((SELECT count(*)=1 FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='app_private' AND c.relname='location_catalog' AND t.tgname='location_catalog_validate_hierarchy'),'hierarchy trigger exists');
SELECT ok((SELECT count(*)=1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname='submit_location_suggestion'),'submit wrapper exists');
SELECT ok((SELECT count(*)=1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname='moderate_location_suggestion'),'moderation wrapper exists');
SELECT ok((SELECT count(*)=1 FROM pg_views WHERE schemaname='public' AND viewname='active_location_catalog'),'safe public view exists');
SELECT ok((SELECT count(*)=1 FROM pg_policies WHERE schemaname='app_private' AND tablename='admin_audit_log' AND policyname='location_audit_governance_guard' AND permissive = 'RESTRICTIVE'),'governance audit guard is restrictive');
SELECT ok((SELECT count(*)=1 FROM pg_type t JOIN pg_namespace n ON n.oid=t.typnamespace WHERE n.nspname='app_private' AND t.typname='location_kind'),'location kind is private');
SELECT ok((SELECT count(*)=1 FROM pg_type t JOIN pg_namespace n ON n.oid=t.typnamespace WHERE n.nspname='app_private' AND t.typname='location_suggestion_status'),'suggestion status is private');
INSERT INTO auth.users (id,email,raw_user_meta_data) VALUES
  ('33333333-3333-4333-8333-333333333333','m3-contributor@example.test','{"full_name":"M3 Contributor"}'::jsonb),
  ('44444444-4444-4444-8444-444444444444','m3-other@example.test','{"full_name":"M3 Other User"}'::jsonb),
  ('55555555-5555-4555-8555-555555555555','m3-admin@example.test','{"full_name":"M3 Administrator"}'::jsonb);
SELECT is((SELECT count(*) FROM app_private.profiles WHERE id IN ('33333333-3333-4333-8333-333333333333','44444444-4444-4444-8444-444444444444','55555555-5555-4555-8555-555555555555')),3::bigint,'audit test actors have provisioned profiles');
SELECT is((SELECT name FROM app_private.location_catalog WHERE id='10000000-0000-4000-8000-000000000029'),'Murang''a','exact county seed mapping is preserved');
SELECT is((SELECT count(*) FROM app_private.location_catalog WHERE normalized_name='baringo'),1::bigint,'exact county names are unique');
SELECT is(
  (SELECT string_agg(name,'|' ORDER BY id) FROM app_private.location_catalog WHERE kind='county'),
  'Baringo|Bomet|Bungoma|Busia|Elgeyo-Marakwet|Embu|Garissa|Homa Bay|Isiolo|Kajiado|Kakamega|Kericho|Kiambu|Kilifi|Kirinyaga|Kisii|Kisumu|Kitui|Kwale|Laikipia|Lamu|Machakos|Makueni|Mandera|Marsabit|Meru|Migori|Mombasa|Murang''a|Nairobi City|Nakuru|Nandi|Narok|Nyamira|Nyandarua|Nyeri|Samburu|Siaya|Taita-Taveta|Tana River|Tharaka-Nithi|Trans Nzoia|Turkana|Uasin Gishu|Vihiga|Wajir|West Pokot',
  'complete expected county seed mapping is present'
);
SELECT is(
  (SELECT string_agg(id::text || '=' || name,'|' ORDER BY id) FROM app_private.location_catalog WHERE kind='county'),
  '10000000-0000-4000-8000-000000000001=Baringo|10000000-0000-4000-8000-000000000002=Bomet|10000000-0000-4000-8000-000000000003=Bungoma|10000000-0000-4000-8000-000000000004=Busia|10000000-0000-4000-8000-000000000005=Elgeyo-Marakwet|10000000-0000-4000-8000-000000000006=Embu|10000000-0000-4000-8000-000000000007=Garissa|10000000-0000-4000-8000-000000000008=Homa Bay|10000000-0000-4000-8000-000000000009=Isiolo|10000000-0000-4000-8000-000000000010=Kajiado|10000000-0000-4000-8000-000000000011=Kakamega|10000000-0000-4000-8000-000000000012=Kericho|10000000-0000-4000-8000-000000000013=Kiambu|10000000-0000-4000-8000-000000000014=Kilifi|10000000-0000-4000-8000-000000000015=Kirinyaga|10000000-0000-4000-8000-000000000016=Kisii|10000000-0000-4000-8000-000000000017=Kisumu|10000000-0000-4000-8000-000000000018=Kitui|10000000-0000-4000-8000-000000000019=Kwale|10000000-0000-4000-8000-000000000020=Laikipia|10000000-0000-4000-8000-000000000021=Lamu|10000000-0000-4000-8000-000000000022=Machakos|10000000-0000-4000-8000-000000000023=Makueni|10000000-0000-4000-8000-000000000024=Mandera|10000000-0000-4000-8000-000000000025=Marsabit|10000000-0000-4000-8000-000000000026=Meru|10000000-0000-4000-8000-000000000027=Migori|10000000-0000-4000-8000-000000000028=Mombasa|10000000-0000-4000-8000-000000000029=Murang''a|10000000-0000-4000-8000-000000000030=Nairobi City|10000000-0000-4000-8000-000000000031=Nakuru|10000000-0000-4000-8000-000000000032=Nandi|10000000-0000-4000-8000-000000000033=Narok|10000000-0000-4000-8000-000000000034=Nyamira|10000000-0000-4000-8000-000000000035=Nyandarua|10000000-0000-4000-8000-000000000036=Nyeri|10000000-0000-4000-8000-000000000037=Samburu|10000000-0000-4000-8000-000000000038=Siaya|10000000-0000-4000-8000-000000000039=Taita-Taveta|10000000-0000-4000-8000-000000000040=Tana River|10000000-0000-4000-8000-000000000041=Tharaka-Nithi|10000000-0000-4000-8000-000000000042=Trans Nzoia|10000000-0000-4000-8000-000000000043=Turkana|10000000-0000-4000-8000-000000000044=Uasin Gishu|10000000-0000-4000-8000-000000000045=Vihiga|10000000-0000-4000-8000-000000000046=Wajir|10000000-0000-4000-8000-000000000047=West Pokot',
  'complete expected county UUID/name mapping is present'
);
SELECT throws_ok($$INSERT INTO app_private.location_suggestions (suggested_by,parent_location_id,kind,suggested_name,normalized_name,status,reviewed_by,reviewed_at,review_reason) VALUES ('33333333-3333-4333-8333-333333333333','10000000-0000-4000-8000-000000000001','estate','Whitespace Reason','whitespace reason','rejected','55555555-5555-4555-8555-555555555555',now(),NULL)$$,'23514',NULL,'rejected NULL reason is denied');
SELECT throws_ok($$INSERT INTO app_private.location_suggestions (suggested_by,parent_location_id,kind,suggested_name,normalized_name,status,reviewed_by,reviewed_at,review_reason) VALUES ('33333333-3333-4333-8333-333333333333','10000000-0000-4000-8000-000000000001','estate','Whitespace Reason 2','whitespace reason 2','rejected','55555555-5555-4555-8555-555555555555',now(),E'\t\n')$$,'23514',NULL,'rejected whitespace-only reason is denied');
INSERT INTO app_private.location_catalog (id,parent_location_id,kind,name,normalized_name,source)
VALUES ('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001','estate','View Estate','view estate','approved_suggestion');
SELECT ok(EXISTS (SELECT 1 FROM public.active_location_catalog WHERE id='10000000-0000-4000-8000-000000000001'),'active county appears in public view');
SELECT ok(EXISTS (SELECT 1 FROM public.active_location_catalog WHERE id='20000000-0000-4000-8000-000000000001'),'active child under active county appears in public view');
UPDATE app_private.location_catalog SET status='retired', retired_at=now()
 WHERE id='10000000-0000-4000-8000-000000000001';
SELECT ok(NOT EXISTS (SELECT 1 FROM public.active_location_catalog WHERE id IN ('10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001')),'retired county hides county and active child from public view');
UPDATE app_private.location_catalog SET status='active', retired_at=NULL
 WHERE id='10000000-0000-4000-8000-000000000001';
SELECT is((SELECT id FROM public.active_location_catalog WHERE id='20000000-0000-4000-8000-000000000001'),'20000000-0000-4000-8000-000000000001'::uuid,'reactivated county restores original child visibility and ID');
SELECT pg_catalog.set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',true);
GRANT app_admin_governance_operator TO postgres WITH SET TRUE;
SET LOCAL ROLE app_admin_governance_operator;
SELECT throws_ok($$INSERT INTO app_private.admin_audit_log (actor_id,action,target_table) VALUES ('44444444-4444-4444-8444-444444444444','location_suggestion_approved','location_suggestions')$$,'42501',NULL,'governance role cannot forge audit actor');
SELECT throws_ok($$INSERT INTO app_private.admin_audit_log (actor_id,action,target_table) VALUES ('55555555-5555-4555-8555-555555555555','account_profile_provisioned','auth.users')$$,'42501',NULL,'governance role cannot forge unrelated audit action');
SELECT lives_ok($$INSERT INTO app_private.admin_audit_log (actor_id,action,target_table) VALUES ('55555555-5555-4555-8555-555555555555','administrator_role_granted','user_roles')$$,'existing Migration 2 governance audit action remains permitted');
RESET ROLE;

INSERT INTO app_private.user_roles (user_id,role,grant_source) VALUES
  ('33333333-3333-4333-8333-333333333333','contributor','administrator_grant'),
  ('55555555-5555-4555-8555-555555555555','administrator','founder_bootstrap');
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
SELECT pg_catalog.set_config('request.jwt.claim.sub','33333333-3333-4333-8333-333333333333',true);
SET LOCAL ROLE authenticated;
SELECT ok(public.submit_location_suggestion('33333333-3333-4333-8333-333333333333','10000000-0000-4000-8000-000000000001','estate',E'\t  Test\t  Estate\n') IS NOT NULL,'contributor can submit suggestion');
SELECT throws_ok($$SELECT public.submit_location_suggestion('33333333-3333-4333-8333-333333333333','10000000-0000-4000-8000-000000000001','estate',E'\t \n ')$$,'23514',NULL,'whitespace-only suggestion is rejected');
SELECT is((SELECT count(*) FROM public.list_my_location_suggestions('33333333-3333-4333-8333-333333333333')),1::bigint,'contributor can read own suggestion');
SELECT throws_ok($$SELECT * FROM public.list_my_location_suggestions('44444444-4444-4444-8444-444444444444')$$,'42501',NULL,'ownership mismatch is rejected');
SELECT throws_ok($$INSERT INTO app_private.location_suggestions (suggested_by,parent_location_id,kind,suggested_name,normalized_name) VALUES ('33333333-3333-4333-8333-333333333333','10000000-0000-4000-8000-000000000001','estate','Direct','direct')$$,'42501',NULL,'authenticated direct suggestion insert is denied');
SELECT throws_ok($$UPDATE app_private.location_suggestions SET status='approved'$$,'42501',NULL,'authenticated direct suggestion update is denied');
SELECT throws_ok($$DELETE FROM app_private.location_suggestions$$,'42501',NULL,'authenticated direct suggestion delete is denied');
SELECT throws_ok($$INSERT INTO app_private.admin_audit_log (action,target_table) VALUES ('forged','location_suggestions')$$,'42501',NULL,'authenticated cannot forge audit inserts');
SELECT throws_ok($$SELECT public.submit_location_suggestion('33333333-3333-4333-8333-333333333333','10000000-0000-4000-8000-000000000001','estate','TEST   ESTATE')$$,'23505',NULL,'case and repeated whitespace duplicate is rejected');
RESET ROLE;

SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
SELECT pg_catalog.set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',true);
SET LOCAL ROLE authenticated;
SELECT ok((SELECT count(*) FROM public.list_location_suggestions('55555555-5555-4555-8555-555555555555','pending',10,0))=1,'administrator can discover pending suggestions');
SELECT throws_ok($$SELECT public.moderate_location_suggestion('55555555-5555-4555-8555-555555555555',(SELECT id FROM public.list_location_suggestions('55555555-5555-4555-8555-555555555555','pending',10,0) LIMIT 1),'rejected',NULL)$$,'22023',NULL,'rejection requires a reason');
SELECT public.moderate_location_suggestion('55555555-5555-4555-8555-555555555555',(SELECT id FROM public.list_location_suggestions('55555555-5555-4555-8555-555555555555','pending',10,0) LIMIT 1),'rejected','Not sufficiently specific');
SELECT is((SELECT count(*) FROM public.list_location_suggestions('55555555-5555-4555-8555-555555555555','rejected',10,0)),1::bigint,'rejected suggestion is visible through admin wrapper');
SELECT throws_ok($$UPDATE app_private.admin_audit_log SET action='forged' WHERE action='location_suggestion_rejected'$$,'42501',NULL,'authenticated cannot modify audit');
SELECT throws_ok($$DELETE FROM app_private.admin_audit_log WHERE action='location_suggestion_rejected'$$,'42501',NULL,'authenticated cannot delete audit');
RESET ROLE;

SELECT is((SELECT status FROM public.list_location_suggestions('55555555-5555-4555-8555-555555555555','rejected',10,0) LIMIT 1),'rejected','rejection status is recorded');
SELECT is((SELECT review_reason FROM public.list_location_suggestions('55555555-5555-4555-8555-555555555555','rejected',10,0) LIMIT 1),'Not sufficiently specific','rejection reason is preserved');
SELECT is((SELECT reviewed_by FROM public.list_location_suggestions('55555555-5555-4555-8555-555555555555','rejected',10,0) LIMIT 1),'55555555-5555-4555-8555-555555555555'::uuid,'reviewer derives from verified subject');
SELECT ok((SELECT reviewed_at IS NOT NULL FROM public.list_location_suggestions('55555555-5555-4555-8555-555555555555','rejected',10,0) LIMIT 1),'decision timestamp is database controlled');
RESET ROLE;
SELECT is((SELECT count(*) FROM app_private.admin_audit_log WHERE action='location_suggestion_rejected'),1::bigint,'rejection creates one audit event');

INSERT INTO app_private.location_suggestions (suggested_by,parent_location_id,kind,suggested_name,normalized_name)
VALUES ('33333333-3333-4333-8333-333333333333','10000000-0000-4000-8000-000000000001','estate','Approval Estate','approval estate')
;
SELECT is((SELECT count(*) FROM app_private.location_suggestions WHERE suggested_name='Approval Estate'),1::bigint,'approval fixture exists');
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
SELECT pg_catalog.set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',true);
SET LOCAL ROLE authenticated;
SELECT public.moderate_location_suggestion('55555555-5555-4555-8555-555555555555',(SELECT id FROM public.list_location_suggestions('55555555-5555-4555-8555-555555555555','pending',10,0) WHERE suggested_name='Approval Estate' LIMIT 1),'approved',NULL);
RESET ROLE;
SELECT is((SELECT count(*) FROM app_private.admin_audit_log WHERE action='location_suggestion_approved'),1::bigint,'approval creates one audit event');
SELECT is((SELECT count(*) FROM app_private.location_catalog WHERE parent_location_id='10000000-0000-4000-8000-000000000001' AND normalized_name='approval estate'),1::bigint,'approval creates one catalogue identity');

CREATE FUNCTION pg_temp.fail_location_approval_audit() RETURNS trigger
LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'forced Migration 3 audit failure'; END; $$;
CREATE TRIGGER m3_force_approval_audit_failure
  BEFORE INSERT ON app_private.admin_audit_log
  FOR EACH ROW WHEN (NEW.action = 'location_suggestion_approved')
  EXECUTE FUNCTION pg_temp.fail_location_approval_audit();
INSERT INTO app_private.location_suggestions (suggested_by,parent_location_id,kind,suggested_name,normalized_name)
VALUES ('33333333-3333-4333-8333-333333333333','10000000-0000-4000-8000-000000000001','estate','Rollback Estate','rollback estate');
SELECT is((SELECT count(*) FROM app_private.location_suggestions WHERE suggested_name='Rollback Estate'),1::bigint,'rollback fixture exists');
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
SELECT pg_catalog.set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.moderate_location_suggestion('55555555-5555-4555-8555-555555555555',(SELECT id FROM public.list_location_suggestions('55555555-5555-4555-8555-555555555555','pending',10,0) WHERE suggested_name='Rollback Estate' LIMIT 1),'approved',NULL)$$,'P0001',NULL,'audit failure aborts approval');
RESET ROLE;
DROP TRIGGER m3_force_approval_audit_failure ON app_private.admin_audit_log;
SELECT is((SELECT status::text FROM app_private.location_suggestions WHERE suggested_name='Rollback Estate'),'pending','audit failure rolls back suggestion decision');
SELECT is((SELECT count(*) FROM app_private.location_catalog WHERE normalized_name='rollback estate'),0::bigint,'audit failure rolls back catalogue creation');

UPDATE app_private.location_catalog SET status='retired', retired_at=now()
 WHERE id='10000000-0000-4000-8000-000000000001';
INSERT INTO app_private.location_suggestions (suggested_by,parent_location_id,kind,suggested_name,normalized_name)
VALUES ('33333333-3333-4333-8333-333333333333','10000000-0000-4000-8000-000000000001','estate','Retired Parent Estate','retired parent estate');
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
SELECT pg_catalog.set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.moderate_location_suggestion('55555555-5555-4555-8555-555555555555',(SELECT id FROM public.list_location_suggestions('55555555-5555-4555-8555-555555555555','pending',10,0) WHERE suggested_name='Retired Parent Estate' LIMIT 1),'approved',NULL)$$,'23503',NULL,'approval rejects retired parent county');
RESET ROLE;
UPDATE app_private.location_catalog SET status='active', retired_at=NULL
 WHERE id='10000000-0000-4000-8000-000000000001';

INSERT INTO app_private.location_catalog (id,parent_location_id,kind,name,normalized_name,source,status,retired_at)
VALUES ('20000000-0000-4000-8000-000000000003','10000000-0000-4000-8000-000000000001','estate','Reactivation Estate','reactivation estate','approved_suggestion','retired',now());
INSERT INTO app_private.location_suggestions (suggested_by,parent_location_id,kind,suggested_name,normalized_name)
VALUES ('33333333-3333-4333-8333-333333333333','10000000-0000-4000-8000-000000000001','estate','Reactivation Estate','reactivation estate');
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
SELECT pg_catalog.set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',true);
SET LOCAL ROLE authenticated;
SELECT is(public.moderate_location_suggestion('55555555-5555-4555-8555-555555555555',(SELECT id FROM public.list_location_suggestions('55555555-5555-4555-8555-555555555555','pending',10,0) WHERE suggested_name='Reactivation Estate' LIMIT 1),'approved',NULL),'20000000-0000-4000-8000-000000000003'::uuid,'approval reuses retired catalogue UUID');
RESET ROLE;
SELECT is((SELECT status::text FROM app_private.location_catalog WHERE id='20000000-0000-4000-8000-000000000003'),'active','reactivated catalogue row is active');
SELECT is((SELECT retired_at FROM app_private.location_catalog WHERE id='20000000-0000-4000-8000-000000000003'),NULL::timestamptz,'reactivated catalogue row has no retirement timestamp');
SELECT is((SELECT count(*) FROM app_private.location_catalog WHERE parent_location_id='10000000-0000-4000-8000-000000000001' AND normalized_name='reactivation estate'),1::bigint,'reactivation does not create a duplicate');

SELECT * FROM finish();
ROLLBACK;
