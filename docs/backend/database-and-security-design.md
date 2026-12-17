# House-hunting Backend: Database and Security Design

**Status:** Proposal for review; no schema or database changes have been made.\
**Review basis:** Frontend source in `src/data`, `src/components`, and the App Router dashboards as inspected on 16 November 2026.\
**Backend target:** Supabase Auth, PostgreSQL, Storage, and Next.js 16 server-side application code.

## 1. Executive summary

The frontend already defines a useful product shape, but its persistence is demonstration-only. Demo sessions, favourites, submitted listings, report records, advertisements, user status, role changes, and platform settings use `sessionStorage`; initial records are compiled into TypeScript. Property browsing reads from the same demo contributor-property collection, so the backend should retain one canonical property identity and must not recreate separate contributor/admin/public collections.

Recommended architecture:

1. `auth.users` is the identity authority. One account may hold multiple trusted role grants and switches dashboards within its single authenticated session. A `profiles` row stores app profile/status fields; roles are never browser-controlled.
2. A stable `properties` row owns a listing identity, contributor owner, public slug and current publication pointer. Every submission/edit is a separate `property_versions` row. The public version remains unchanged while a new contributor version is reviewed.
3. Property images and amenity selections belong to a version. Image bytes live in a private Storage bucket; public delivery is generated only for the published version.
4. Saved properties, saved search preferences, authenticated reports, report events, advertisements, separately scoped settings, notification preferences and audit history have focused tables and narrowly scoped policies. Direct property enquiries remain phone/WhatsApp actions; no enquiry-history table is proposed.
5. Only intentionally exposed API objects belong in `public`; internal tables and privileged operations belong in a non-exposed schema. Every exposed table has RLS and explicit least-privilege grants. Transactional operations perform submission, review, publication, role and account transitions.
6. The Next.js server uses the user’s verified Supabase session for normal work. Privileged service credentials never enter browser code and are not used as a substitute for RLS.

The schema below is a proposal, not a migration. Approved decisions in this document are requirements; implementation-specific fields and open dependencies are identified in §11.

## 2. Existing frontend requirements and boundaries

### Confirmed workflows and data

| Area | Current frontend behavior and stored fields |
|---|---|
| Identity | Demo roles are `user`, `contributor`, and `admin`. Demo session contains name, email, optional phone, role and active marker. The demo profile switcher switches among three distinct hard-coded accounts after password confirmation; it is not a real session or role grant. The approved product model is one Auth account with multiple roles and dashboard switching among roles actually assigned. |
| User/profile management | Demo directory has name, email, optional phone, one active role per demo profile, `active`/`suspended`, and suspension reason. Registration dates are not reliable. Contributor access may be granted/revoked; role revocation preserves property ownership. Production supports multiple roles per Auth account. |
| Properties | `ContributorProperty` is the common record for contributor, admin and public views. It contains a UUID-like record ID, optional contributor ID/name, optional public slug, title/type, location, integer monthly rent, bedrooms/bathrooms/area, furnishing, parking, amenities, description, image/gallery, contact name/phone/WhatsApp, dates, review status, publication state, rejection/correction notes and histories. |
| Locations and rent | The form captures county, estate, optional street, and a location description. Rent is whole KSh. The current demo form still accepts KSh 1,000, which is a known frontend mismatch; the approved product/database minimum is KSh 3,500. Bedrooms and bathrooms are nonnegative integers; optional floor area, when supplied, must be positive. |
| Listing lifecycle | Current labels include Draft, Pending Review, Changes Requested, Rejected and Approved. Publication is separately published/unpublished. Approval is admin-only. Contributors can edit and resubmit their own records. A changed approved listing returns to review; the public record must not silently change. |
| Representative contact | Add/edit forms require a representative name and phone; WhatsApp is optional and must be international (`+` prefix). The demo property page has property-specific contact actions. Production requirement: only authenticated users may receive these details; anonymous views/data paths must omit them. Platform support contacts are separate. |
| Images | Contributor form accepts up to 10 JPG, PNG or WebP photos, 5 MB each; one image is designated cover. The demo stores image data URLs in browser storage. The backend must store bytes in Supabase Storage and metadata in PostgreSQL. |
| Favourites | Registered-user demo stores a list of public property identifiers. Save/remove are the only persisted favorite actions. |
| Search and enquiries | Property enquiry buttons intentionally open direct `tel:`/WhatsApp contact; no message is sent through the platform. Replace fictional “My Enquiries” with **My Search Preferences** for locations/estates, rent ranges, house types and bedroom counts. Keep this separate from Saved Properties. Do not create an enquiries table. |
| Reports | The demo public property page offers category/description submission and may allow logged-out use. Production requirement: only authenticated users may submit, with reporter identity derived from `auth.uid()`; anonymous submissions are denied. Categories cover the existing eight frontend categories. Admin lifecycle is open, under investigation, resolved and dismissed, with assignment and required resolution/dismissal notes. |
| Advertisements | Admin-managed business name, title, description, category, placement (Homepage, Property search, Rental guide), destination URL, creative, start/end dates and Draft, Scheduled, Active, Paused, Expired or Archived state. Campaign records and history are retained. No advertiser account or billing system exists. |
| Platform settings and notifications | Public support/name/description settings are distinct from admin-only settings and protected separately at database/API layers. User-controlled email preferences cover property submission/moderation updates and matching saved searches. Essential account/security notifications cannot be disabled. Existing demo toggles do not mean email is delivered. |
| Property options | Types: bedsitter, studio, apartment, maisonette, townhouse, bungalow, standalone house, other. Amenity examples include balcony, parking, security, fitted kitchen, pool, gym, generator and caretaker. Admin can add/deactivate; old listings must retain their values. |
| History | Review actions, rejection/correction messages and report decisions are represented in mutable browser arrays. A backend must make the event history append-only and preserve actor identity/time. |

### Current persistence limitations

- Property, user, role, report, ad and settings records are browser-session data layered over TypeScript demo records. They are not authoritative or shared across users/devices.
- Demo user IDs are currently email strings. Backend foreign keys must use Auth UUIDs, never email addresses.
- Sample property IDs/slugs are stable strings in the frontend; user-created demo IDs use `crypto.randomUUID()` when available. Backend IDs should be UUIDs, with a separate stable unique public slug.
- Public sample listings currently omit representative contact values. The submission form requires name/phone and optionally stores WhatsApp.
- Demo review dates are display strings rather than canonical timestamps. Store `timestamptz` in the backend and format for display in the frontend.
- The signup UI has a demo verification flow. Actual registration, confirmation and recovery must be implemented with Supabase Auth; browser demo verification is not evidence of verified identity.
- Current account deletion is a browser demo marker, not production deletion. Approved behavior is coordinated deletion of the account and all associated records, content and Storage objects. Any legally required retention exception must be identified and approved explicitly before implementation; no content is silently retained.

## 3. Proposed entity relationships

```mermaid
erDiagram
  AUTH_USERS ||--|| PROFILES : has
  AUTH_USERS ||--o{ USER_ROLES : assigned
  AUTH_USERS ||--o{ PROPERTIES : owns
  PROPERTIES ||--o{ PROPERTY_VERSIONS : contains
  PROPERTY_VERSIONS ||--o{ PROPERTY_VERSION_IMAGES : has
  PROPERTY_VERSIONS ||--o{ PROPERTY_VERSION_AMENITIES : selects
  PROPERTY_OPTION_CATALOG ||--o{ PROPERTY_VERSIONS : property_type
  PROPERTY_OPTION_CATALOG ||--o{ PROPERTY_VERSION_AMENITIES : amenity
  LOCATION_CATALOG ||--o{ LOCATION_CATALOG : parent
  LOCATION_CATALOG ||--o{ PROPERTY_LOCATION_DETAILS : selected
  PROPERTY_VERSIONS ||--|| PROPERTY_LOCATION_DETAILS : locates
  LOCATION_CATALOG ||--o{ LOCATION_SUGGESTIONS : county
  AUTH_USERS ||--o{ LOCATION_SUGGESTIONS : suggests
  PROPERTIES ||--o{ SAVED_PROPERTIES : saved
  AUTH_USERS ||--o{ SAVED_PROPERTIES : saves
  PROPERTY_VERSIONS ||--o{ PROPERTY_REVIEW_EVENTS : reviewed
  PROPERTIES ||--o{ REPORTS : reported
  AUTH_USERS o|--o{ REPORTS : reports
  REPORTS ||--o{ REPORT_EVENTS : changes
  AUTH_USERS ||--o{ ADVERTISEMENTS : manages
  AUTH_USERS ||--o{ SAVED_SEARCHES : configures
  SAVED_SEARCHES ||--o{ SAVED_SEARCH_LOCATIONS : includes
  SAVED_SEARCHES ||--o{ SAVED_SEARCH_PROPERTY_TYPES : includes
  AUTH_USERS ||--|| USER_NOTIFICATION_PREFERENCES : controls
  AUTH_USERS ||--o{ NOTIFICATION_QUEUE_MESSAGES : receives
  PLATFORM_PUBLIC_SETTINGS ||--|| PLATFORM_ADMIN_SETTINGS : configured
  AUTH_USERS ||--o{ ADMIN_AUDIT_LOG : acts
  FOUNDING_ADMIN_SLOTS o|--|| AUTH_USERS : designates
  AUTH_USERS ||--o{ FOUNDER_ADMIN_CHANGE_REQUESTS : target_or_requests
  FOUNDER_ADMIN_CHANGE_REQUESTS ||--o{ FOUNDER_ADMIN_CHANGE_APPROVALS : requires
  AUTH_USERS ||--o{ FOUNDER_ADMIN_CHANGE_APPROVALS : approves
```

`auth.users` is managed by Supabase and is not recreated. A private `founding_admin_slots` registry contains exactly three persistent slots and distinguishes founder designation from administrator role grants. Private approval state is required only for involuntary founding-administrator role removal. Voluntary administrator step-down is immediate and implemented in Migration 1. Restoration of administrator privileges requires authorization from one active original founder. A founder designation alone conveys no administrative capability. A suspended administrator cannot perform administrator operations; any active administrator may restore access to a suspended administrator. Suspension remains distinct from role changes, while who may initiate an administrator suspension and whether it bans sign-in/revokes sessions remain unresolved. Role changes never change founder designation or slot; founder account deletion vacates its slot without reassignment. The relationship to the published version is a constrained pointer from `properties` to one of its own `property_versions`; use a composite foreign key (or equivalent deferred constraint trigger) so a property cannot point to a version owned by another property.

## 4. Proposed PostgreSQL schema

### 4.1 Shared types and conventions

Use PostgreSQL `uuid` primary keys with `gen_random_uuid()` unless a small fixed singleton key is more suitable. Use `timestamptz` in UTC for all event times. Use `text` for user-authored descriptions and normalized phone values; do not store formatted dates. Use `bigint` integer KSh for monthly rent, never floating point. Keep generated enums/checks stable and change them through reviewed migrations.

Suggested enums/check domains:

- `app_role`: `registered_user`, `contributor`, `administrator`.
- `account_status`: `active`, `suspended`, `closed`.
- `property_option_kind`: `property_type`, `amenity`.
- `property_review_status`: `draft`, `pending_review`, `changes_requested`, `rejected`, `approved`, `superseded`.
- `property_publication_status`: `unpublished`, `published`.
- `report_category`: the eight current frontend categories, represented as stable snake-case values.
- `report_status`: `open`, `under_investigation`, `resolved`, `dismissed`.
- `advertisement_category` and `advertisement_placement`: the existing frontend values; do not add unsupported placements.
- `advertisement_status`: `draft`, `scheduled`, `active`, `paused`, `expired`, `archived`. Expiry may be calculated from dates for display, but the persisted lifecycle must also reach `expired` through a reliable scheduled transition; archive is a distinct admin action.
- `furnishing_status`: `furnished`, `unfurnished`, `semi_furnished`.
- `parking_status`: `available`, `not_available`, `street_parking` (validate mapping to the current form labels).

Schema placement is deliberate. Keep internal base tables (profiles, role grants, property owners/versions, reports, admin settings, audit events, deletion orchestration and other sensitive records) in a non-exposed schema such as `app_private`. `public` contains only deliberately exposed safe views and narrowly scoped API entry points. Enable RLS on every exposed table, use explicit least-privilege grants, and apply RLS defensively to private tables as well. Do not expose the private schema through PostgREST. Exposed mutation entry points use `SECURITY INVOKER`, derive the caller with `auth.uid()`, reject an actor UUID that differs from that identity, and delegate to narrowly scoped private operations. Private `SECURITY DEFINER` operations use the approved dedicated `NOLOGIN NOBYPASSRLS` owner, fixed empty `search_path`, schema-qualified references, revoked default PUBLIC execution and narrowly granted callers. Never rely on RLS alone to hide sensitive columns: use grants and safe views/RPCs.

### 4.2 `profiles`

One app profile for each `auth.users` UUID. Auth email remains in `auth.users` and is not a permanent key or duplicated authority.

| Column | Type | Rules |
|---|---|---|
| `id` | `uuid` | PK; FK to `auth.users(id)`; immutable. Coordinated account deletion removes the profile only after dependent records and Storage objects are handled. |
| `display_name` | `text` | Required, trimmed/non-empty; initialized from validated signup metadata. |
| `phone_e164` | `text` | Nullable; normalized E.164, validated by server. |
| `avatar_path` | `text` | Nullable private storage path; no arbitrary URL. |
| `status` | `account_status` | NOT NULL DEFAULT `active`; admin functions suspend/reactivate; authorized self-service or admin deletion marks Closed before purge. |
| `status_reason` | `text` | Nullable; admin-only; avoid putting unnecessary sensitive details here. |
| `status_changed_by` | `uuid` | Nullable FK `auth.users(id) ON DELETE SET NULL`. |
| `created_at`, `updated_at` | `timestamptz` | NOT NULL; `created_at DEFAULT now()`; update timestamp set by trigger. |
| `closed_at` | `timestamptz` | Nullable; transient fail-closed deletion state only. A Closed account cannot sign in or use the application and is purged by the coordinated deletion workflow; it is not a normal retained account state. |

Indexes: PK; `(status)` for account administration. Email searches should join Auth through a server/admin-only mechanism and must not create an email-based FK/index as identity.

