-- Migration 3: independent location catalogue and suggestion moderation.
-- Property and property_version tables, location FKs, and historical snapshots
-- are intentionally deferred to Migration 4.

-- Migrations 1 and 2 leave these roles with no migration-principal SET
-- capability. Establish the same temporary, narrowly scoped ownership path
-- used by those migrations; the grants are revoked at the end of this file.
GRANT app_private_owner TO postgres WITH SET TRUE;
GRANT app_admin_governance_operator TO postgres WITH SET TRUE;
DO $check_location_owner_roles$
BEGIN
  IF NOT pg_catalog.pg_has_role(CURRENT_USER, 'app_private_owner', 'SET')
     OR NOT pg_catalog.pg_has_role(CURRENT_USER, 'app_admin_governance_operator', 'SET') THEN
    RAISE EXCEPTION 'Migration principal cannot SET ROLE to location function owners';
  END IF;
END;
$check_location_owner_roles$;

GRANT USAGE ON SCHEMA extensions TO app_private_owner, app_admin_governance_operator;

SET ROLE app_private_owner;

CREATE TYPE app_private.location_kind AS ENUM (
  'county', 'town', 'estate', 'neighbourhood'
);

CREATE TYPE app_private.location_catalog_status AS ENUM ('active', 'retired');

CREATE TYPE app_private.location_catalog_source AS ENUM ('seeded', 'approved_suggestion');

CREATE TYPE app_private.location_suggestion_status AS ENUM ('pending', 'approved', 'rejected');

CREATE TABLE app_private.location_catalog (
  id uuid PRIMARY KEY,
  parent_location_id uuid REFERENCES app_private.location_catalog(id) ON DELETE RESTRICT,
  kind app_private.location_kind NOT NULL,
  name text NOT NULL,
  normalized_name text NOT NULL,
  status app_private.location_catalog_status NOT NULL DEFAULT 'active',
  source app_private.location_catalog_source NOT NULL,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  retired_at timestamptz,
  CONSTRAINT location_catalog_name_nonempty CHECK (pg_catalog.char_length(pg_catalog.regexp_replace(name, '^[[:space:]]+|[[:space:]]+$', '', 'g')) BETWEEN 1 AND 160),
  CONSTRAINT location_catalog_normalized_nonempty CHECK (pg_catalog.char_length(normalized_name) BETWEEN 1 AND 160),
  CONSTRAINT location_catalog_root_kind CHECK ((kind = 'county' AND parent_location_id IS NULL) OR (kind <> 'county' AND parent_location_id IS NOT NULL)),
  CONSTRAINT location_catalog_retired_at_state CHECK ((status = 'retired' AND retired_at IS NOT NULL) OR (status = 'active' AND retired_at IS NULL))
);

CREATE UNIQUE INDEX location_catalog_root_name_uq
  ON app_private.location_catalog (kind, normalized_name)
  WHERE parent_location_id IS NULL;
CREATE UNIQUE INDEX location_catalog_child_name_uq
  ON app_private.location_catalog (parent_location_id, kind, normalized_name)
  WHERE parent_location_id IS NOT NULL;
CREATE INDEX location_catalog_parent_status_name_idx
  ON app_private.location_catalog (parent_location_id, status, normalized_name);
CREATE INDEX location_catalog_kind_status_name_idx
  ON app_private.location_catalog (kind, status, normalized_name);