### 4.3 `user_roles`

Trusted role grants; never populated from public signup metadata or a browser role field.

| Column | Type | Rules |
|---|---|---|
| `id` | `uuid` | PK DEFAULT `gen_random_uuid()`. |
| `user_id` | `uuid` | NOT NULL FK `profiles(id) ON DELETE CASCADE`; grants are deleted with the account. |
| `role` | `app_role` | NOT NULL. Signup may receive only `registered_user` from a fixed server/database path. |
| `granted_at` | `timestamptz` | NOT NULL DEFAULT `now()`. |
| `granted_by` | `uuid` | Nullable FK `profiles(id) ON DELETE SET NULL`; null only for controlled initial registration/bootstrap. |
| `revoked_at` | `timestamptz` | Nullable. |
| `revoked_by` | `uuid` | Nullable FK `profiles(id) ON DELETE SET NULL`. |
| `grant_source` | `text` | NOT NULL constrained source such as signup, contributor-management grant, controlled founding setup, or founding-admin appointment. |

Constraint/index: unique active grant per `(user_id, role)` using a partial unique index where `revoked_at IS NULL`; indexes on active `(user_id, role)` and `(role, user_id)`. Revocation records the role event; account deletion removes all grants. Contributor-role revocation does not delete or rewrite property ownership. Any administrator may voluntarily remove their own administrator grant without approval; Migration 1 implements this identity-bound operation. Granting or restoring administrator privileges to a former administrator requires authorization by one active original founder. Involuntary revocation of an ordinary administrator requires authorization by any one active founding administrator. Involuntary removal of a founding administrator may be initiated by one of the other two active founding administrators and requires independent approval by both other active founders; the target cannot initiate or approve, and an unavailable approver blocks the request. Founder designation and slot persist after voluntary step-down or involuntary role removal, but designation alone grants no capabilities. A suspended administrator cannot perform administrator operations; any active administrator may reactivate a suspended administrator without changing their role grants. Ordinary administrators cannot grant or revoke another account's administrator privileges. Trusted backend/database functions enforce these rules and append immutable audit records. Account deletion is separate and vacates the deleted founder's slot under §5.

### 4.3a Private `founding_admin_slots`

Private, non-API-exposed registry with exactly three persistent, pre-created ordinal slots and unique nullable `founder_user_id` references to `auth.users` (`ON DELETE SET NULL`). Auth deletion vacates the reference but does not delete the slot row. Store one-time bootstrap completion in a separate permanent marker with no founder foreign key; account deletion never resets it. The controlled bootstrap accepts three existing, properly provisioned Auth users, validates distinct UUIDs, and atomically binds the slots, grants initial administrator roles, records audit, and marks bootstrap complete. No email-verification requirement is inferred. The trusted-only function remains executable only by the database operator; its permanent completion marker causes every later attempt to fail. Never insert directly into `auth.users`, use email as a permanent ID, expose bootstrap to PostgREST/browser code, or leave a reusable bootstrap credential. Supabase provides Auth identities and administrative APIs; validation, atomic assignment, completion state, and denial of repeat execution are application/database responsibilities. Administrator grants/revocations do not change founder designation or slots. Vacant slots are never automatically filled or reassigned. Founder account deletion remains the separate coordinated deletion workflow in §5 and vacates but never transfers the deleted founder's slot.

**Migration 2 implementation:** the three rows are seeded with permanent slot numbers; `founder_user_id` is independent of `user_roles`, unique, and set to NULL by Auth deletion without deleting/reusing the slot. The private singleton `founding_admin_bootstrap_state` is insert-only and permanently records successful initialization. `founder_admin_removal_requests` stores pending/blocked/completed state; `founder_admin_removal_approvals` stores one approval per required slot. All four tables have RLS and FORCE RLS and are absent from the PostgREST schema list. Founder designation never appears as a permission grant.

**Trusted operator bootstrap procedure:** run only after Migration 2 is applied, through a direct trusted PostgreSQL session as database role `postgres`; this role alone receives EXECUTE on `app_private.bootstrap_founding_administrators(uuid,uuid,uuid)`. Do not call it through Supabase Auth, the Data API, `service_role`, or browser code. The operator first obtains three existing Auth UUIDs through a trusted Auth administration workflow and confirms they are provisioned with active profiles and the fixed `registered_user` grant. No email-confirmation state is checked or invented. From a secured `psql` session, enter the IDs interactively (the psql meta-command uses one leading backslash):

```psql
\prompt 'Founder UUID 1: ' founder_one
\prompt 'Founder UUID 2: ' founder_two
\prompt 'Founder UUID 3: ' founder_three
SELECT app_private.bootstrap_founding_administrators(
  :'founder_one'::uuid,
  :'founder_two'::uuid,
  :'founder_three'::uuid
);
```

The function verifies `session_user = 'postgres'`, three distinct UUIDs, three active provisioned profiles, the default registered-user role, vacant never-assigned slots, and no pre-existing active administrator grant. It serializes against role changes using the shared administrator advisory lock, assigns slots, grants administrator roles, appends an audit event without embedding founder UUIDs, and inserts the completion marker in one transaction. A failure rolls back all effects. A second execution is rejected permanently. The actual UUIDs are operator-supplied at runtime and must not be stored in migrations, source, test fixtures used outside local tests, or shell history. Hosted execution must verify the trusted direct-database principal and permissions for that environment before use; this procedure is locally verified only.

### 4.3b Founding-administrator removal approvals

Use private request state and independently authenticated approval records only for involuntary removal of a founding administrator's administrator grant. One of the other two active founding administrators initiates; both other active founding administrators approve. The affected founder cannot initiate or approve. If either required founder is unavailable, the request is blocked with no bypass. The final approval rechecks all actors, target role and slot, and last-active-administrator invariant in the same trusted transaction before revoking the role. Record initiation, each approval and final action as separate immutable audit events. Founder designation and slot remain unchanged.

Voluntary step-down is immediate and does not use an approval workflow: any administrator may remove their own administrator grant without approval, subject to the last-active-administrator safeguard. This identity-bound self-revocation is implemented in Migration 1 because it is the foundational trusted role-mutation path and exercises the authenticated identity bridge, role-grant integrity and shared last-active-administrator invariant. Migration 2 must use and test this operation; it must not create a duplicate step-down function. A founder who steps down retains the founder designation and slot but has no administrator authority from that designation alone. Restoration of administrator privileges is a separate role-grant operation authorized by one active original founder. Account suspension changes account status/access and is not role revocation; account deletion remains separately governed by §5, including slot vacancy and coordinated erasure.

### 4.4 `property_option_catalog`

One configurable catalog for property types and amenities, matching Platform Settings. Deactivate, do not delete referenced options.

| Column | Type | Rules |
|---|---|---|
| `id` | `uuid` | PK. |
| `kind` | `property_option_kind` | NOT NULL. |
| `label` | `text` | NOT NULL, trimmed/non-empty. |
| `normalized_key` | `text` | NOT NULL; normalized server-side. |
| `is_active` | `boolean` | NOT NULL DEFAULT `true`. |
| `sort_order` | `integer` | NOT NULL DEFAULT 0. |
| `created_at`, `updated_at` | `timestamptz` | NOT NULL defaults/trigger. |

Constraints/indexes: unique `(kind, normalized_key)`; index `(kind, is_active, sort_order)`. No ordinary DELETE. A referenced/deactivated option remains readable in historical versions; submission functions require a currently active option.

### 4.4a Location catalogue and suggestions

Locations are catalogue data, not arbitrary estate text on a property. The initial catalogue is seeded with all 47 officially recognized Kenyan counties. A location record may represent a county, town, estate, neighbourhood or another explicitly approved useful level. The first implementation should keep the hierarchy to a county and its child locations unless a real product requirement needs another level.

#### `location_catalog`

This is the single catalogue for selectable property locations. It is intentionally extensible without requiring separate tables for every geographic level.

| Column | Type | Rules |
|---|---|---|
| `id` | `uuid` | PK; stable internal identifier, never a name-based foreign key. |
| `parent_location_id` | `uuid` | Nullable self-FK to `location_catalog(id) ON DELETE RESTRICT`. Counties have NULL; child locations point directly to their county. |
| `kind` | enum/text | `county`, `town`, `estate`, `neighbourhood`, or another explicitly approved catalogue kind. |
| `name` | `text` | Required, trimmed and bounded canonical display name. |
| `normalized_name` | `text` | Server-generated deterministic comparison value: input is trimmed, runs matched by PostgreSQL's `[[:space:]]` regular-expression class are collapsed to one space, and the result is lowercased. This implementation does not claim full Unicode whitespace normalization, accent folding or fuzzy matching. |
| `status` | enum | `active` or `retired`. Retired rows remain addressable by existing properties but are not selectable for new submissions. |
| `source` | enum/text | `seeded` or `approved_suggestion`. |
| `created_at`, `updated_at` | `timestamptz` | Required. |
| `retired_at` | `timestamptz` | Nullable; set when retired. |

Counties are root rows: `kind = 'county'` requires `parent_location_id IS NULL`. Every current non-county kind requires a non-NULL parent whose `kind = 'county'`; the Migration 3 trigger enforces this one-level hierarchy on every insert or parent/kind change. It also rejects self-parenting and cycles, even though the current county-child rule makes deeper cycles impossible. Any future hierarchy expansion requires an explicitly approved parent-kind rule and a reviewed constraint/trigger change. The trusted property-version operation resolves the selected location's county parent and stores it with the version; it rejects a location that is not under the requested active county.

Uniqueness is scoped to the parent, kind and normalized name: `UNIQUE (parent_location_id, kind, normalized_name)`, with an equivalent unique rule for root counties where `parent_location_id IS NULL`. The uniqueness rule covers retired rows too, so re-adding an old name reuses/reactivates its stable row instead of creating a second identity. This prevents duplicates within a county while allowing the same name in different counties or at different approved kinds. Index `(parent_location_id, status, normalized_name)` for county-child lookups and `(kind, status, normalized_name)` for catalogue administration. The normalization rule is deterministic case/whitespace normalization only; distinct spellings, accents and official names remain distinct unless an administrator explicitly renames the canonical row.

#### `property_location_details`

Property versions reference a valid catalogue location and may supplement it with optional descriptive detail:

| Column | Type | Rules |
|---|---|---|
| `version_id` | `uuid` | PK/FK to `property_versions(id) ON DELETE CASCADE`. |
| `location_id` | `uuid` | NOT NULL FK to `location_catalog(id) ON DELETE RESTRICT`; must reference an active location at submission time. |
| `location_name_snapshot` | `text` | NOT NULL; server-copied canonical location name as displayed when this version is submitted. Never supplied as authoritative client data and never rewritten by a catalogue rename. |
| `street_details` | `text` | Nullable, bounded plain text for street/road/building/landmark details. |
| `created_at`, `updated_at` | `timestamptz` | Required. |

`street_details` supplements `location_id` and can never replace it. The submit operation copies the canonical `location_catalog.name` into `location_name_snapshot` in the same transaction. An edit can change location only through a new pending version, while the currently approved public version remains unchanged. Renaming a catalogue row updates only the canonical catalogue record; it must not update any version snapshot. Filtering, joins and search use `location_id` (and its county ancestor), never `location_name_snapshot` or street text as a location identity. Existing versions retain both their stable foreign key and historical submitted name if a catalogue row is renamed or retired.

#### `location_suggestions`

Contributors may propose a missing estate, neighbourhood, town or other approved kind. Suggestions are not catalogue rows and must never be returned by the selectable-location read operation.

| Column | Type | Rules |
|---|---|---|
| `id` | `uuid` | PK. |
| `suggested_by` | `uuid` | Nullable FK to `profiles(id) ON DELETE SET NULL` so coordinated account deletion can scrub the submitter; on creation it is always derived from `auth.uid()`, never trusted from the browser. |
| `parent_location_id` | `uuid` | NOT NULL FK to an active county row. |
| `kind` | enum/text | Same approved location-kind allowlist as the catalogue. |
| `suggested_name` | `text` | Required, trimmed, bounded plain text. |
| `normalized_name` | `text` | Server-generated using the same trim, repeated-whitespace collapse and case-folding rule as `location_catalog`; no accent folding or fuzzy matching. |
| `status` | enum | `pending`, `approved`, or `rejected`. |
| `reviewed_by` | `uuid` | Nullable FK to `profiles(id) ON DELETE SET NULL`; administrator only. |
| `reviewed_at` | `timestamptz` | Nullable; required once decided. |
| `review_reason` | `text` | Nullable for approval, required for rejection; bounded plain text. |
| `created_at`, `updated_at` | `timestamptz` | Required. |

Index `(status, parent_location_id, normalized_name)` and `(suggested_by, created_at DESC)`. A transaction must lock the county and check both catalogue rows of any status and unresolved suggestions using the same kind and normalized-name key. An exact match is reused: approval may reactivate a retired row, but it must not create a second identity. A conflicting kind or non-equivalent name requires rejection or a new reviewed suggestion. Approval atomically creates or reuses the catalogue row, records reviewer and decision, and prevents a conflicting catalogue row. Rejection records the reviewer, timestamp and non-empty reason but never makes the name selectable. Migration 3 currently prevents an equivalent rejected suggestion from being resubmitted because the suggestion uniqueness rule includes rejected rows; whether rejected equivalents should later be resubmittable is unresolved and must be decided before changing that rule.

Public and authenticated catalogue consumers receive only active catalogue rows. Pending suggestions are visible only to their submitter through an owner-scoped path and to authorized administrators through moderation; they are never property locations. Retiring a location is administrator-controlled and does not delete or invalidate existing property references. New versions cannot select a retired location, while existing approved listings continue to resolve their historical reference until an explicit property edit changes it.

RLS and grants follow the existing private-schema/API-boundary pattern. Public catalogue reads use a deliberately exposed read-only safe view or narrow invoker function returning active catalogue fields only. Anonymous clients receive no suggestions or moderation metadata. Authenticated active contributors may call a trusted operation to create a suggestion, with contributor role, account status and `suggested_by = auth.uid()` enforced; there is no raw client insert. Contributors may read only their own suggestions. Active administrators may list and decide suggestions through narrow invoker wrappers delegating to private `SECURITY DEFINER` operations. Those operations derive the verified actor, enforce administrator status/role, lock relevant rows, require a rejection reason, and append an audit event. Clients cannot set status, reviewer, timestamps, source or catalogue identifiers directly.

Migration 3 is the authoritative source for the 47 county rows: it inserts the fixed stable IDs and names as part of the migration, and a conflicting existing row causes the migration to fail rather than being silently ignored. Migrations are applied once by Supabase; the inline seed is not a second independently maintained seed source. `supabase/seed.sql` remains an intentionally empty configured local fixture entry point. Later reviewed migrations may add curated child locations or approved suggestions. Do not import browser storage or silently convert demo free-text locations.

**Migration boundary clarification:** Migration 3 implements this catalogue and suggestion infrastructure independently. Its implemented hierarchy is deliberately one level: county roots with direct town, estate or neighbourhood children. It does not claim arbitrary-depth hierarchy support and does not create `properties`, `property_versions`, property-location foreign keys or `location_name_snapshot`. Migration 4 will add the minimal property/version foundation, store the stable location reference and copy the canonical location name into the immutable version snapshot at submission time. Historical snapshot and property-location consistency tests therefore belong to Migration 4.

### 4.5 `properties`

Stable listing identity and ownership. This is the single record joined by public, contributor and admin workflows; it is not a second listing collection.

| Column | Type | Rules |
|---|---|---|
| `id` | `uuid` | PK DEFAULT `gen_random_uuid()`. |
| `owner_id` | `uuid` | NOT NULL FK `profiles(id) ON DELETE CASCADE`. Account deletion removes all owned properties and their associated content; no silent anonymization/ownership transfer. The owner is always set from `auth.uid()` inside a trusted submit operation, never accepted from the browser. |
| `public_slug` | `text` | NOT NULL, unique, lowercase slug check (e.g. `[a-z0-9]+(?:-[a-z0-9]+)*`); stable across edits/reviews. Assign safely at creation or first publication and never change without an explicit redirect/alias plan. |
| `current_version_id` | `uuid` | Nullable pointer to this property’s current draft/submission; composite FK to `(property_id, id)` in `property_versions`. |
| `published_version_id` | `uuid` | Nullable pointer to this property’s approved public snapshot; composite FK to `(property_id, id)`. |
| `publication_status` | `property_publication_status` | NOT NULL DEFAULT `unpublished`; CHECK `published` requires a non-null `published_version_id`. |
| `created_at`, `updated_at` | `timestamptz` | NOT NULL defaults/trigger. |
| `deleted_at` | `timestamptz` | Nullable soft-removal marker; removed rows are never in public views. |
| `deleted_by` | `uuid` | Nullable FK `profiles(id) ON DELETE SET NULL`. |

Indexes: unique slug; `(owner_id, updated_at DESC)`; `(publication_status, published_version_id)`; partial indexes for non-deleted published records. Keep an owner FK even when a contributor role is revoked. Role revocation is not ownership transfer.

### 4.6 `property_versions`

Immutable submitted content snapshots. An edit creates a new version; it does not mutate the approved public version.

| Column | Type | Rules |
|---|---|---|
| `id` | `uuid` | PK. |
| `property_id` | `uuid` | NOT NULL FK `properties(id) ON DELETE CASCADE`; composite UNIQUE `(property_id, id)` for same-property pointer constraints. |
| `version_number` | `integer` | NOT NULL CHECK `> 0`; UNIQUE `(property_id, version_number)`. Assigned transactionally under parent-row lock. |
| `submitted_by` | `uuid` | Nullable FK `profiles(id) ON DELETE SET NULL`; server fills from `auth.uid()`. Property ownership is held separately by `properties.owner_id`. Deleting a contributor cascades their owned property/version history; deleting an admin who edited another user's property scrubs the actor link without deleting that owner's content. |
| `review_status` | `property_review_status` | NOT NULL DEFAULT `draft`; status changes only through trusted functions. |
| `property_type_id` | `uuid` | NOT NULL FK `property_option_catalog(id) ON DELETE RESTRICT`, `kind='property_type'` enforced by trigger/function or a normalized subtype constraint. |
| `other_property_type` | `text` | Nullable; allowed only when type is `Other`. |
| `title` | `text` | NOT NULL, trimmed/non-empty. |
| `description` | `text` | NOT NULL, trimmed/non-empty; plain text, never trusted HTML. |
| `monthly_rent_kes` | `bigint` | NOT NULL CHECK `>= 3500`; whole KSh. |
| `county`, `estate` | `text` | NOT NULL, trimmed/non-empty. |
| `street` | `text` | Nullable. |
| `location_description` | `text` | NOT NULL, trimmed/non-empty. |
| `bedrooms`, `bathrooms` | `smallint` | NOT NULL CHECK `>= 0`. |
| `floor_area_sqm` | `numeric(10,2)` | Nullable; if present CHECK `> 0`. |
| `furnishing_status` | enum | NOT NULL. |
| `parking_status` | enum | NOT NULL. |
| `availability_text` | `text` | Nullable; preserve current availability copy without inventing a reservation workflow. |
| `representative_name` | `text` | NOT NULL, trimmed/non-empty; returned only to authenticated users through a narrowly scoped listing view/action. |
| `representative_phone_e164` | `text` | NOT NULL; server-normalized/validated phone; never included in anonymous API responses, views, search indexes, caches or image metadata. |
| `representative_whatsapp_e164` | `text` | Nullable; valid E.164 with country code when present; same authenticated-only boundary. Never substitute platform support contacts. |
| `created_at`, `updated_at` | `timestamptz` | NOT NULL defaults/trigger. |
| `submitted_at` | `timestamptz` | Nullable until first submission; set by submit/resubmit function. |

Constraints/indexes: `(property_id, version_number)` unique; FK type references a catalog row of type `property_type`; check `other_property_type` only for Other; rents/area/count constraints above. Index `(property_id, created_at DESC)`, `(review_status, submitted_at DESC)`, and type only if search/filter plans justify it. Add agreed server-side maximum lengths after product review; current frontend does not define all maximum lengths.

### 4.7 `property_version_amenities`

Normalized amenity selections per version; prevents storing a delimiter-separated string as the permanent data model.

| Column | Type | Rules |
|---|---|---|
| `version_id` | `uuid` | NOT NULL FK `property_versions(id) ON DELETE CASCADE`. |
| `amenity_id` | `uuid` | NOT NULL FK `property_option_catalog(id) ON DELETE RESTRICT`; must reference `kind='amenity'`. |
| `created_at` | `timestamptz` | NOT NULL DEFAULT `now()`. |

PK `(version_id, amenity_id)`, index `(amenity_id, version_id)`. New versions may select active amenities only; old selections remain valid after deactivation.

### 4.8 `property_version_images`

Metadata only; bytes stay in private Supabase Storage.

| Column | Type | Rules |
|---|---|---|
| `id` | `uuid` | PK. |
| `version_id` | `uuid` | NOT NULL FK `property_versions(id) ON DELETE CASCADE`. |
| `bucket_id` | `text` | NOT NULL DEFAULT `property-images`, CHECK fixed to the approved bucket. |
| `object_path` | `text` | NOT NULL, unique; generated server-side under the authenticated owner/property/version path. |
| `sort_order` | `smallint` | NOT NULL CHECK `>= 0`; UNIQUE `(version_id, sort_order)`. |
| `is_cover` | `boolean` | NOT NULL DEFAULT `false`; partial unique index `(version_id) WHERE is_cover`. |
| `content_type` | `text` | NOT NULL allowlist JPEG/PNG/WebP after decoding/re-encoding. |
| `byte_size` | `bigint` | NOT NULL CHECK `> 0` and no more than 5 MB per image. The current frontend label maps to `5 * 1024 * 1024` bytes (5 MiB); enforce that same threshold in upload validation, finalization and database metadata. |
| `width`, `height` | `integer` | NOT NULL CHECK `> 0`; additional pixel/dimension ceiling to be agreed. |
| `alt_text` | `text` | Nullable, plain text. |
| `uploaded_by` | `uuid` | Nullable FK `profiles(id) ON DELETE SET NULL`. |
| `created_at` | `timestamptz` | NOT NULL DEFAULT `now()`. |

At most 10 images per property version, with a maximum of 5 MB per image in JPG, PNG or WebP format. The submission function verifies at least one image and exactly one cover before marking a version pending. Constraints alone cannot guarantee exactly one cover at every intermediate upload step; enforce that invariant transactionally on submission.

### 4.9 `saved_properties`

One saved-property relation per user/property; no enquiry/message data.

| Column | Type | Rules |
|---|---|---|
| `user_id` | `uuid` | NOT NULL FK `profiles(id) ON DELETE CASCADE`; self-owned saved data is removed during account deletion. |
| `property_id` | `uuid` | NOT NULL FK `properties(id) ON DELETE CASCADE`. |
| `created_at` | `timestamptz` | NOT NULL DEFAULT `now()`. |

PK `(user_id, property_id)`, index `(user_id, created_at DESC)` and `(property_id)` if reverse counts are needed. Insert only while the property is published; users may remove their own row. Account deletion cascades this user's saved rows. Existing saved rows may remain if a property becomes unpublished, but the UI should show an unavailable state or omit it. This is distinct from saved search preferences.

### 4.9a `saved_searches`, `saved_search_locations`, and `saved_search_property_types`

These support the approved **My Search Preferences** feature. They are not enquiry records and do not duplicate `saved_properties`.

`saved_searches`: `id uuid PK DEFAULT gen_random_uuid()`, `user_id uuid NOT NULL FK profiles(id) ON DELETE CASCADE`, optional `label text`, nullable `min_rent_kes bigint` and `max_rent_kes bigint` (non-negative; if both set, min <= max), nullable `min_bedrooms smallint` and `max_bedrooms smallint` (non-negative; if both set, min <= max), `email_matches_enabled boolean NOT NULL`, `created_at`/`updated_at timestamptz NOT NULL`. Index `(user_id, updated_at DESC)`. Database operation verifies an active authenticated owner; deletion removes all searches. A match email is eligible only when both this per-search flag and the profile-level `email_saved_search_matches` preference are enabled; optional email opt-in defaults remain a deployment/product setting to define before enabling delivery.

`saved_search_locations`: `search_id uuid NOT NULL FK saved_searches(id) ON DELETE CASCADE`, `county text NOT NULL`, optional `estate text`; composite primary key `(search_id, county, estate)` (or a stable location-catalog FK if one is adopted). `saved_search_property_types`: `search_id uuid NOT NULL FK saved_searches(id) ON DELETE CASCADE`, `property_type_id uuid NOT NULL FK property_option_catalog(id) ON DELETE RESTRICT`, primary key `(search_id, property_type_id)` and check/type validation that the catalog item is a property type. Bedroom count/rent constraints are on the parent. Empty location/type selections must have defined semantics (unrestricted versus invalid) before API implementation.

### 4.9b `user_notification_preferences`

One row per profile, `user_id uuid PRIMARY KEY REFERENCES profiles(id) ON DELETE CASCADE`; booleans for `email_submission_receipts` (for contributors), `email_new_property_submissions` (for eligible administrators), `email_moderation_decisions` (for listing owners), and `email_saved_search_matches`; `updated_at timestamptz NOT NULL`. These preferences control only the stated optional email categories. Verification/recovery messages and other required account/security notifications are a separate mandatory category and cannot be disabled here. The private queue worker checks recipient role/relevance and optional preferences at send time; it bypasses optional preferences only for approved mandatory security events. This preference table is not itself a notification-delivery guarantee.

**Approved notification architecture:** a transaction that commits a reportable product event also enqueues a minimal message in a private Supabase Queue (`pgmq`/Supabase Queues). A server-only worker (for example, a protected Edge Function invoked by a scheduled worker) claims jobs, resolves the recipient from `auth.users`, checks current account state and preferences at send time, loads a fixed server-owned template, and sends through a server-configured email provider. Queue payloads contain event type, user/entity IDs, a deduplication key and timestamps—not caller-chosen recipient addresses, arbitrary HTML or secrets. Never send from the browser. Retry failures with idempotent handling and sanitized logs; queue delivery does not guarantee that an external email provider accepted or delivered a message, nor does it guarantee exactly-once email. Avoid relying on short-lived Edge Function background work as the durable queue.

Optional product email categories are: submission receipts to contributing users; new property submissions to eligible admin recipients; moderation decisions to the contributor who owns the listing; and matching listings for saved-search preferences. Each user can disable the categories relevant to them, and a per-search match toggle is combined with the profile-level saved-search preference. Supabase Auth handles configured verification/recovery messages; any other required account/security notification uses a mandatory high-priority server queue category and ignores optional preferences. This is a project requirement; do not assume Supabase Auth automatically generates every security notice. On account deletion, remove queued personal notifications and delivery metadata/content associated with that account. Any delivery log retained for another user's system event must be scrubbed and follow the approved retention schedule.

### 4.10 `property_review_events`

Append-only decision/submission history. It is separate from current version state so audit history cannot be overwritten by a contributor or admin edit.

| Column | Type | Rules |
|---|---|---|
| `id` | `uuid` | PK. |
| `property_id`, `version_id` | `uuid` | NOT NULL FKs to the associated property/version; enforce matching property. |
| `actor_id` | `uuid` | Nullable FK `profiles(id) ON DELETE SET NULL`, scrubbed on account deletion. |
| `actor_name_snapshot` | `text` | Nullable and scrubbed on account deletion; retaining identity/content requires an explicitly approved legal retention exception. |
| `action` | `text` or enum | NOT NULL, constrained to submitted, resubmitted, approved, rejected, changes_requested, admin edit, unpublished, restored, removed. |
| `from_status`, `to_status` | `property_review_status` | Nullable/required as applicable to each action. |
| `note` | `text` | Nullable; required for rejection/request-corrections; plain text. Scrub/delete actor-authored note if that actor's account is erased, unless a specific legal retention exception is approved. |
| `request_id` | `uuid` | Nullable correlation ID for support/audit. |
| `created_at` | `timestamptz` | NOT NULL DEFAULT `now()`. |