CREATE TABLE app_private.location_suggestions (
  id uuid PRIMARY KEY DEFAULT extensions.gen_random_uuid(),
  suggested_by uuid REFERENCES app_private.profiles(id) ON DELETE SET NULL,
  parent_location_id uuid NOT NULL REFERENCES app_private.location_catalog(id) ON DELETE RESTRICT,
  kind app_private.location_kind NOT NULL,
  suggested_name text NOT NULL,
  normalized_name text NOT NULL,
  status app_private.location_suggestion_status NOT NULL DEFAULT 'pending',
  reviewed_by uuid REFERENCES app_private.profiles(id) ON DELETE SET NULL,
  reviewed_at timestamptz,
  review_reason text,
  created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
  CONSTRAINT location_suggestions_name_nonempty CHECK (pg_catalog.char_length(pg_catalog.regexp_replace(suggested_name, '^[[:space:]]+|[[:space:]]+$', '', 'g')) BETWEEN 1 AND 160),
  CONSTRAINT location_suggestions_normalized_nonempty CHECK (pg_catalog.char_length(normalized_name) BETWEEN 1 AND 160),
  CONSTRAINT location_suggestions_review_state CHECK (
    (status = 'pending' AND reviewed_by IS NULL AND reviewed_at IS NULL AND review_reason IS NULL)
    OR (status IN ('approved', 'rejected') AND reviewed_by IS NOT NULL AND reviewed_at IS NOT NULL)
  ),
  CONSTRAINT location_suggestions_rejection_reason CHECK (
    status <> 'rejected'
    OR (review_reason IS NOT NULL AND pg_catalog.char_length(pg_catalog.regexp_replace(review_reason, '^[[:space:]]+|[[:space:]]+$', '', 'g')) > 0)
  )
);

CREATE INDEX location_suggestions_status_parent_name_idx
  ON app_private.location_suggestions (status, parent_location_id, kind, normalized_name);
CREATE UNIQUE INDEX location_suggestions_equivalent_uq
  ON app_private.location_suggestions (parent_location_id, kind, normalized_name);
CREATE INDEX location_suggestions_owner_created_idx
  ON app_private.location_suggestions (suggested_by, created_at DESC);

CREATE OR REPLACE FUNCTION app_private.normalize_location_name(p_name text)
RETURNS text
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
SET search_path = ''
AS $$
  SELECT lower(regexp_replace(regexp_replace(p_name, '^[[:space:]]+|[[:space:]]+$', '', 'g'), '[[:space:]]+', ' ', 'g'))
$$;