Indexes `(property_id, created_at DESC)`, `(version_id, created_at DESC)`, `(actor_id, created_at DESC)`. No ordinary UPDATE/DELETE grants; ordinary history is append-only. Coordinated account erasure is a privileged, separately audited purge that deletes owner content/history or scrubs actor identity where records belong to another account. Any retained identity or user content requires an explicitly approved legal exception; immutable-to-users does not mean exempt from approved deletion.

### 4.11 `reports` and `report_events`

`reports` is the current state; `report_events` is the immutable timeline.

| `reports` column | Type | Rules |
|---|---|---|
| `id` | `uuid` | PK. |
| `reference` | `text` | NOT NULL UNIQUE, generated opaque/non-sequential reference. |
| `reporter_id` | `uuid` | NOT NULL FK `profiles(id) ON DELETE CASCADE`; set exclusively from `auth.uid()`. Anonymous inserts are forbidden. The reporter may read a safe view of their own report/status but cannot change moderation state; report events remain admin-only. On reporter account deletion, their report and related history are deleted unless an explicit legal retention exception is approved beforehand. |
| `reporter_name`, `reporter_email` | `text` | Do not copy identity into redundant snapshots unless a defined requirement and retention policy justify it; never trust browser-supplied identity. |
| `property_id` | `uuid` | Nullable FK `properties(id) ON DELETE SET NULL`. |
| `property_version_id` | `uuid` | Nullable FK `property_versions(id) ON DELETE SET NULL`, to identify the content reported where applicable. |
| `category` | enum | NOT NULL, one of the current report categories. |
| `description` | `text` | NOT NULL, trimmed/non-empty, bounded by agreed input limits. |
| `status` | enum | NOT NULL DEFAULT `open`. |
| `assigned_admin_id` | `uuid` | Nullable FK `profiles(id) ON DELETE SET NULL`. |
| `created_at`, `updated_at` | `timestamptz` | NOT NULL defaults/trigger. |

Indexes `(status, created_at DESC)`, `(category, status, created_at DESC)`, `(property_id)`, `(reporter_id, created_at DESC)`; full-text search on reference/title/reporter can be added after query requirements are measured.

| `report_events` column | Type | Rules |
|---|---|---|
| `id` | `uuid` | PK. |
| `report_id` | `uuid` | NOT NULL FK `reports(id) ON DELETE CASCADE` during reporter-account erasure. |
| `actor_id` | `uuid` | Nullable FK `profiles(id) ON DELETE SET NULL`. |
| `actor_name_snapshot` | `text` | Nullable, scrubbed on account deletion unless an explicitly approved legal exception applies. |
| `action` | enum/text | NOT NULL: submitted, assigned/investigating, resolved, dismissed, note. |
| `from_status`, `to_status` | report enum | Nullable as appropriate. |
| `note` | `text` | Nullable; required for resolution/dismissal. Scrub/delete actor-authored note when that actor is erased, unless an explicit legal exception applies. |
| `created_at` | `timestamptz` | NOT NULL DEFAULT `now()`. |

Index `(report_id, created_at)`. No ordinary UPDATE/DELETE grants; immutable during ordinary report lifecycle. A controlled account-erasure operation may delete a reporter's report/event rows or scrub content where a record belongs to another subject. Authenticated report creation derives `reporter_id` from `auth.uid()` and checks active account state. An authenticated reporter can read only a safe view of their own report and current status; it excludes assignment data, investigation notes and admin-only history. The read permission does not allow changes. Administrators can read every report and event through the admin interface; report events remain admin-only. Anonymous requests receive no report submission path. Reporter account deletion cascades its report records and events unless a pre-approved legal retention exception applies; other reporters' reports about a property deleted with its owner may retain the report with property/version references cleared and property-derived snapshots scrubbed, subject to the same explicit retention review.

### 4.12 `advertisements`

Admin-managed only; no advertiser accounts, billing or analytics.

| Column | Type | Rules |
|---|---|---|
| `id` | `uuid` | PK. |
| `business_name`, `title` | `text` | NOT NULL, trimmed/non-empty. |
| `description` | `text` | NOT NULL, plain text. |
| `category` | enum | NOT NULL, current supported categories. |
| `placement` | enum | NOT NULL: homepage, property search, rental guide. |
| `destination_url` | `text` | NOT NULL; server validation permits only absolute HTTP/HTTPS URLs; reject `javascript:`, `data:`, credentials in URL and malformed/unsafe destinations. |
| `creative_bucket`, `creative_path` | `text` | NOT NULL; private ad creative bucket/path, not a user-supplied URL. |
| `starts_at`, `ends_at` | `timestamptz` | NOT NULL; CHECK `starts_at < ends_at`. |
| `status` | enum | NOT NULL; values Draft, Scheduled, Active, Paused, Expired, Archived; transitions are admin-managed except scheduled start/expiry transitions. Require an explicit initial state in the admin operation. |
| `created_by`, `updated_by` | `uuid` | Nullable FK `profiles(id) ON DELETE SET NULL`. |
| `created_at`, `updated_at` | `timestamptz` | NOT NULL defaults/trigger. |
| `archived_at` | `timestamptz` | Nullable; archival retains campaign and history. Ads are not permanently deleted through normal management. |

Indexes `(placement, status, starts_at, ends_at)` and `(created_at DESC)`. A separate append-only `advertisement_events` table records create/edit/schedule/activate/pause/expire/archive actions and actor/time. Lifecycle: Draft is editable and never served; an admin schedules with start/end timestamps; Scheduled becomes Active when `starts_at` arrives; Active becomes Expired at `ends_at`; admin Pause suppresses delivery at any point; resuming a Paused campaign returns it to Scheduled, Active or Expired according to the time window; Archive suppresses delivery and retains the campaign/history. The admin “delete” action is an audited archive, not physical deletion. Public views independently require `status='active' AND starts_at <= now() AND now() < ends_at`, so a delayed/missed scheduler never serves an ineligible ad. A monitored scheduled job performs Scheduled→Active and Active→Expired transitions and appends system-attributed events. All three supported placements are Homepage, Property Search and Guide; where a placement is not yet integrated publicly, its record remains admin-configured but is not served. No advertiser billing system is in scope.

`advertisement_events`: `id uuid PK`, `advertisement_id uuid NOT NULL FK advertisements(id) ON DELETE CASCADE`, nullable actor UUID, action/status transition, minimized note, and `created_at timestamptz`; index `(advertisement_id, created_at DESC)`. Admin-managed history is append-only during normal operation. Campaigns/history are retained when archived. Account erasure removes the actor identity/snapshot; the campaign itself is not owned by an advertiser account. Any exception to removing personal data from history must be explicitly approved as legally required.

### 4.12a Private account deletion orchestration

Use a private `account_deletion_jobs`/outbox record for idempotent orchestration, with opaque job UUID, target Auth UUID, requester/authorization context, stage, retries, timestamps and sanitized failure code. This table is not exposed through PostgREST; only a least-privileged server worker/function can access it. The job must not retain profile content or secrets. Keep it only while deletion is incomplete; on completion erase the target identity from the job or delete the job, subject to approved operational retention. A Closed profile is a fail-closed in-progress state, never a usable final account.

### 4.13 Platform settings

Separate public support details from private operational preferences so RLS/column exposure is clear.

**`platform_public_settings`** is a singleton row (`id smallint PRIMARY KEY CHECK (id=1)`) with `platform_name text NOT NULL`, `description text NOT NULL`, nullable `support_email text`, `support_phone_e164 text`, `support_whatsapp_e164 text`, `updated_at timestamptz NOT NULL`, and nullable `updated_by uuid REFERENCES profiles(id) ON DELETE SET NULL`. Public support information is intentionally public. Validate contact values server-side; blank means unavailable. Public users receive SELECT only through the safe exposed view, not the private base table; administrators update through an admin-checked function. No INSERT/DELETE from clients.

**`platform_admin_settings`** is a separate singleton keyed by its own fixed ID, containing `allow_pending_edits boolean`, `approved_edits_require_review boolean`, `rejected_listings_can_resubmit boolean`, and applicable option/configuration values; add `updated_at`, `updated_by`. Only administrator-authorized server/API/database operations may read or update it. Do not place private flags in the public settings view or allow anonymous reads. Per-user notification preferences and role-based recipient eligibility are enforced by the notification worker. Listing workflow values are enforced by database operations, not merely displayed in UI.

The public settings API must expose only the public singleton fields. Keep both singleton base tables in the private schema if convenient; expose public fields through a safe public view with only the required columns and explicit grants. Admin settings must never be selectable through the anonymous/public view or a broad client grant.

### 4.14 `admin_audit_log`

Append-only administrative/security history, distinct from domain review/report events.

| Column | Type | Rules |
|---|---|---|
| `id` | `uuid` | PK. |
| `actor_id` | `uuid` | Nullable FK `profiles(id) ON DELETE SET NULL`. |
| `actor_name_snapshot` | `text` | Nullable and scrubbed when the actor's account is deleted, unless a specific legally required retention exception is approved in advance. |
| `action` | `text` | NOT NULL, constrained by application event vocabulary. |
| `target_table`, `target_id` | `text`, `uuid` | `target_table` NOT NULL; nullable `target_id`, intentionally not FK. Erasure deletes or scrubs references to the deleted account/content; the non-FK must not become a way to retain deleted identifiers. |
| `changed_fields` | `text[]` | NOT NULL DEFAULT empty; avoid secrets and unnecessary PII. |
| `before_data`, `after_data` | `jsonb` | Nullable, minimized/redacted; never include passwords, auth tokens, signed URLs or secrets. Account erasure purges user content and scrubs identifying snapshots/actor/target references; retaining any user content/identity requires an explicit legal exception. |
| `request_id` | `uuid` | Nullable correlation ID. |
| `created_at` | `timestamptz` | NOT NULL DEFAULT `now()`. |

Indexes `(created_at DESC)`, `(actor_id, created_at DESC)`, `(target_table, target_id, created_at DESC)`. Only controlled functions/triggers insert. The action vocabulary includes administrator grant, restoration, voluntary self-step-down, involuntary revocation, founder-removal initiation, each required approval, final role change, account suspension/reactivation and completed/blocked outcomes. For involuntary founder removal, record initiator, both distinct approvals and final action as separate immutable events linked by request ID. For ordinary-administrator involuntary removal, record the authorizing active founder; for restoration, record the authorizing original founder. Voluntary step-down records the actor and resulting role change without approval events. Account-status suspension events must not imply that an administrator role or founder slot changed.

## 5. Roles, identity and account lifecycle

### Confirmed frontend model

The demo UI presents role/profile switching, but production identity is one Auth account. The actual roles are Registered User, Contributor/Agent and Administrator. Contributor Management grants/revokes contributor access; user suspension is separate from role revocation. The approved product rules below supersede demo-only protections and require server/database enforcement.

### Recommended backend role model

Use **multiple role grants per Auth account**, not one mutable `profiles.role` field. A single sign-in supports switching among dashboards only for roles actually assigned to that account. Signup grants only `registered_user`; additional roles are granted through authorized operations. Capabilities are additive and derived from trusted database records for `auth.uid()`. No browser storage, URL, JavaScript state, user-editable Auth metadata, request body or forged request is an authority. Typing `/admin`, editing storage, modifying JavaScript or forging requests must never grant administrator access. Server checks and database/RLS/function checks independently enforce every protected action.

Advantages: granting contributor access does not remove saved-home capability; revoking contributor access does not delete or transfer listings; administrator rights can be constrained without changing account identity. The exact dashboard/default-role UX needs product approval.

### Role transitions and first administrator

- Signup creates a profile and only the fixed `registered_user` grant. A trusted Auth trigger may copy validated name/phone metadata into `profiles`; it must ignore all role/status/admin metadata.
- Contributor grant/revoke occurs through an admin-only RPC/server action, checks `auth.uid()` has active administrator role and active profile, takes a row lock, writes role grant/revocation plus audit atomically, and leaves listing ownership/history intact.
- Establish **exactly three founding administrators** through the controlled, one-time, atomic operator bootstrap defined in §4.3a. Do not use email as a permanent identifier or signup metadata. The bootstrap is unavailable to public clients and disabled after successful initialization.
- Granting administrator privileges to an ordinary account and revoking an ordinary administrator's privileges each require authorization from one active founding administrator; no second founder is required. Appointed administrators cannot independently grant or revoke administrator privileges.
- Voluntary step-down: any administrator, including a founding administrator, may remove their own administrator grant without approval, subject to the last-active-administrator safeguard. For a founder, designation and slot remain unchanged. Record the actor and resulting role change in immutable audit history.
- Voluntary step-down is implemented by Migration 1's identity-bound `step_down_administrator` operation. A founder who has stepped down retains designation and slot but has no administrator capability unless an active administrator grant is restored.
- Restoration of administrator privileges to a former administrator, including a former founding administrator, requires authorization by one active original founder. No second approval is required. A founder's designation by itself does not authorize administrator operations. Restore the administrator grant without changing founder designation or slot.
- Involuntary ordinary-administrator revocation requires authorization by any one active founding administrator and is audited.
- Involuntary founding-administrator removal remains a separate protected flow: one of the other two active founding administrators initiates, and both other active founding administrators independently approve. The target cannot initiate or approve. If either approver is unavailable, the request is blocked. Audit initiation, each approval and final role change. Founder designation and slot remain unchanged.
- Account suspension is not role revocation. A suspended administrator cannot perform administrator operations, regardless of retained administrator grants or founder designation. Any active administrator may restore access to a suspended administrator through a trusted status operation. That reactivation authority is distinct from restoring a former administrator role, which requires an active original founder. Every status-changing operation checks the acting administrator's active account and role server-side and database-side.
- Founder account deletion is separate from administrator-role revocation. It follows the existing self/admin coordinated deletion workflow and last-active-administrator safeguard; on completed deletion, the slot becomes vacant and is not transferred or refilled. An account deletion is not routed through the two-founder role-removal process. If no active founder remains, appointed administrators cannot grant/revoke administrator privileges; no emergency recovery path is approved.

### Suspended users and published properties