REVOKE ALL ON FUNCTION app_private.normalize_location_name(text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION app_private.normalize_location_name(text) TO app_admin_governance_operator;

ALTER TABLE app_private.location_catalog
  ADD CONSTRAINT location_catalog_normalized_matches_name
  CHECK (normalized_name = app_private.normalize_location_name(name));
ALTER TABLE app_private.location_suggestions
  ADD CONSTRAINT location_suggestions_normalized_matches_name
  CHECK (normalized_name = app_private.normalize_location_name(suggested_name));

CREATE OR REPLACE FUNCTION app_private.location_catalog_validate_hierarchy()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_parent_kind app_private.location_kind;
  v_cursor uuid;
BEGIN
  IF NEW.kind = 'county' AND NEW.parent_location_id IS NOT NULL THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'County locations must be roots';
  END IF;
  IF NEW.kind <> 'county' AND NEW.parent_location_id IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Non-county locations require a parent';
  END IF;
  IF NEW.parent_location_id = NEW.id THEN
    RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Location cannot parent itself';
  END IF;
  IF NEW.parent_location_id IS NOT NULL THEN
    SELECT kind INTO v_parent_kind
      FROM app_private.location_catalog
     WHERE id = NEW.parent_location_id
     FOR UPDATE;
    IF v_parent_kind IS NULL THEN
      RAISE EXCEPTION USING ERRCODE = '23503', MESSAGE = 'Location parent does not exist';
    END IF;
    IF v_parent_kind <> 'county' THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Location parent must be a county';
    END IF;
  END IF;
  v_cursor := NEW.parent_location_id;
  WHILE v_cursor IS NOT NULL LOOP
    IF v_cursor = NEW.id THEN
      RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'Location hierarchy cycle detected';
    END IF;
    SELECT parent_location_id INTO v_cursor
      FROM app_private.location_catalog
     WHERE id = v_cursor;
  END LOOP;
  RETURN NEW;
END;
$$;

CREATE TRIGGER location_catalog_validate_hierarchy
  BEFORE INSERT OR UPDATE OF id, parent_location_id, kind ON app_private.location_catalog
  FOR EACH ROW EXECUTE FUNCTION app_private.location_catalog_validate_hierarchy();

CREATE OR REPLACE FUNCTION app_private.location_catalog_touch_updated_at()
RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN NEW.updated_at := pg_catalog.now(); RETURN NEW; END;
$$;

CREATE TRIGGER location_catalog_updated_at
  BEFORE UPDATE ON app_private.location_catalog
  FOR EACH ROW EXECUTE FUNCTION app_private.location_catalog_touch_updated_at();
CREATE TRIGGER location_suggestions_updated_at
  BEFORE UPDATE ON app_private.location_suggestions
  FOR EACH ROW EXECUTE FUNCTION app_private.location_catalog_touch_updated_at();

REVOKE ALL ON FUNCTION app_private.location_catalog_validate_hierarchy()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION app_private.location_catalog_touch_updated_at()
  FROM PUBLIC, anon, authenticated, service_role;

-- The catalogue is intentionally seeded in the migration so db reset works even
-- though this repository does not use a checked-in application seed fixture.
INSERT INTO app_private.location_catalog (id, kind, name, normalized_name, source)
VALUES
  ('10000000-0000-4000-8000-000000000001', 'county', 'Baringo', 'baringo', 'seeded'),
  ('10000000-0000-4000-8000-000000000002', 'county', 'Bomet', 'bomet', 'seeded'),
  ('10000000-0000-4000-8000-000000000003', 'county', 'Bungoma', 'bungoma', 'seeded'),
  ('10000000-0000-4000-8000-000000000004', 'county', 'Busia', 'busia', 'seeded'),
  ('10000000-0000-4000-8000-000000000005', 'county', 'Elgeyo-Marakwet', 'elgeyo-marakwet', 'seeded'),
  ('10000000-0000-4000-8000-000000000006', 'county', 'Embu', 'embu', 'seeded'),
  ('10000000-0000-4000-8000-000000000007', 'county', 'Garissa', 'garissa', 'seeded'),
  ('10000000-0000-4000-8000-000000000008', 'county', 'Homa Bay', 'homa bay', 'seeded'),
  ('10000000-0000-4000-8000-000000000009', 'county', 'Isiolo', 'isiolo', 'seeded'),
  ('10000000-0000-4000-8000-000000000010', 'county', 'Kajiado', 'kajiado', 'seeded'),
  ('10000000-0000-4000-8000-000000000011', 'county', 'Kakamega', 'kakamega', 'seeded'),
  ('10000000-0000-4000-8000-000000000012', 'county', 'Kericho', 'kericho', 'seeded'),
  ('10000000-0000-4000-8000-000000000013', 'county', 'Kiambu', 'kiambu', 'seeded'),
  ('10000000-0000-4000-8000-000000000014', 'county', 'Kilifi', 'kilifi', 'seeded'),
  ('10000000-0000-4000-8000-000000000015', 'county', 'Kirinyaga', 'kirinyaga', 'seeded'),
  ('10000000-0000-4000-8000-000000000016', 'county', 'Kisii', 'kisii', 'seeded'),
  ('10000000-0000-4000-8000-000000000017', 'county', 'Kisumu', 'kisumu', 'seeded'),
  ('10000000-0000-4000-8000-000000000018', 'county', 'Kitui', 'kitui', 'seeded'),
  ('10000000-0000-4000-8000-000000000019', 'county', 'Kwale', 'kwale', 'seeded'),
  ('10000000-0000-4000-8000-000000000020', 'county', 'Laikipia', 'laikipia', 'seeded'),
  ('10000000-0000-4000-8000-000000000021', 'county', 'Lamu', 'lamu', 'seeded'),
  ('10000000-0000-4000-8000-000000000022', 'county', 'Machakos', 'machakos', 'seeded'),
  ('10000000-0000-4000-8000-000000000023', 'county', 'Makueni', 'makueni', 'seeded'),
  ('10000000-0000-4000-8000-000000000024', 'county', 'Mandera', 'mandera', 'seeded'),
  ('10000000-0000-4000-8000-000000000025', 'county', 'Marsabit', 'marsabit', 'seeded'),
  ('10000000-0000-4000-8000-000000000026', 'county', 'Meru', 'meru', 'seeded'),
  ('10000000-0000-4000-8000-000000000027', 'county', 'Migori', 'migori', 'seeded'),
  ('10000000-0000-4000-8000-000000000028', 'county', 'Mombasa', 'mombasa', 'seeded'),
  ('10000000-0000-4000-8000-000000000029', 'county', 'Murang''a', 'murang''a', 'seeded'),
  ('10000000-0000-4000-8000-000000000030', 'county', 'Nairobi City', 'nairobi city', 'seeded'),
  ('10000000-0000-4000-8000-000000000031', 'county', 'Nakuru', 'nakuru', 'seeded'),
  ('10000000-0000-4000-8000-000000000032', 'county', 'Nandi', 'nandi', 'seeded'),
  ('10000000-0000-4000-8000-000000000033', 'county', 'Narok', 'narok', 'seeded'),
  ('10000000-0000-4000-8000-000000000034', 'county', 'Nyamira', 'nyamira', 'seeded'),
  ('10000000-0000-4000-8000-000000000035', 'county', 'Nyandarua', 'nyandarua', 'seeded'),
  ('10000000-0000-4000-8000-000000000036', 'county', 'Nyeri', 'nyeri', 'seeded'),
  ('10000000-0000-4000-8000-000000000037', 'county', 'Samburu', 'samburu', 'seeded'),
  ('10000000-0000-4000-8000-000000000038', 'county', 'Siaya', 'siaya', 'seeded'),
  ('10000000-0000-4000-8000-000000000039', 'county', 'Taita-Taveta', 'taita-taveta', 'seeded'),
  ('10000000-0000-4000-8000-000000000040', 'county', 'Tana River', 'tana river', 'seeded'),
  ('10000000-0000-4000-8000-000000000041', 'county', 'Tharaka-Nithi', 'tharaka-nithi', 'seeded'),
  ('10000000-0000-4000-8000-000000000042', 'county', 'Trans Nzoia', 'trans nzoia', 'seeded'),
  ('10000000-0000-4000-8000-000000000043', 'county', 'Turkana', 'turkana', 'seeded'),
  ('10000000-0000-4000-8000-000000000044', 'county', 'Uasin Gishu', 'uasin gishu', 'seeded'),
  ('10000000-0000-4000-8000-000000000045', 'county', 'Vihiga', 'vihiga', 'seeded'),
  ('10000000-0000-4000-8000-000000000046', 'county', 'Wajir', 'wajir', 'seeded'),
  ('10000000-0000-4000-8000-000000000047', 'county', 'West Pokot', 'west pokot', 'seeded');

ALTER TABLE app_private.location_catalog ENABLE ROW LEVEL SECURITY;
ALTER TABLE app_private.location_catalog FORCE ROW LEVEL SECURITY;
ALTER TABLE app_private.location_suggestions ENABLE ROW LEVEL SECURITY;
ALTER TABLE app_private.location_suggestions FORCE ROW LEVEL SECURITY;

RESET ROLE;

GRANT CREATE ON SCHEMA app_private TO app_admin_governance_operator;
SET ROLE app_admin_governance_operator;

CREATE OR REPLACE FUNCTION app_private.submit_location_suggestion(
  p_actor_id uuid, p_parent_location_id uuid, p_kind app_private.location_kind, p_suggested_name text
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid; v_parent app_private.location_catalog%ROWTYPE; v_subject uuid; v_normalized text;
BEGIN
  v_subject := app_private.request_subject();
  IF v_subject IS NULL OR v_subject <> p_actor_id THEN RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authenticated identity mismatch'; END IF;
  IF NOT EXISTS (SELECT 1 FROM app_private.profiles p JOIN app_private.user_roles r ON r.user_id=p.id WHERE p.id=v_subject AND p.status='active' AND r.role='contributor' AND r.revoked_at IS NULL) THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Active contributor role required';
  END IF;
  IF p_kind = 'county' THEN RAISE EXCEPTION USING ERRCODE = '23514', MESSAGE = 'County suggestions are not permitted'; END IF;
  SELECT * INTO v_parent FROM app_private.location_catalog WHERE id = p_parent_location_id FOR UPDATE;
  IF NOT FOUND OR v_parent.kind <> 'county' OR v_parent.status <> 'active' THEN RAISE EXCEPTION USING ERRCODE = '23503', MESSAGE = 'Active county parent required'; END IF;
  v_normalized := app_private.normalize_location_name(p_suggested_name);
  IF EXISTS (SELECT 1 FROM app_private.location_catalog WHERE parent_location_id=p_parent_location_id AND kind=p_kind AND normalized_name=v_normalized AND status='active') THEN RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'Location already exists'; END IF;
  INSERT INTO app_private.location_suggestions (suggested_by,parent_location_id,kind,suggested_name,normalized_name) VALUES (v_subject,p_parent_location_id,p_kind,pg_catalog.regexp_replace(p_suggested_name, '^[[:space:]]+|[[:space:]]+$', '', 'g'),v_normalized) RETURNING id INTO v_id;
  RETURN v_id;
END; $$;

CREATE OR REPLACE FUNCTION app_private.moderate_location_suggestion(
  p_actor_id uuid, p_suggestion_id uuid, p_decision app_private.location_suggestion_status, p_reason text DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE s app_private.location_suggestions%ROWTYPE; v_parent app_private.location_catalog%ROWTYPE; v_subject uuid; v_location_id uuid; v_reason text;
BEGIN
  v_subject := app_private.request_subject();
  IF v_subject IS NULL OR v_subject <> p_actor_id THEN RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authenticated identity mismatch'; END IF;
  IF NOT EXISTS (SELECT 1 FROM app_private.profiles p JOIN app_private.user_roles r ON r.user_id=p.id WHERE p.id=v_subject AND p.status='active' AND r.role='administrator' AND r.revoked_at IS NULL) THEN RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Active administrator role required'; END IF;
  SELECT * INTO s FROM app_private.location_suggestions WHERE id=p_suggestion_id FOR UPDATE;
  IF NOT FOUND OR s.status <> 'pending' THEN RAISE EXCEPTION USING ERRCODE = '40901', MESSAGE = 'Suggestion is not pending'; END IF;
  IF p_decision NOT IN ('approved','rejected') THEN RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Decision must approve or reject'; END IF;
  v_reason := NULLIF(pg_catalog.regexp_replace(p_reason, '^[[:space:]]+|[[:space:]]+$', '', 'g'), '');
  IF p_decision='rejected' AND v_reason IS NULL THEN RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Rejection reason required'; END IF;
  IF p_decision='approved' THEN
    SELECT * INTO v_parent
      FROM app_private.location_catalog
     WHERE id = s.parent_location_id
     FOR UPDATE;
    IF NOT FOUND OR v_parent.kind <> 'county' OR v_parent.status <> 'active' THEN
      RAISE EXCEPTION USING ERRCODE = '23503', MESSAGE = 'Suggestion parent county is no longer active';
    END IF;
    SELECT id INTO v_location_id FROM app_private.location_catalog WHERE parent_location_id=s.parent_location_id AND kind=s.kind AND normalized_name=s.normalized_name FOR UPDATE;
    IF v_location_id IS NULL THEN
      v_location_id := extensions.gen_random_uuid();
      INSERT INTO app_private.location_catalog (id,parent_location_id,kind,name,normalized_name,source) VALUES (v_location_id,s.parent_location_id,s.kind,s.suggested_name,s.normalized_name,'approved_suggestion');
    ELSE
      UPDATE app_private.location_catalog SET status='active', retired_at=NULL WHERE id=v_location_id;
    END IF;
  END IF;
  UPDATE app_private.location_suggestions SET status=p_decision, reviewed_by=v_subject, reviewed_at=pg_catalog.now(), review_reason=v_reason WHERE id=s.id;
  INSERT INTO app_private.admin_audit_log (actor_id, action, target_table, target_id, changed_fields, before_data, after_data, request_id)
  VALUES (v_subject, 'location_suggestion_' || p_decision::text, 'location_suggestions', s.id, ARRAY['status','reviewed_by','reviewed_at','review_reason'], pg_catalog.jsonb_build_object('status','pending'), pg_catalog.jsonb_build_object('status',p_decision::text,'location_id',v_location_id,'reason',v_reason), NULL);
  RETURN v_location_id;
END; $$;

CREATE OR REPLACE FUNCTION app_private.list_my_location_suggestions(p_actor_id uuid)
RETURNS TABLE (
  id uuid, parent_location_id uuid, kind app_private.location_kind,
  suggested_name text, status app_private.location_suggestion_status,
  reviewed_by uuid, reviewed_at timestamptz, review_reason text, created_at timestamptz
)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_subject uuid;
BEGIN
  v_subject := app_private.request_subject();
  IF v_subject IS NULL OR v_subject <> p_actor_id THEN RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authenticated identity mismatch'; END IF;
  RETURN QUERY SELECT s.id, s.parent_location_id, s.kind, s.suggested_name, s.status, s.reviewed_by, s.reviewed_at, s.review_reason, s.created_at
    FROM app_private.location_suggestions s WHERE s.suggested_by = v_subject ORDER BY s.created_at DESC;
END; $$;

CREATE OR REPLACE FUNCTION app_private.list_location_suggestions(
  p_actor_id uuid,
  p_status app_private.location_suggestion_status DEFAULT NULL,
  p_limit integer DEFAULT 50,
  p_offset integer DEFAULT 0
)
RETURNS TABLE (
  id uuid, suggested_by uuid, parent_location_id uuid,
  kind app_private.location_kind, suggested_name text,
  status app_private.location_suggestion_status,
  reviewed_by uuid, reviewed_at timestamptz, review_reason text,
  created_at timestamptz
)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_subject uuid;
BEGIN
  v_subject := app_private.request_subject();
  IF v_subject IS NULL OR v_subject <> p_actor_id THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Authenticated identity mismatch';
  END IF;
  IF p_limit < 1 OR p_limit > 100 OR p_offset < 0 THEN
    RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid pagination';
  END IF;
  IF NOT EXISTS (
    SELECT 1
      FROM app_private.profiles p
      JOIN app_private.user_roles r ON r.user_id = p.id
     WHERE p.id = v_subject
       AND p.status = 'active'
       AND r.role = 'administrator'
       AND r.revoked_at IS NULL
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Active administrator role required';
  END IF;
  RETURN QUERY
  SELECT s.id, s.suggested_by, s.parent_location_id, s.kind, s.suggested_name,
         s.status, s.reviewed_by, s.reviewed_at, s.review_reason, s.created_at
    FROM app_private.location_suggestions s
   WHERE p_status IS NULL OR s.status = p_status
   ORDER BY s.created_at DESC, s.id DESC
   LIMIT p_limit OFFSET p_offset;
END; $$;

RESET ROLE;
REVOKE CREATE ON SCHEMA app_private FROM app_admin_governance_operator;

REVOKE ALL ON TABLE app_private.location_catalog, app_private.location_suggestions FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE ON app_private.location_catalog TO app_admin_governance_operator;
GRANT SELECT, INSERT, UPDATE ON app_private.location_suggestions TO app_admin_governance_operator;
REVOKE ALL ON FUNCTION app_private.submit_location_suggestion(uuid,uuid,app_private.location_kind,text), app_private.moderate_location_suggestion(uuid,uuid,app_private.location_suggestion_status,text), app_private.list_my_location_suggestions(uuid), app_private.list_location_suggestions(uuid,app_private.location_suggestion_status,integer,integer) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION app_private.submit_location_suggestion(uuid,uuid,app_private.location_kind,text), app_private.moderate_location_suggestion(uuid,uuid,app_private.location_suggestion_status,text), app_private.list_my_location_suggestions(uuid), app_private.list_location_suggestions(uuid,app_private.location_suggestion_status,integer,integer) TO authenticated;

CREATE POLICY location_catalog_admin_all ON app_private.location_catalog FOR ALL TO app_admin_governance_operator USING (true) WITH CHECK (true);
CREATE POLICY location_catalog_owner_all ON app_private.location_catalog FOR ALL TO app_private_owner USING (true) WITH CHECK (true);
CREATE POLICY location_suggestions_owner_read ON app_private.location_suggestions FOR SELECT TO authenticated USING (suggested_by = app_private.request_subject());
CREATE POLICY location_suggestions_admin_read ON app_private.location_suggestions FOR SELECT TO app_admin_governance_operator USING (true);
CREATE POLICY location_suggestions_admin_all ON app_private.location_suggestions FOR ALL TO app_admin_governance_operator USING (true) WITH CHECK (true);
CREATE POLICY location_audit_insert ON app_private.admin_audit_log FOR INSERT TO app_admin_governance_operator WITH CHECK (
  CURRENT_USER = 'app_admin_governance_operator'
  AND action IN ('location_suggestion_approved','location_suggestion_rejected')
  AND actor_id = app_private.request_subject()
);
CREATE POLICY location_audit_governance_guard ON app_private.admin_audit_log AS RESTRICTIVE FOR INSERT TO app_admin_governance_operator WITH CHECK (
  CURRENT_USER = 'app_admin_governance_operator'
  AND actor_id = app_private.request_subject()
  AND action IN (
    'administrator_role_granted',
    'administrator_role_revoked',
    'administrator_role_restored',
    'founding_admin_removal_initiated',
    'founding_admin_removal_approved',
    'founding_admin_removal_blocked',
    'founding_admin_role_revoked',
    'location_suggestion_approved',
    'location_suggestion_rejected'
  )
);

CREATE VIEW public.active_location_catalog AS
  SELECT child.id, child.parent_location_id, child.kind::text AS kind, child.name
    FROM app_private.location_catalog AS child
   WHERE child.status = 'active'
     AND (
       child.kind = 'county'
       OR EXISTS (
         SELECT 1
           FROM app_private.location_catalog AS parent
          WHERE parent.id = child.parent_location_id
            AND parent.kind = 'county'
            AND parent.status = 'active'
       )
     );
REVOKE ALL ON public.active_location_catalog FROM PUBLIC;
GRANT SELECT ON public.active_location_catalog TO anon, authenticated;

CREATE FUNCTION public.submit_location_suggestion(p_actor_id uuid, p_parent_location_id uuid, p_kind text, p_suggested_name text)
RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
BEGIN
  RETURN app_private.submit_location_suggestion(p_actor_id,p_parent_location_id,p_kind::app_private.location_kind,p_suggested_name);
END; $$;
CREATE FUNCTION public.moderate_location_suggestion(p_actor_id uuid, p_suggestion_id uuid, p_decision text, p_reason text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
BEGIN
  RETURN app_private.moderate_location_suggestion(p_actor_id,p_suggestion_id,p_decision::app_private.location_suggestion_status,p_reason);
END; $$;
CREATE FUNCTION public.list_my_location_suggestions(p_actor_id uuid)
RETURNS TABLE (id uuid, parent_location_id uuid, kind text, suggested_name text, status text, reviewed_by uuid, reviewed_at timestamptz, review_reason text, created_at timestamptz)
LANGUAGE sql SECURITY INVOKER SET search_path = '' AS $$
  SELECT x.id, x.parent_location_id, x.kind::text, x.suggested_name, x.status::text, x.reviewed_by, x.reviewed_at, x.review_reason, x.created_at
  FROM app_private.list_my_location_suggestions(p_actor_id) AS x
$$;
CREATE FUNCTION public.list_location_suggestions(
  p_actor_id uuid, p_status text DEFAULT NULL, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0
)
RETURNS TABLE (id uuid, suggested_by uuid, parent_location_id uuid, kind text, suggested_name text, status text, reviewed_by uuid, reviewed_at timestamptz, review_reason text, created_at timestamptz)
LANGUAGE sql SECURITY INVOKER SET search_path = '' AS $$
  SELECT x.id, x.suggested_by, x.parent_location_id, x.kind::text, x.suggested_name,
         x.status::text, x.reviewed_by, x.reviewed_at, x.review_reason, x.created_at
    FROM app_private.list_location_suggestions(p_actor_id, p_status::app_private.location_suggestion_status, p_limit, p_offset) AS x
$$;
REVOKE ALL ON FUNCTION public.submit_location_suggestion(uuid,uuid,text,text), public.moderate_location_suggestion(uuid,uuid,text,text), public.list_my_location_suggestions(uuid), public.list_location_suggestions(uuid,text,integer,integer) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.submit_location_suggestion(uuid,uuid,text,text), public.moderate_location_suggestion(uuid,uuid,text,text), public.list_my_location_suggestions(uuid), public.list_location_suggestions(uuid,text,integer,integer) TO authenticated;

REVOKE app_private_owner FROM postgres;
REVOKE app_admin_governance_operator FROM postgres;