`profiles.status='active'|'suspended'|'closed'` is the database authorization gate. A suspension immediately blocks contributor actions and all administrator operations through server checks and RLS/functions, even if role grants and founder designation remain. An Auth ban may additionally improve sign-in UX but cannot replace database denial. Suspension does not automatically hide owned listings. An administrator deliberately chooses to keep an approved listing published, unpublish it, or soft-remove it. Any active administrator may restore access to a suspended administrator through a trusted reactivation operation. Reactivation restores only the permissions associated with still-active role grants; it does not restore a revoked administrator grant.

Account suspension changes `profiles.status` and blocks access according to the account lifecycle rules; it is not administrator-role revocation. A suspended administrator cannot initiate, approve or execute administrator operations. Any active administrator may reactivate a suspended administrator; the target's role grants and founder designation are unchanged by suspension/reactivation. The authorization policy for initiating an administrator suspension, whether suspension should also ban sign-in or revoke sessions, and appeal/support UX remain unresolved. Any operation that makes an active administrator inactive must use the shared last-active-administrator lock and invariant check.

`closed` is the temporary, fail-closed state at the start of coordinated deletion. It blocks sign-in/access and must progress to removal of the Auth identity and associated records; it is not an ordinary durable account state. If deletion partially fails, keep access blocked and retry safely rather than restoring a usable account.

### Account deletion and data erasure

Both a user (self-deletion) and an authorized administrator may request account deletion. Before closing the account, a locked database operation checks that deleting/suspending/revoking its administrator role will not leave zero active administrators. If it would, the operation fails and an active replacement must first be established; the guard applies to self-deletion and admin-deletion actions. A server-only orchestration process verifies the actor and target, marks the account Closed, and blocks all sensitive requests through profile/RLS/function checks before starting an idempotent deletion job. It enumerates and removes owned property records, all property versions/review content, associated image metadata and Storage uploads, saved properties, saved searches/locations/types, profile data, role grants, reports authored by that account, notification preferences/deliveries, queued notifications, and other account-related data. It then removes the Supabase Auth identity through the server-only Admin API. No content is kept merely because an event table is normally append-only.

Storage deletion and Auth Admin API deletion cannot be treated as one PostgreSQL transaction. Use a fail-closed saga: pass the last-active-admin guard; mark Closed; collect object paths from trusted records; delete Storage objects through the Storage API; transactionally purge dependent database content/history and scrub identities in records belonging to other users; delete Auth identity; then verify no attributable rows/objects remain. Make each stage idempotent, retryable and internally monitored; do not report completion until all stages succeed. Storage deletion must precede Auth deletion because Supabase Auth may reject deletion while the user owns Storage objects. Auth deletion invalidates refresh sessions but does not immediately invalidate already-issued access JWTs, so RLS, trusted functions and server checks must reject requests for a Closed/missing profile until those tokens expire. If a report by another user references a property deleted with its owner, preserve only the other reporter's report if permitted, clear the property/version link and remove property-derived snapshots/content. Purge the deleting user's own report and event content by default. Deleting a founder permanently vacates that founder slot; it is not reassigned to a replacement or appointed administrator.

Append-only audit requirements do not silently override erasure. Scrub actor UUID/name and user content from surviving operational audit rows, or delete rows that are solely associated with the deleted account. **Legal retention exception policy:** before implementation, legal review must identify each legally required exception and record its specific legal basis, record/data classes, minimum fields, purpose, access controls, retention deadline, deletion method and accountable owner. No exception is presumed for audits, complaints, reports, backups or security logs; retain only the minimum legally required information, review the exception periodically, and delete it when the obligation ends. If no legal obligation is confirmed, erase the data. Backups are addressed in §9; restored backups must replay deletion records before being returned to service.

### Session handling

Replace the demo context/sessionStorage with Supabase Auth. In Next App Router, use a server-side Supabase client backed by request cookies, refresh sessions through the supported Next integration, and load assigned roles from trusted records for `auth.uid()`. Dashboard switching is only a UI context switch among those roles, not a new login or authorization grant. Check session, account state and role in server components/actions and again in database RLS/functions. Keep public publishable keys only where required; never expose service-role/secret keys. Browser routes and UI are not security boundaries.

## 6. RLS and permission model

### Permission meanings

- `S` SELECT; `I` INSERT; `U` UPDATE; `D` DELETE.
- **Public view** means a narrow API view/RPC that returns published listing fields only; representative name, phone and WhatsApp are excluded from every anonymous response path.
- **RPC only** means no direct table write grant. A PostgreSQL function validates caller identity/status/role/ownership and performs a transaction.
- “Contributor” means active account with contributor role; “registered user” means active account with registered role. With multiple roles, capabilities are the union. **Suspended** is a state overlay and denies all private writes even if role grants remain.
- Anonymous visitors can browse safe approved listing fields and active ads. They cannot obtain representative contact details, submit reports, inspect account records or read private settings. Reports require an active authenticated identity.

### RLS matrix by table

Every listed table has `ENABLE ROW LEVEL SECURITY` (and `FORCE ROW LEVEL SECURITY` where compatible with owner/function design), explicit `REVOKE` of broad defaults, and only necessary `GRANT`s. No policy means no access.

| Table | Anonymous | Active registered user | Active contributor | Active administrator | Suspended account |
|---|---|---|---|---|---|
| `profiles` (private base; exposed safe self/admin APIs only) | None | S own safe fields; U own display name/phone/avatar only | Same | S through authorized admin interface; limited changes via RPC | No sensitive access or writes; only deletion/status UX if required |
| `user_roles` | None | S own grants only | S own grants only | S all; no direct DML. Self step-down needs no approval; restoration requires authorization from any one original founder; ordinary-admin involuntary revocation requires one active founder; involuntary founder removal requires one other active founder to initiate plus independent approval by both other active founders; trusted operations and immutable audit required | S own grant/status summary only; no writes |
| `founding_admin_slots` (private) | None | None | None | No direct table access; role changes do not change founder designation/slot; only controlled bootstrap binds and account deletion vacates slots | None |
| `founder_admin_removal_requests` and `founder_admin_removal_approvals` (private) | None | None | None | No direct table access; involuntary removal initiated by one of the other two active founders and requires separate approval by both; target cannot initiate/approve; no bypass; immutable audit records each stage | None |
| `property_option_catalog` | S active options | S active options | S active options | S/I/U; deactivate not delete referenced rows | S active options as public browsing; no writes |
| `properties` | S published rows through safe view; no representative details | Same safe listing fields plus authenticated contact action/view | S published rows plus own listings if contributor; contacts only through authenticated APIs | S all through admin API | Safe public listing fields only; no contributor actions |
| `property_versions` | S published version fields excluding representative name/phone/WhatsApp | Same plus representative contacts only for published listings | S own versions and authorized review context; contacts as needed | S all through admin API | Safe public fields only; no private version/contact data |
| `property_version_amenities` | S only published-version selections via view | Same | S selections for own versions | S all | Published view only |
| `property_version_images` | S published image metadata/bytes through gated delivery; contact metadata is never embedded | Same | S own metadata; upload/read own authorized paths | S metadata; signed review access | Published image delivery only; no private uploads/read |
| `saved_properties` | None | S/I/D own; no U | Same if this account also has registered-user capability; otherwise none | Same if user role granted; admin status alone grants none | S own only if needed for account export; no I/U/D |
| `property_review_events` | None | None | S own property history; no writes | S all; append via review functions only | None for private owner history; admin only |
| `reports` | No SELECT/INSERT/UPDATE/DELETE | S own safe fields; I through authenticated operation deriving reporter from `auth.uid()`; no U/D | Same | S all; state transition through admin RPC | S own safe fields only; no submit/U/D |
| `report_events` | None | None; no writes | None; no writes | S all; append via report workflow RPC | None; no writes |
| `advertisements` | S active/date-valid fields through public view only | Same | Same | S/I/U through admin-only operations; archive instead of deleting; worker performs only scheduled transitions | Public active view only |
| `advertisement_events` | None | None | None | S through admin API; append through admin lifecycle or scheduled worker only | None |
| `platform_public_settings` | S support/name/description fields | S same | S same | S/U via admin RPC | S same public fields |
| `platform_admin_settings` (private base) | None | None | None | S/U via server-only admin authorization and narrow operation | None |
| `saved_searches`, `saved_search_locations`, `saved_search_property_types` | None | S/I/U/D own | Same if role also includes registered user | No access by virtue of admin alone | No writes; deletion/export path only as explicitly implemented |
| `user_notification_preferences` | None | S/U own optional categories; essential security notices immutable | Same | S/U own preferences; platform operational recipient configuration separate | No writes |
| Private notification queue (`pgmq`) | None | No direct access | No direct access | No direct access; trusted product-event operations enqueue, server worker consumes/acks/retries | No access; worker-only consume/ack/retry |
| `account_deletion_jobs` (private) | None | No direct access; request status via scoped server action only | Same | No direct access except authorized deletion request/status; worker-only mutation | No access except completion of own request through safe status endpoint |
| `admin_audit_log` (private) | None | None | None | S through audited admin API; INSERT by trusted operations; no ordinary U/D; privileged erasure only scrubs identifying data as required | None; erasure scrubs identifiers/content subject to the approved legal-retention policy |

### Operation specifics and defense in depth

- `auth.uid()` is the only source of caller UUID. Ownership checks compare it to `properties.owner_id` inside policies and again inside mutation functions. Never accept an owner/user/reporter/admin UUID as authority from browser payloads.
- **Approved identity bridge:** the exposed API entry point is `SECURITY INVOKER` and calls `auth.uid()` as the authenticated PostgREST role. For operations accepting an actor UUID, the wrapper rejects the request unless that UUID equals `auth.uid()`. It delegates only to a private, narrowly granted `SECURITY DEFINER` operation. The private operation independently derives the subject from PostgREST's verified request claim settings and rejects a mismatch; it never treats the argument alone as identity. This pattern was validated with actual local Data API requests (see §14.1). Do not grant the function owner access to the `auth` schema, membership in `authenticated`/`service_role`, or `BYPASSRLS` to implement it.
- Helper functions such as `is_active_user()` and `has_role()` must be small, schema-qualified, stable, and safe under RLS. If `SECURITY DEFINER` is required to avoid recursive role-table policies, set an empty/fixed `search_path`, fully qualify every object, revoke PUBLIC execute, grant only required roles, and prevent caller-controlled arguments from selecting another user's identity.
- Keep administrator-role operations distinct in trusted database code. Voluntary self-step-down requires no approval. Restoring administrator privileges to any former administrator, and involuntary revocation of an ordinary administrator, each require one active original founder's authorization. Involuntary founding-administrator removal uses a dedicated request/approval path: one of the other two active founders initiates, both other active founders independently approve, and the target cannot initiate or approve. The final approval rechecks actors, target grant/slot and last-active-admin invariant, then revokes the grant and writes the final audit event atomically. Preserve founder designation and slot. Do not expose generic role mutation that bypasses these rules.
- Account suspension is a distinct status operation. Do not encode the superseded two-founder suspension process. Administrator-specific suspension authorization and reactivation remain unresolved and must not be exposed until approved. Any eventual status transition that makes an administrator inactive must acquire the shared transaction-scoped advisory lock before relevant row locks, recheck the active count in the trusted transaction, and commit status plus audit atomically.
- Define an active administrator as an Auth-linked profile with `status='active'` and an unrevoked `administrator` role grant. Founder status is not required. Every operation that can reduce this count—including administrator-role revocation and account closure, and any future approved suspension operation—must use the same lock and reject a result of zero. Administrator grants/restorations use the same lock to serialize membership changes. No direct table-write path may bypass these operations. Founder account deletion uses the separate account-deletion path and slot-vacating rule.
- Anonymous property results come from a public-safe view that joins `published_version_id` to an approved version and filters `publication_status='published' AND deleted_at IS NULL`. This view must omit representative name/phone/WhatsApp, owner IDs, private versions, rejection/correction notes, review history and draft images. A separate authenticated-only operation/view may return the contacts for a published property after validating the active Auth session. Test every anonymous REST/RPC/SSR/cache/search path for contact leakage.
- Only deliberately exposed safe views/wrappers belong in the configured API schema. Private base tables and privileged functions are outside PostgREST exposure. Exposed tables have RLS plus explicit grants; internal tables also receive defense-in-depth RLS. Public wrappers must not become alternate privileged paths. No broad `anon`/`authenticated` table DML.
- A contributor cannot insert review events, set `review_status='approved'`, set `published_version_id`, alter `publication_status`, or assign `owner_id`. Admin review functions check active admin membership even if called directly through RPC.
- A suspended contributor fails server checks, RLS and mutation functions immediately. Their already-published properties remain visible unless an administrator separately keeps them published, unpublishes or soft-removes them.
- Supabase `service_role` bypasses RLS. Never use it for ordinary user mutation paths. Any unavoidable server-only task (including Auth identity deletion or Storage cleanup) is narrowly scoped, logged, secret-managed, and separately tested; it does not replace explicit actor/target authorization. Sensitive operations/functions reside in the private schema, use fixed empty `search_path`, schema-qualified references and explicit grants.

## 7. Transaction-safe property and admin workflows

Do not expose mutable status columns as generic client updates. Use typed RPC/server actions with a transaction, row locks where concurrent transitions can race, database constraints and append-only events.

### Submit property

`submit_property(payload, image_manifest)` derives owner from `auth.uid()`, verifies active profile and contributor role, validates the active property type/amenities, normalizes contacts, checks KSh and numeric bounds, verifies image ownership/count/one cover, creates `properties` if needed, creates a new `property_versions` row in `pending_review`, inserts amenity/image metadata, updates `current_version_id`, and appends a `submitted` event. A parent-row lock/sequence constraint prevents duplicate version numbers. Client-supplied owner, approval state, public pointer, review history and dates are ignored.

### Edit and resubmit

- Editing a draft creates/replaces an unsubmitted draft version according to an explicit rule; do not mutate an immutable submitted version.
- Editing pending/changes-requested/rejected content creates a new version. The previous decision and rejection/correction note remain in history. A resubmission is explicitly marked pending review and appends an event.
- The DB checks current role/status, owner equality, settings that enable the operation and active catalog options. A rejected listing can be resubmitted only if `rejected_listings_can_be_resubmitted` is true.
- Editing an approved listing creates a pending version; it does not change `published_version_id`. The old approved version remains public until approval of the new version or an explicit admin unpublish. This preserves the existing public snapshot.
- Anonymous listing responses omit representative name, phone and WhatsApp. Return those details only through a signed-in, active-user path; audit search, SSR, cache and every API/view path for leakage.

### Review

`review_property_version(property_id, version_id, decision, note)` locks the property/version, verifies caller active administrator, ensures the version is the current pending submission and is not already finalized, and validates decision requirements. Approve requires an inspected/current pending version; the function marks it approved, updates the publication pointer/status, supersedes the previous approved snapshot only after switching the pointer, and appends review + audit events. Reject and request-corrections require a non-empty message, set the version’s state and append immutable events. Duplicate/replayed decisions fail safely with a conflict result rather than applying twice.

### Publication management

Separate from approval. `set_property_publication(property_id, published|unpublished)` is admin-only, locks the parent, and allows publish/restore only when the pointed version is approved and the property is not removed. Unpublish retains the approved version and history but removes it from public results. It can never approve a pending/rejected version. Every operation writes a review/domain event and admin audit entry.

### Admin edits and removal

Admin corrections to an approved listing also create a new version and leave the current published pointer unchanged. The new version must pass the approved review/inspection transition before it can replace the published snapshot; an admin cannot directly overwrite public content. Admin soft-removal/unpublication is a deliberate separate action. Account deletion permanently removes the owner's property content, versions, images/uploads and associated records through the coordinated deletion workflow. Do not report deletion complete until database, Storage and Auth stages are verified.

### Account and content deletion

Use the self/admin deletion orchestrator and last-active-administrator safeguard specified in §5. Mark the account Closed and deny sensitive requests before deletion; enumerate only trusted Storage paths; delete Storage objects through the Storage API before Auth deletion; transactionally purge owned records/content and scrub shared event/audit references; delete the Auth identity; verify absence and retry safely. Supabase Auth deletion does not invalidate an already-issued access JWT immediately, so the Closed/missing-profile check remains mandatory in server operations, RLS predicates and trusted functions until token expiry. Clear property version pointers before cascading versions, or use a reviewed deferred constraint. Deleting a founder permanently vacates the slot; founder authority is not transferred. Apply the legal retention exception policy in §5 and the backup deletion-reconciliation procedure in §9; no audit, report, image or user content is retained by default.
### Concurrency and idempotency

Use `SELECT ... FOR UPDATE` on parent/version/report rows for status transitions. Verify expected current status in the same transaction. Accept a caller-generated idempotency UUID for submission/report/deletion requests and store it with a unique constraint when retry duplication is a risk. Never trust a UI “busy” flag as duplicate protection.

## 8. Storage security

### Property image bucket

Create a private bucket `property-images`. Recommended object key: `<auth.uid>/<property_uuid>/<version_uuid>/<random_uuid>.<normalized-ext>`. The server/RPC derives the first segment from `auth.uid()`; reject path traversal, arbitrary bucket names and user-supplied paths. Keep image metadata in `property_version_images` and use FK/transaction checks to ensure object path, owner and version agree.

Approved limits: at most 10 images per version, 5 MB per image (the current UI threshold is 5 MiB / 5,242,880 bytes), JPG/PNG/WebP; one explicit cover. Enforce size/extension/MIME at Storage upload as an early filter, but do not treat client MIME as proof. A trusted upload/finalization endpoint must inspect magic bytes, decode the image, enforce agreed maximum dimensions/pixel count, re-encode to an allowed raster format, strip EXIF/location metadata, and reject SVG/HTML/polyglot or malformed content. Dimension ceiling and total per-listing/account storage quota need owner approval. Add rate/quota controls and orphan cleanup.

### Ownership, reads and lifecycle

- Storage `objects` RLS insert/select/delete checks `bucket_id`, `auth.uid()` path prefix, active contributor, property ownership, and version state. Prevent writes to another contributor’s prefix. Admin inspection uses a server-side, short-lived signed URL after admin role check. Account-deletion workers remove objects through the Storage API, not direct SQL, before Auth-user deletion. Representative contact data is never embedded in public image metadata or URLs.
- Pending/draft/rejected/correction images remain private and are never signed for public delivery.
- Public listing rendering requests image URLs from a server route that verifies `properties.published_version_id` and that the requested image belongs to that version. Return short-lived signed URLs; do not generate a URL from arbitrary client paths. Public photos are effectively shareable while a signed URL is valid, which is an accepted limited exposure for published content. Contact data must never leak through public page source, caches, search or signed URL parameters.
- Replacing/removing photos creates a new version and metadata set; do not overwrite an object used by the currently published version. Abandoned objects may be removed by a guarded cleanup job. Account deletion removes all uploads attached to the account's content and verifies object deletion; ordinary history retention does not override this requirement except for an explicitly approved legal exception.

### Advertisement creatives

Use a separate private `advertisement-creatives` bucket and admin-only upload policy. Validate/re-encode with the same image pipeline. Public creative delivery checks active status, placement and time range before signing. Do not mix ad creatives into property gallery paths or make an ad resemble a property listing.

## 9. Security controls across layers

| Concern | Database/Supabase enforcement | Next.js/server enforcement | Frontend role |
|---|---|---|---|
| Authentication/session | Supabase Auth UUID/JWT; Auth confirmation enabled; RLS evaluates authenticated identity. | Supabase SSR session refresh and server-side route/action checks; safe redirects; secure production cookie settings. | Forms and navigation only; no auth role truth in browser state. |
| Password policy | Current config specifies min 8 and `lower_upper_letters_digits_symbols`; Auth enforces on signup and password updates/recovery. | Surface Auth weak-password errors without logging password values. Ensure reset/change UI calls Auth password update so backend policy applies. | Shared checklist mirrors 8 chars, lower, upper, digit and exactly supported symbols; confirmation match is UX only. |
| Roles/suspension | Private trusted role grants, three-slot founder registry and `profiles.status`; RLS/functions derive role from `auth.uid()` and require Active status. | Verify session/status/assigned role for every action; founder appointment requires an active one of the three founders; admin checks repeat in DB. | Role switch only selects an assigned dashboard; URLs, storage and JS state grant nothing. |
| Ownership | RLS predicates compare `auth.uid()` to owner; FK/constraints; controlled functions set owner. | Validate resource and user session before RPC. Use user's JWT, not a service-role bypass. | Client may display owner labels but cannot choose owner. |
| SQL injection | Supabase parameterized PostgREST/RPC; fixed SQL statements; check constraints. | Supabase query builder and bound RPC arguments; no SQL string interpolation. Dynamic identifiers, if unavoidable, must use strict allowlists/identifier quoting. | No raw SQL. |
| Input validation | CHECKs, enums, FKs, unique indexes, transaction functions enforce invariants. | Runtime schema validation for all untrusted form/API/RPC inputs; normalize phone/email/slug; validate URL and file metadata. Reject oversized bodies. | Immediate feedback; never treated as security control. |
| Schemas and SQL functions | Only intentional safe API objects in exposed `public`; all exposed tables RLS-enabled and explicitly granted. Internal tables/privileged functions remain in a non-exposed schema. `SECURITY DEFINER` only where required; `SET search_path = ''`; schema-qualify all objects; revoke PUBLIC execute. | Call authorized operations through authenticated server clients; no service-role bypass for normal mutations. | No privileged keys or direct status writes. |
| XSS/unsafe URLs | Store descriptions as plain text; URL scheme checks in trusted logic. | React escaping; never render user text as HTML; sanitize if a future rich-text feature is approved. Allow only HTTP(S) ad destinations, validate redirects and use `rel="noopener noreferrer"` for external new tabs. | Render as text, not HTML. |
| CSRF/CORS | RLS/JWT still required; CORS is not authorization. | For cookie-authenticated Server Actions/API mutations, validate `Origin`/Host against configured site origins, use SameSite cookies and framework CSRF protections. CORS allowlist exact app origins; no wildcard credentialed CORS. | Do not issue privileged cross-origin requests. |
| Rate limiting | Existing Supabase Auth rate limits; DB uniqueness/idempotency. Reports are authenticated only and still require per-account/IP abuse controls. | Per-IP/account limits for signup, recovery, authenticated report submission, image upload, saved-search matching delivery and admin high-risk actions; use gateway/Edge/WAF. Generic recovery responses. | Disable repeat-clicks while pending; not a rate limit. |
| Email delivery | Auth confirmation/recovery and rate limits; local SMTP capture in dev. Optional property submission/moderation and matching-search email respects user preferences; essential security email cannot be disabled. | Deliver via Supabase Auth/custom SMTP or verified server worker; protect endpoints, constrain recipient/template selection, prevent injection, rate-limit, monitor bounces and suppressions. | State preference clearly; do not promise delivery until integrated. |
| Error handling/logging | RLS failures and constraints return safe codes; audit writes. | Map expected errors to generic user messages; retain structured internal logs with request ID and sanitized context. Never log passwords, tokens, service keys, full auth headers or signed URLs. | Do not expose stack traces or SQL errors. |
| Audit | Append-only for ordinary operation, private and narrowly readable. Erasure workflow deletes account-owned histories or scrubs identities/user content in shared records; only explicit legally required exceptions may be retained. | Correlation IDs and minimal audit events; redact PII/secrets. Account deletion is tested against all event/audit tables. | Display only authorized history. |
| Backups/recovery | Backups contain personal data and are not a silent retention exception. They require an explicitly approved retention/expiry policy; deletion must propagate through expiry or another verified mechanism. Any legally required backup retention must be documented before implementation. Restored backups must replay deletion markers and re-run erasure verification before serving traffic. | Automate encrypted backups; document restore procedure, RPO/RTO, backup retention and deletion handling. Monitor application errors, Auth failures, suspicious activity, database/storage failures and deletion-job failures. Separate dev/staging/production and periodically test restores. | Show service errors/retry safely, never assume local cache is durable. |

For email confirmation/recovery, the local `local_smtp` capture service remains appropriate for development and sends no real email. Keep production SMTP credentials only in Supabase/server secret management, never `.env` committed to Git or `NEXT_PUBLIC_*` variables.

### Project operations requirements and Supabase provider boundaries

**Project requirements (mandatory; not Supabase guarantees):**

- Maintain separate local/development, staging and production projects, credentials, Auth redirect URLs, email settings, data and Storage buckets. Never use production user data in staging without an approved privacy process; use synthetic fixtures by default.
- Run automated encrypted backups with a written retention schedule. The schedule must cover PostgreSQL and the actual Storage objects, not only database metadata. Document ownership, encryption/key access, restore runbooks, verification steps and deletion reconciliation.
- Meet a project-level **RPO of no more than 24 hours** and **RTO of no more than 8 hours**, measured end-to-end for the app's database, Auth identity state, Storage objects and critical configuration. These are internal service objectives; they are not claims that Supabase provides or contractually guarantees those values. Select/contract for provider capabilities and demonstrate compliance in periodic restore exercises.
- Periodically restore into an isolated environment, measure achieved RPO/RTO, verify app/API/Auth/Storage consistency, run the deletion reconciliation process, then record the result and corrective actions. Set restore-test frequency in the operations runbook.
- Keep a minimal deletion-reconciliation ledger outside the database restore boundary so restoring a pre-deletion backup cannot resurrect erased users/content. It must contain no property/report content, be strongly access-controlled, and be retained only for the approved backup-retention window. Because even a pseudonymous identifier may remain personal data, legal review must approve its basis, representation and expiry; if no lawful basis exists, choose another verified erasure-compatible backup design before launch. Before restored data is served, replay deletions against DB/Auth/Storage and verify absence.
- Replaying a deletion marker prevents resurrection but does **not** erase personal data from the backup itself. Account deletion is not complete while attributable content remains recoverable from a retained backup. The backup design must support deletion/cryptographic erasure of that account's backup content or wait for all containing backups to expire under the approved retention schedule, and verify completion. If the selected managed-backup product cannot meet this requirement, resolve an independently controlled/crypto-erasure-compatible design before accepting production accounts. Do not label an operational backup copy a legal exception without the documented legal basis required by §5.

**Supabase documented capabilities/limitations (verified 17 November 2026; re-check plan and contract before production):**

| Area | Documented provider capability or limit | Project design consequence |
|---|---|---|
| Database backups | Supabase documentation describes automatic daily backups on Pro, Team and Enterprise with plan-specific retention, and PITR as a paid add-on. Current published periods are 7/14/30 days for those tiers. This is product documentation, not a project-specific RPO/RTO SLA. Provider backup encryption and key-management guarantees must be verified for the selected service/plan. [Supabase Database Backups](https://supabase.com/docs/guides/platform/backups) | Choose a plan/add-on that can meet the 24-hour RPO; verify current terms, encryption, restore timing and retention. Do not infer the 8-hour RTO from backup frequency. |
| PITR | Documentation describes finer-grained recovery and a two-minute worst-case RPO under its stated PITR behavior, but restore availability and completion time depend on configuration and project state. | Treat this as an optional provider capability, not the approved objective or a guarantee. Test actual recovery and measure against the project targets. |
| Storage backups | Supabase states that database backups do not include Storage object bytes; restoring an older database does not restore Storage objects deleted afterward. [Supabase Database Backups](https://supabase.com/docs/guides/platform/backups) | Add a separate Storage object backup/recovery or versioning plan and reconcile database metadata against object inventories. Database backup alone fails the project recovery requirement. |
| Auth deletion/session behavior | Supabase documents that Auth user deletion removes the Auth row and refresh sessions, but an already-issued stateless access JWT remains valid until expiration unless sensitive operations independently validate session/account state. Auth deletion can also fail while the user owns Storage objects. [Supabase User Management](https://supabase.com/docs/guides/auth/managing-user-data) | Close the app profile first; all sensitive server/database actions must reject `closed`/missing profile state even for a still-valid JWT. Delete owned Storage objects before calling Auth Admin deletion. Never claim Auth deletion instantly revokes every access JWT. |
| Storage object deletion | Supabase directs object deletion through the Storage API, not SQL, because direct row deletion can orphan bytes. [Supabase Delete Objects](https://supabase.com/docs/guides/storage/management/delete-objects) | The account-erasure worker enumerates trusted object paths, deletes through Storage API in supported batches, retries and verifies absence before deleting Auth identity. |
| Queues and scheduling | Supabase documents Queues (`pgmq`) and Cron/Edge Function integrations for durable job processing and scheduled work. Supabase describes queue-message delivery as guaranteed/exactly-once within a configurable visibility window; that does not provide exactly-once email or guarantee recipient inbox delivery. [Supabase Queues background-job guidance](https://supabase.com/kb/faqs/background-jobs/background-job-processing), [Supabase Queues](https://supabase.com/docs/guides/queues), [Supabase Cron](https://supabase.com/docs/guides/cron), [Scheduling Edge Functions](https://supabase.com/docs/guides/functions/schedule-functions) | Use a private queue and monitored worker for optional emails, deletion jobs and ad transitions. Make handlers idempotent, track outcomes, and verify extension/plan availability in each environment. Keep date-window checks in reads so a missed schedule cannot expose an ad early or past expiry. |

Provider features and limits may change. The project must check current Supabase documentation, plan availability, terms and any applicable SLA before choosing production settings; the requirements above remain the application's responsibility.

### Validation and abuse details

- Server validate every input even if the browser has equivalent checks. Database constraints enforce invariants that can be expressed relationally; cross-row/workflow invariants belong in transaction functions.
- Normalize representative and support numbers before persistence to E.164. WhatsApp remains optional, but never infer a country code. Use separate fields for official support contacts and property representative contacts.
- Report submission requires an authenticated active account. A narrowly scoped server operation derives reporter identity from `auth.uid()`, accepts only category/property/description, verifies a supplied property is eligible for reporting, applies rate limits/idempotency and never accepts a browser-supplied reporter ID. Anonymous requests are rejected; no anonymous report RPC or raw table INSERT is granted.
- Supabase Auth email rate-limit settings are currently low for local SMTP capture; review production throughput and abuse needs before changing. Password recovery response must not reveal whether an email exists.
- Append immutable audit records for role grants/revocations, including the authorizing founder for administrator grants and ordinary-administrator involuntary revocation, and the authorizing original founder for restoration, the self actor for voluntary step-down, and the initiator, both distinct approvers and final action for involuntary founder removal. Record denied/blocked sensitive attempts in security monitoring without treating them as approvals. Also audit suspension/reactivation, review decisions, publication/removal, settings changes, ad lifecycle and report decisions. Do not make audit snapshots a dump of user/property rows. Erasure must remove/scrub identity and user content unless a specific approved legal retention exception applies.

## 10. Migration and implementation roadmap

Each step should be one reviewed migration (or a small cohesive set), with RLS/policies and pgTAP tests included in the same delivery as the tables they protect. No migration is created by this design task.

1. **Environment and schema boundary**: separate local/development, staging and production; create private non-exposed schema, explicit API grants, RLS defaults and safe helper conventions. Test private objects are absent from API discovery and unauthorized roles have no grants.
2. **Migration 1 — identity, roles, status and audit foundation**: create profiles, `Active`/`Suspended`/`Closed` status, additive role grants, Auth `AFTER INSERT` profile/registered-user provisioning, dedicated function-owner roles, the approved invoker/private-operation identity bridge, RLS/FORCE RLS, minimized append-only audit storage, and identity-bound voluntary administrator self-step-down. Do not assign founders, run bootstrap, or expose account deletion. Test provisioning atomicity, identity/JWT boundary, owner/ACL/RLS behavior, audit permissions and concurrent last-admin protection.
3. **Migration 2 — founder governance and administrator role operations**: create exactly three fixed founder slots and the permanent one-time bootstrap marker; protected bootstrap; new administrator grants and ordinary-admin involuntary revocation using one active founder authorization; restoration of former administrator privileges using authorization from one active original founder; involuntary founding-administrator removal with one eligible initiator and two independent approvals; immutable audit; and shared last-active-administrator locking. Preserve founder designation/slot on role removal. Do not duplicate Migration 1's voluntary self-step-down function; test its integration with founder designation. Enforce that suspended administrators cannot perform administrative actions and any active administrator may restore their account access, but do not add suspension/reactivation endpoints here. Suspension-initiation policy and Auth ban/session effects remain deferred. Test each role transition separately and concurrent count protection. Full account-deletion processing remains deferred until its data and Storage dependencies exist.
4. **Location and property catalog, identity and versions**: seed all 47 counties; add the county-child location catalogue, suggestion moderation lifecycle and safe catalogue reads; then add properties, immutable versions, location references and submitted-name snapshots, amenities, review events, safe public listing view and authenticated contact access. Implement submit/edit/resubmit/review/publication. Test hierarchy/cycle/parent-county constraints, deterministic duplicate prevention, pending-suggestion invisibility, contributor/admin authorization, approval reuse/reactivation, retirement/rename preservation, immutable version snapshots, stable-ID filtering, old approved-version visibility during edits, approved-version replacement, and anonymous paths never exposing representative contacts.
5. **Storage and deletion saga**: private property bucket, ownership policies, validated uploads, metadata, signed access, deletion worker and Auth deletion integration. Test cross-owner denial, unpublished-image privacy, complete account erasure across DB/Auth/Storage, idempotent retry/failure, and restore/replay before real records.
6. **Contributor/admin operations and audit**: contributor role grant/revocation, suspension/reactivation and explicit listing disposition; admin correction/removal and immutable audit. Test contributor suspension without automatic unpublishing and preserve the distinct administrator/founder authorization rules established in Migration 2.
7. **Registered-user records**: saved properties, saved searches/locations/types and notification preferences. No enquiries table. Test ownership, deletion cascades, search constraints, optional email preferences and mandatory security notices.
8. **Authenticated reports**: reports/events and admin workflow; derive reporter from `auth.uid()`, require active account, rate-limit and make idempotent. Test anonymous denial, forged reporter ID rejection, own-report read-only access, cross-user denial, admin all-report access, account erasure and append-only ordinary lifecycle.
9. **Settings and options**: public settings safe view, private admin settings and catalog activation. Test anonymous clients cannot query admin values and preferences cannot bypass workflow enforcement.
10. **Advertisements**: campaigns/events, private creative bucket, all six lifecycle states and scheduled expiry. Test only active date-valid campaigns appear in approved placements; archive retains campaign history; no billing system.
11. **Operations and integration**: automated encrypted database and Storage backups, documented retention/restore/deletion replay, RPO <=24h/RTO <=8h verification, monitoring app errors/Auth failures/suspicious activity/deletion jobs, email controls, CSRF/Origin checks, rate limits, secret scanning, full RLS/Storage regression suite and periodic restore test. Keep local/development, staging and production independent; never promote credentials or arbitrary local seed data.

Each migration includes explicit grants, RLS and positive/negative pgTAP tests for its new objects. No table is complete until permissions, constraints, storage policies and account-deletion effects are tested. Use synthetic isolated fixtures.

### Migration 1 database and API identity tests

Keep database-level authorization tests distinct from HTTP tests; passing one layer does not substitute for the other.

**SQL/pgTAP tests:** verify every private table has RLS enabled and `FORCE ROW LEVEL SECURITY`; the dedicated function owner is `NOLOGIN NOBYPASSRLS`; function ownership is the dedicated role; security-definer functions have `search_path=''` and qualified references; schema/table/function grants are least-privilege; PUBLIC and `anon` cannot execute protected operations; `authenticated` has only the required wrapper/private-operation execution rights; application roles have no direct private-table DML; and owner-scoped policies allow the intended row while denying another user's row. Use `SET LOCAL ROLE` and simulated claim settings only for database semantics, and clearly label these as simulations rather than proof of JWT validation.

**Local HTTP/Data API tests with isolated synthetic Auth users:** call the exposed `SECURITY INVOKER` wrapper using no bearer token/anon, a valid JWT for user A, a valid JWT for user B, and a tampered/invalid JWT. Verify: (a) `auth.uid()` resolves to the subject of each valid JWT; (b) an authenticated user can perform an authorized operation on their own record; (c) supplying another user's UUID is rejected by the wrapper and cannot change that user's row; (d) anonymous protected calls are rejected; (e) a modified subject with the original signature is rejected by Auth/PostgREST; and (f) direct Data API requests for private schemas, tables and functions are rejected because only approved schemas are exposed. Also query test rows after each request to prove denied calls made no mutation. Never print JWTs, passwords or service-role credentials. Remove synthetic users and POC records/functions after the run.

The accepted local proof for this plan used PostgREST 16.5 and PostgreSQL 17.11. It verifies the local HTTP identity boundary, not hosted-environment configuration or production provider guarantees. Repeat the HTTP suite in each deployed environment before enabling real user data.

### Migration 2 founder governance and administrator role tests

**Voluntary step-down (Migration 1 operation):** exercise the existing operation as both an ordinary and founding administrator without adding a duplicate function. Confirm the founder slot/designation remain for a founder, the actor loses administrator capabilities, and the event is audited.

**Administrator-role restoration:** restore a former administrator, including a founder who stepped down, with authorization by one active original founder; verify a second approval is not required and founder designation/slot are unchanged. A stepped-down founder cannot authorize or perform administrator operations solely by retaining founder designation. Reject suspended/non-admin authorizers and ensure the operation cannot create duplicate active grants.

**Administrator account suspension/reactivation:** prove a suspended administrator cannot perform, initiate or approve administrator operations. Any active administrator may reactivate a suspended administrator through the separately authorized status operation. Confirm reactivation does not restore a revoked role. Keep the still-unresolved suspension-initiation policy and Auth ban/session behavior out of tests until decided.

**Involuntary ordinary-administrator revocation:** one active founding administrator authorizes revocation; no second approval is required. Verify ordinary admins and non-founders are denied and the action is audited.

**Involuntary founding-administrator removal:** one of the other two active founders initiates; both independently authenticate and approve; the affected founder cannot initiate or approve; unavailability blocks without bypass. Audit initiation, each approval and final action. The designation/slot remain unchanged. Test separately from voluntary step-down and restoration.

**Concurrency and last-admin:** run operations over independent database sessions or concurrent authenticated HTTP calls. Serialize administrator revocation, founder-removal final approval, account closure and any future approved suspension operation with the same transaction-scoped advisory lock, acquired before relevant row locks. Recheck status, role, founder eligibility and active-admin count inside the transaction. Verify no successful interleaving leaves zero active administrators; conflicting duplicate governance requests do not produce duplicate final actions or audit events. Check denied and blocked operations leave status, role grants and slots unchanged.

Administrator suspension-initiation authorization and Auth ban/session behavior remain unresolved; tests must not encode an assumed suspension initiator policy. Reactivation by any active administrator and denial of suspended administrators' administrative actions are confirmed and must be tested in the migration that implements those status operations. SQL tests prove database state/constraints; actor eligibility must also be tested through actual HTTP requests with synthetic authenticated users.

### Demo data migration

Do not automatically import arbitrary `sessionStorage`. It is client-controlled, tab-scoped and may contain stale/malformed data. Curate approved static sample listings separately. Create Auth test users through a controlled local-only process, capture their UUIDs, then associate sample ownership. Never migrate hard-coded demo passwords, local JWT/session data or guessed identity based on email. Test profiles should use safe synthetic contact details, not actual tenant/agent contact information. Upload approved sample image assets to the local bucket using the same validator.

## 11. Remaining unresolved matters

The project decisions in §§1–10 are approved requirements. The following implementation inputs remain open; none changes those requirements:

1. **Legal:** Legal retention determinations must identify any required retention after account deletion, including legal basis, minimum fields, purpose, access controls, deadline and deletion procedure. Default remains complete deletion/scrubbing. Confirm the legal basis for any backup-deletion reconciliation ledger and the maximum backup-retention window.
2. **Governance:** Founder exhaustion recovery remains undecided. If no active founders remain, appointed administrators cannot grant/revoke administrator privileges; founder privilege removal cannot proceed without the other two active founders. There is no approved emergency bypass.
3. **Operations:** RPO <=24 hours and RTO <=8 hours are fixed objectives. Select the Supabase plan/PITR option, independent Storage recovery, encryption/key management, retention duration and restore-test cadence. Verify provider terms and demonstrate the targets end to end.
4. **Product/technical:** Define remaining property text limits, location catalog and `Other` handling, phone normalization, slug/redirect policy, image dimensions and storage quotas. The demo rent validator still accepts KSh 1,000; frontend alignment to the approved KSh 3,500 minimum is a later task.
5. **Operations/product:** Select email provider, optional notification defaults, saved-search cadence, retry/backoff, dead-letter and delivery-log retention, and consent/compliance requirements. Essential security notifications remain non-disableable.
6. **Operations:** Specify whether date-only advertisement input means Nairobi local time or explicit timestamps, and select/verify the scheduler and alerting per environment. Public reads must remain fail-closed on start/end times.
7. **Product/governance:** Decide who may initiate suspension of an administrator, whether suspension also bans sign-in or revokes sessions, and define appeal/support UX. Reactivation of a suspended administrator is confirmed to be available to any active administrator. Database denial remains mandatory regardless of Auth ban behavior.
8. **Operations:** Supply the three existing, properly provisioned Auth UUIDs separately for each environment through controlled setup. No email-verification requirement is approved. Never store UUIDs in source or substitute email addresses.
9. **Data/product:** Curate any demo fixtures; never import arbitrary browser storage, demo passwords, tokens or inferred ownership. Use synthetic contact details.

**Technical questions to close during implementation review (not new product decisions):** finalize least-privilege ownership/grant SQL for each function class; verify managed `auth.users` trigger permissions in each deployment; determine whether an existing Auth-user backfill is needed without inferring roles from email/metadata; define disposable pgTAP fixtures that roll back bootstrap state; and run concurrency tests with independent sessions/HTTP requests. Verify account-deletion ordering and audit-reference scrubbing against actual FK/trigger behavior before enabling deletion. The approved identity bridge and local HTTP proof are documented in §14.1.

**Migration 1 requirements:** profile/status and role foundations, trusted Auth provisioning, identity bridge, private schema/RLS/grants, minimized audit foundation and SQL/HTTP identity tests. Migration 1 also implements voluntary administrator self-step-down because it is the foundational identity-bound role-revocation operation; Migration 2 must not duplicate it. Migration 1 does not assign founders or activate deletion.

**Migration 2 requirements:** fixed founder slots and one-time bootstrap; administrator grants/restoration/ordinary-admin involuntary revocation; protected involuntary founding-administrator removal; shared last-admin concurrency protection across all count-reducing operations; and immutable audit events for required role transitions. Integrate and test Migration 1's existing voluntary step-down operation without duplicating it. Implement the confirmed suspended-administrator denial and reactivation-by-any-active-administrator rules when account-status operations are added; suspension initiator authorization and Auth ban/session behavior remain unresolved and must not be guessed.

Schema names, exact policy SQL and provider feature selection are implementation review items. They must satisfy the documented public/private boundary and least privilege; they are not permission to weaken the approved security model.
## 12. Risks and recommendations

- **High — browser state is untrusted:** Any data currently in `sessionStorage`, including role/status/owner fields, can be edited by the user. Replace every consequential path with Auth, server checks, RLS and transactional functions before accepting real records.
- **High — public listing version integrity:** A flat mutable property row cannot protect an approved public version while contributors edit. Implement version snapshots and pointer-based publication before backend property workflows.
- **High — RLS/view leakage:** A broad `SELECT` grant can expose owner IDs, reporter emails, private contact details or moderation notes even when the UI hides them. Review table grants, view security mode and RLS with tests.
- **High — Storage is a separate authorization surface:** Database RLS does not automatically secure `storage.objects`. Test bucket policies, path ownership, signed URL expiry and unapproved image privacy independently.
- **High — admin bootstrap and role assignment:** A mistaken public role grant is privilege escalation. Keep role writes out of signup metadata/client DML, provide a guarded bootstrap and protect the last admin.
- **Medium — report and email abuse:** Authenticated reports, Auth recovery and notification delivery remain abuse surfaces. Apply per-account/IP limits, generic recovery responses, idempotency and monitoring before production.
- **High — representative contact privacy:** Representative details must be available only to signed-in users. Ensure anonymous routes, search, SSR, caches, logs and public views never include them; test the full data-access surface.
- **Medium — frontend demo samples do not equal production data:** Dates, owner IDs, contacts and imagery need explicit curated mapping. Do not import stale browser data automatically.
- **Medium — configuration drift:** Local Supabase settings are not automatically identical to hosted Auth settings. Keep Auth policy, redirect allowlists, SMTP and rate limits in reviewed config/deployment instructions and verify each environment.
- **High — account erasure across systems:** PostgreSQL, Supabase Auth, Storage and immutable backups do not share one atomic transaction. Close access first, run a monitored retryable saga, verify complete deletion, scrub shared history, and replay deletion markers after restore. Obtain legal advice on explicit retention exceptions before implementation.
- **Medium — identity-boundary regression:** the identity bridge is proven locally, but migrations must retain both identity checks and repeat HTTP tests against the actual Data API. SQL-only tests cannot prove JWT validation or PostgREST claim injection.

## 13. Acceptance gates before implementation

- Keep only intentionally exposed safe views/API entry points in `public`; keep internal tables and privileged functions in a non-exposed schema. Apply RLS to every exposed table, explicit least-privilege grants, fixed `search_path` for privileged functions and role-aware positive/negative tests. No client or browser state can grant admin access.
- Test the one-time founder bootstrap as all-or-nothing for exactly three distinct, existing, properly provisioned Auth UUIDs; no email-verification condition is implied. The operation is callable only through a trusted direct PostgreSQL session as `postgres`, not through the Data API. Verify simultaneous bootstrap attempts yield one success, the three slot rows persist, and the completion marker permanently rejects repeat execution; the function is not physically disabled. Vacant slots are never filled/reassigned. Test that one active founder can grant privileges to an ordinary administrator and revoke an ordinary administrator without a second approval. For non-voluntary founding-admin removal, verify only one of the other two active founders can initiate; both other founders must separately authenticate and approve; the affected founder cannot initiate or approve; and missing either approver blocks without bypass. Exercise Migration 1's existing voluntary step-down operation without duplicating it; verify an administrator can remove their own grant unless that would leave zero active administrators and a founder retains designation but has no capability from it. Verify restoration to a former administrator requires one active original founder and no second approval. Appointed administrators cannot perform either ordinary-admin operation. Verify immutable audit events record initiation, each approval and the resulting action. Account deletion remains a distinct workflow that vacates the founder slot only after its existing checks.
- Test Migration 1 self-step-down, one-active-founder restoration, one-founder ordinary-admin involuntary revocation, and two-approval involuntary founder removal as separate paths, including actor eligibility, immutable audit records and preservation of founder designation/slot. Exercise concurrent last-admin role reductions from independent HTTP/database sessions and prove no interleaving leaves zero active administrators or duplicates a final action. Test that suspended administrators cannot perform, initiate or approve admin operations and that any active administrator can reactivate a suspended administrator. Suspension initiation authorization and Auth ban/session effects remain unresolved and must not be guessed.
- Exercise concurrent restoration and revocation through separate authenticated HTTP sessions while holding the shared administrator lock; assert serialized outcomes, no duplicate active grants, correct audit rows, and a nonzero active-administrator count. A role array returned from account context is descriptive only: every server/database authorization must independently check active account status and the active administrator grant. Test that a suspended profile may still have an administrator grant but cannot use any administrator operation. Do not add suspension/reactivation endpoints in Migration 1 or 2.
- Test ownership and contributor suspension across direct table/API/function/Storage paths. A suspended contributor cannot mutate or submit; suspension alone does not hide their listings. Test an administrator must deliberately keep published, unpublish or soft-remove each affected listing.
- Test property constraints at server and database boundaries: monthly rent >= KSh 3,500; bedrooms/bathrooms >= 0; floor area > 0 when supplied; representative name/phone required; WhatsApp optional; max 10 JPG/PNG/WebP images at 5 MB each. Verify type, bytes, actual content, image dimensions and a single cover.
- Test approved-property edits preserve the current published version until the new version is approved. Test anonymous access through REST, RPC, search, SSR and caches never returns representative name/phone/WhatsApp, while signed-in access works.
- Test report submission requires an active authenticated caller and derives reporter ID from `auth.uid()`. A reporter can read only their own safe report/status view, cannot mutate it or see investigation/internal fields; other users cannot read it; administrators can read/manage all reports; anonymous submission is denied.
- Test complete self/admin account erasure with ownership and last-admin checks; Closed state must deny sensitive requests even with a still-valid JWT. Delete Storage objects through Storage API before Auth deletion, purge DB/Auth/roles/reports/preferences/queue content, scrub shared records and verify no attributable objects/data remain. Inject partial failures and prove retryability and idempotency. Test backup restore reconciliation before restored service is exposed.
- Test notification preference enforcement at enqueue and send time for submissions, moderation decisions and saved-search matches; optional email can be disabled, essential Auth/security notices cannot. Test no direct client queue access, duplicate-event idempotency, retry handling and account-erasure cleanup. Do not claim email delivery based solely on queue acceptance.
- Test all advertisement states and scheduled transitions: Draft/Scheduled/Active/Paused/Expired/Archived. Verify date-window checks prevent early or late delivery when jobs fail, paused/archived ads never display, all supported placements stay separate from property results, and admin deletion archives while retaining campaign/history.
- Prove automated encrypted backup coverage for database and Storage, documented retention, deletion reconciliation, separate local/development/staging/production, and periodic restore results meeting project RPO <=24 hours and RTO <=8 hours. Treat these as project SLOs; do not claim provider guarantees without a current applicable contract.
- Before enabling production retention exceptions, record the applicable legal basis, exact fields, duration, access controls and deletion method. Without a verified exception, delete the associated user data.
- Run these checks in isolated test environments with synthetic accounts and contacts. No production content or credentials may be used as fixtures.

## 14. Local function-owner and identity-bridge proofs (2026-11-17–18)

This is a disposable, transaction-rolled-back technical proof against the project's local PostgreSQL 17.11. It created only `poc_*` roles, schemas, tables, policies, trigger and functions inside one transaction; it did not create application objects or migration files. The transaction ran 25 pgTAP assertions, all passed, and ended with `ROLLBACK`. Post-rollback catalog checks found no `poc_*` roles/schemas or pgTAP extension. The project has no migration files yet; `supabase/config.toml` and application files were unchanged.

**Verified:** Dedicated `NOLOGIN NOBYPASSRLS` function owners can execute narrowly scoped `SECURITY DEFINER` operations against test tables with both RLS and `FORCE ROW LEVEL SECURITY`, provided the owner has only the needed schema/table privileges and applicable policies. Direct application-role table access was denied; the owner saw and changed only the row matching the simulated subject. The test functions used an empty `search_path`, schema-qualified references, explicit checks, no dynamic SQL, and restricted EXECUTE ACLs. The trigger used `NEW.id`, copied only an allowlisted display name, set status to a database-controlled value and inserted only the fixed `registered_user` grant despite hostile role/status metadata. A failed profile constraint rolled back the simulated Auth-style user row, profile and role atomically.

**Privilege details:** Function creation required temporary `CREATE` on the private test schema and temporary membership allowing the migration principal to `SET ROLE` to the dedicated owner; both were revoked before the test calls. The trigger creator (`postgres`) needed temporary EXECUTE on the trigger function to create the trigger; the function owner then revoked EXECUTE from PUBLIC, application roles and the Auth-style role. These ACL changes must be made while acting as the function owner: the local `postgres` role is not a superuser and could not revoke/grant another role's function ACL merely because it has CREATEROLE. The trigger owner received only column-level INSERT on the two target tables, with insert-only RLS policies; the record owner received SELECT and column-level UPDATE plus owner-scoped RLS policies. No function-owner membership in `authenticated` or `service_role`, and no BYPASSRLS privilege, was needed.

**Verified local compatibility constraint:** Local roles include `anon`, `authenticated`, `authenticator`, `service_role`, `supabase_auth_admin`, `supabase_admin` and `postgres`. `service_role` has BYPASSRLS; `supabase_admin` is superuser/BYPASSRLS; `postgres` is not superuser but has CREATEROLE and BYPASSRLS. `supabase_auth_admin` owns `auth.users` and is not BYPASSRLS. The `auth` schema is owned by `supabase_admin`; `postgres` has USAGE only, without CREATE or grant option. `auth.uid()` is executable by API roles and resolves the simulated `request.jwt.claim.sub`, but the dedicated NOLOGIN function owner cannot directly invoke it under the observed schema ACL. The proof therefore used a test-only claim-reading helper based on `pg_catalog.current_setting`, not a privileged grant to the owner. Treat that helper as a candidate only; its HTTP/JWT trust boundary was not proved here.

**SQL proof limits:** The first proof used direct SQL with `SET ROLE` and locally simulated JWT claim settings. It validates PostgreSQL grants, forced-RLS behavior, trigger provisioning, and atomic rollback; alone it does not prove JWT signature validation or PostgREST claim injection. The separate HTTP proof in §14.1 supplies that missing local API-layer evidence. Neither local test proves hosted-environment configuration or provider guarantees. The founder-governance rule remains as approved in §4.3b: one of the other two active founders initiates involuntary removal; both independently authenticate and approve; an unavailable approver blocks without bypass; initiation, each approval and the result are audited. Voluntary step-down is immediate without approval and is implemented in Migration 1; restoration requires authorization from one active original founder; account deletion remains separate. Suspended administrators have no administrative authority, and any active administrator may restore their account access.

### 14.1 Actual local Data API identity bridge (2026-11-18)

The approved design is an exposed `SECURITY INVOKER` wrapper delegating to a private `SECURITY DEFINER` operation. It was selected over an exposed definer endpoint because the API boundary can call `auth.uid()` as the authenticated PostgREST role, while the private operation checks the verified subject independently. This avoids an exposed privileged entry point and avoids granting the function owner access to `auth`. It also avoids the local requirement to temporarily grant a dedicated owner `CREATE` on the exposed `public` schema to own a definer endpoint. The wrapper is the only public operation; the private schema remains unexposed.

The wrapper derives the caller with `auth.uid()`, rejects any supplied actor UUID not equal to it, rejects anonymous callers, and calls only the intended private operation. The private operation, running as the dedicated `NOLOGIN NOBYPASSRLS` owner, independently reads the request subject set by PostgREST from the verified JWT context, checks the authenticated role and rejects a mismatch before touching rows. It uses an empty `search_path`, fully qualified objects, no dynamic SQL, narrow EXECUTE grants, and owner-scoped policies on an RLS-enabled and FORCE-RLS table. The actor argument is never accepted as identity by itself.

**Observed HTTP results:** 15 of 15 behavior assertions passed using two synthetic Auth users. Each user's HTTP call to the identity probe returned its actual `auth.uid()`. Own-record calls succeeded (HTTP 200); cross-user substitution was denied (HTTP 403); the claim-derived definer alternative also succeeded for its caller and rejected an extra forged actor parameter (HTTP 404, no matching function signature). Anonymous calls and a JWT with an altered subject/original signature were rejected (HTTP 401). Requests selecting the private schema/table/function were rejected (HTTP 406). Post-request row checks confirmed only the intended records changed. Catalog checks confirmed forced RLS, function security modes and empty search paths, narrow execution grants, no direct table grants, and the intended private-schema usage. A separate ownership/ACL probe confirmed the function owner and that it retained no LOGIN, BYPASSRLS or public-schema CREATE privilege.

**Temporary setup and cleanup:** To compare the exposed definer alternative, the test temporarily granted the dedicated owner `CREATE` on `public` using the local `supabase_admin`, created the test endpoint, then revoked the grant. This was a test-only privilege and is not part of the adopted design. The final cleanup deleted both synthetic Auth users through the local Auth Admin API, dropped all POC functions/schema/role, and removed the temporary grant. Final catalog checks confirmed no POC objects, roles or test users remained and the baseline public-schema grant state was restored. No migration, application source or Supabase configuration changed.

**Limitations:** This proves behavior against local Auth, PostgREST 16.5 and PostgreSQL 17.11 only. It does not prove hosted deployment ACLs, custom claims/hooks, production JWT key rotation, or production policy configuration. The claim-reading function depends on the documented PostgREST request settings being set from its verified JWT; invalid-signature HTTP testing confirmed that behavior locally. Preserve the HTTP tests in Migration 1 and repeat them in staging before production use.
