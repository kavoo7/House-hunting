# House-hunting Project Handover

**Repository:** `/home/cornelius-kavoo/Desktop/House-hunting`
**Handover prepared:** 18 November 2026
**Purpose:** Resume work after a development pause without redoing completed work or changing approved product and security decisions.

## Status labels used here

- **IMPLEMENTED AND VERIFIED** — present in the repository and supported by recorded test evidence.
- **IMPLEMENTED BUT NOT FULLY VERIFIED** — code exists, but complete runtime/security verification is not established here.
- **PLANNED** — approved or designed, but not implemented.
- **UNRESOLVED** — requires a product, governance, legal or operational decision.
- **DEFERRED** — intentionally outside the completed migrations or current implementation phase.

These labels distinguish the frontend prototype, actual local database objects, previous verification evidence and future work. A screen or demo action is not evidence of a production backend feature.

## A. Project overview

House-hunting is a Nairobi/Kenyan rental discovery application. It is intended to help prospective tenants find homes, compare listings and contact the representative responsible for a property. Contributors/agents submit and manage listings; administrators review listings and manage platform operations.

The current product direction is a polished rental-search frontend followed by a secure Supabase-backed MVP. Public property discovery and direct representative contact are central. Platform customer support is a separate contact channel. Property enquiries are currently direct telephone/WhatsApp actions; the approved backend design does not add a platform-mediated enquiry inbox or an enquiries table. The former fictional “My Enquiries” feature is to become **My Search Preferences**, distinct from saved/favourite properties.

The product has three account roles: registered user, contributor/agent and administrator. One real account can eventually hold multiple roles and switch between the dashboards it is assigned. Administrator privileges and founding-administrator designation are separate concepts.

**Approved frontend direction:** the warm cream, charcoal and sand visual identity, shared navigation/footer, responsive page layouts and implemented public/dashboard flows have already received repeated review. Do not redesign or rebuild them without a specific, demonstrated need. Current browser-side demo behavior must be replaced progressively with real backend integration; it must not be mistaken for secure authorization or persistence.

## B. Technology stack and architecture

### Actual project stack

| Area | Current repository / local environment |
|---|---|
| Frontend framework | Next.js 16.4.6 App Router |
| UI | React and React DOM 19.3.0, TypeScript, Tailwind CSS 4.3.3 |
| Linting | ESLint 9 with `eslint-config-next` 16.4.6 |
| Browser tests | `@playwright/test` ^1.65.0 |
| Backend tooling | Project-local Supabase CLI 3.1.0 |
| Database | Local Supabase PostgreSQL 17 (the reviewed local instance reported PostgreSQL 17.11) |
| Local containers | Docker Engine 29.9.3, Compose 5.7.1, rootless Docker context `rootless` |
| Frontend hosting direction | Vercel |
| Backend platform | Supabase: PostgreSQL, Auth, Storage and Data API/PostgREST |

Versions above are repository/environment evidence at handover time, not a promise that the development machine or lockfile will remain unchanged. `package-lock.json` is the dependency lockfile. `@supabase/supabase-js` is not currently a project dependency.

### Architecture and communication

Next.js App Router pages are grouped under `src/app/(public)`, `src/app/(auth)` and `src/app/(dashboard)`. Shared UI and layouts live in `src/components`; demo data/helpers live in `src/data` and `src/lib`.

**Intended deployment boundary:** Vercel hosts the Next.js frontend. Supabase is the managed backend platform for PostgreSQL, Auth, Storage and API access. No separate always-on custom backend server is part of the approved architecture. Sensitive work must use trusted database functions and, where needed, narrowly scoped Next.js server-side operations; ordinary user operations must not use `service_role`.

The frontend is not yet wired to Supabase. Actual current login, properties and administrative data use in-browser demo state. The two database migrations establish only identity/role/audit and founder-governance foundations. Later work must add real Supabase Auth/session handling and secure data access, with database RLS and trusted functions remaining authoritative. A client-side guard is a UX feature, never the security boundary.

### Supabase local configuration

`supabase/config.toml` identifies local project `House-hunting`; API is configured on port **54321**, PostgreSQL on **54322**, Studio on **54323**, local email capture UI (Mailpit/Inbucket) on **54324**, Analytics on **54327**, and the configured pooler port is **54329** (pooler disabled). The Next.js dev server defaults to **3000**; Playwright starts the built app on **3100**. API exposure is limited to `public` and `graphql_public`; `auto_expose_new_tables = false`; `app_private` is not exposed.

Local Auth has signup and email confirmation enabled, minimum password length 8, and `lower_upper_letters_digits_symbols`; local SMTP is captured rather than sent to real recipients. Auth site URL is `http://localhost:3000`; redirect allowlist includes `http://127.0.0.1:3000/**`. Storage service is enabled, but property/ad buckets and application policies are not implemented. `supabase/config.toml` references `supabase/seed.sql`, but no seed file currently exists; tests create disposable synthetic users.

Vercel is the intended frontend host, but a production deployment and hosted Supabase configuration are not established by this repository inspection. Do not assume a hosted project is linked.

## C. Frontend implementation status

### Route inventory

Routes below omit route-group directory names. Dynamic segments are shown literally.

| Area | Existing routes |
|---|---|
| Public | `/`, `/properties`, `/properties/[propertyId]`, `/about`, `/contact`, `/help`, `/guide`, `/how-it-works`, `/neighbourhoods`, `/privacy`, `/terms` |
| Authentication | `/login`, `/signup`, `/reset-password` |
| Registered user | `/dashboard`, `/dashboard/favorites`, `/dashboard/enquiries`, `/dashboard/profile` |
| Contributor/agent | `/contributor/properties`, `/contributor/properties/new`, `/contributor/properties/manage`, `/contributor/properties/[propertyId]/edit` |
| Administrator | `/admin`, `/admin/properties`, `/admin/properties/manage`, `/admin/users`, `/admin/contributors`, `/admin/reports`, `/admin/advertisements`, `/admin/settings` |

There is also `src/app/not-found.tsx` and route-group `loading.tsx`/`error.tsx` UI. These route files exist in source; this handover did not visit each route in a live browser.

### Shared and role-specific UI

- Root `src/app/layout.tsx` supplies global styles and wraps the app in `DemoAuthProvider`.
- Public layout uses the shared dark `SiteHeader` and full `SiteFooter`.
- Auth layout is compact and includes legal/navigation footer content.
- Dashboard layout uses shared header, `DemoRouteGuard`, role navigation and responsive dashboard shell. Logout is available in dashboard navigation and account menu.
- Shared button, loading, error, empty, property card, support contact, representative contact and report form components are under `src/components`.

### What the frontend currently does

**IMPLEMENTED BUT NOT BACKEND-CONNECTED:** Public home/search/details and informational/legal pages; search filtering and property cards; representative call/WhatsApp actions on detail pages; support contact rendering; role-specific dashboard screens; contributor create/edit/manage listing flows; admin review, property/user/contributor/report/advertisement/settings screens; favourites; report demo entry; local ad and platform configuration forms; account menu, logout and profile switching; signup/login demo flows and password requirements.

**Demo-only persistence:** `DemoAuthProvider` stores a demo session in `sessionStorage`; favourites and most user-generated content/settings use browser storage (commonly `sessionStorage`). Contributor-created properties are stored in the browser demo collection and reused by public/admin/contributor views, with statuses controlling visibility. Images are local previews/data URLs, not uploaded assets. This data is not a shared database and may differ by browser/session/profile.

**Authentication is simulated:** demo identities and role-switching are implemented in frontend source; do not use these as real credentials or production accounts. The frontend session’s role is not authoritative. Profile switching is demo behavior, not a substitute for Supabase account role authorization. Google sign-in buttons provide an explicit unavailable-in-demo response; no OAuth is connected. Login/signup do not create Supabase Auth users.

**Sample/demo workflows:** Administrator decisions and contributor submissions update browser demo records, not server-side records. Demo settings include support contact fields and UI preferences but do not configure real email/SMS delivery. The reports and ads screens do not represent real submitted complaints, billing or delivery. Public report forms in the prototype do not provide the required authenticated identity guarantee; real backend reports must derive reporter identity from `auth.uid()`.

**Known alignment items:** contributor form rent validation currently allows a value as low as KSh 1,000, while the approved backend property rule is minimum KSh 3,500. Reconcile frontend UX validation to the approved requirement when implementing the property backend, without treating frontend validation as enforcement. The registered-user `/dashboard/enquiries` route reflects a fictional demo history and should be replaced with search preferences; do not create an enquiries table on its behalf. Root metadata still contains the Create Next App title/description and should be updated as a small product polish item, not a reason to redesign.

### Frontend data areas

- `src/data/demo-contributor-properties.ts`: shared browser demo listing collection, statuses and contributor-created listings.
- `src/data/demo-users.ts`: demo identity/profile/role/account examples.
- `src/data/demo-settings.ts`, `src/data/support-contacts.ts`: browser-demo platform settings and shared public support access.
- `src/data/demo-reports.ts`, `src/data/demo-advertisements.ts`: demo records.
- `src/data/demo-enquiries.ts`: legacy/fictitious enquiry-history data; approved future product is saved search preferences.
- `src/lib/password-policy.ts`: client-side UX helper aligned to current Supabase password settings (minimum 8; lowercase, uppercase, digit and supported symbol set). Supabase Auth must remain authoritative after integration.

## D. Backend implementation status

### Implemented local migrations

**IMPLEMENTED AND VERIFIED LOCALLY:** `supabase/migrations/20261118000000_identity_roles_status_audit.sql` (Migration 1) and `supabase/migrations/20261118100000_founder_admin_governance.sql` (Migration 2). Both were applied together on a local disposable database reset during the recorded verification. No hosted database was connected. The migrations do not implement property listings, Storage buckets, report/advertisement data, notification delivery, account suspension/reactivation endpoints or account deletion.

#### Migration 1 — identity, roles, account status and audit foundation

- Creates private `app_private` schema; application tables are not in API-exposed `public`.
- Creates `app_role` (`registered_user`, `contributor`, `administrator`) and `account_status` (`active`, `suspended`, `closed`).
- Creates `app_private.profiles`, UUID keyed to `auth.users`, and `app_private.user_roles` with multiple role-grant history and partial uniqueness for one active grant per user/role.
- `auth.users` AFTER INSERT provisioning creates a profile, the default registered-user role and audit event atomically; client/user metadata cannot choose privileged role or status.
- Creates `app_private.admin_audit_log` and append-only restrictions for application-level database roles.
- Creates dedicated NOLOGIN/NOBYPASSRLS function-owner roles, with fail-closed checks of security-sensitive existing role attributes and unexpected memberships.
- Enables RLS and FORCE RLS for private application tables; explicit grants are used.
- Implements the proven identity architecture: public `SECURITY INVOKER` wrapper obtains `auth.uid()` and rejects actor mismatch/anonymous protected calls, then invokes a narrow private `SECURITY DEFINER` operation which independently validates the verified PostgREST subject. Privileged functions use fixed empty `search_path`, qualified references, constrained EXECUTE grants and no unsafe dynamic SQL.
- Implements `get_my_account_context` and `step_down_administrator`. Step-down is voluntary, any active administrator can use it, it is audited, retains founder designation if any, and protects the last active administrator. Migration 2 intentionally reuses this function and does not duplicate it.

#### Migration 2 — founding administrators and administrator governance

- Creates exactly three permanent founder slots, separately represented from administrator role grants. Slot assignment is retained through step-down/removal; account deletion in a future workflow should set the user reference null and leave a vacancy, with no automatic replacement.
- Creates one-time bootstrap state and protected bootstrap operation. It requires exactly three distinct existing/provisioned active Auth-backed profiles, sets founder designations and grants administrator roles atomically, writes audit, and sets the permanent completion marker. It does not require email verification. It is invoked only by a trusted direct PostgreSQL session as `postgres`, not through PostgREST/Data API, browser or service-role RPC. Repeat is rejected by completion state; the function is not physically removed/disabled.
- Implements ordinary admin appointment/revocation and restoration by one active founder, with trusted authorization and audit. Restoration includes former founders.
- Implements voluntary step-down by calling Migration 1’s operation.
- Implements involuntary founding-admin removal: one other active founder initiates, both other active founders independently approve; target cannot initiate/approve; unavailable approver blocks with no bypass. Founder designation/slot remains. Initiation, each approval and completion are audited.
- Uses private tables/functions, dedicated NOLOGIN/NOBYPASSRLS governance owners, least grants, RLS/FORCE RLS, and invoker wrappers/private definer operations. Founder designation alone confers no privilege; active account and active administrator grant are required. Shared transaction locking and invariant checks protect last-active administrator.
- Suspension, reactivation and account deletion are explicitly outside Migration 2.

### API and function boundary

`supabase/config.toml` exposes only `public` and `graphql_public`; `app_private` remains unexposed. The `public` wrappers are callable only under explicit grants and route requests to private functions. Private functions enforce identity again and database-side role/status/founder checks. Do not expose private schema or grant application roles broad table, schema-creation or owner-role membership access. Do not treat a returned role array as sufficient authority; status and current active administrator grant must be checked for each admin operation.

### Test files and latest recorded evidence

- `supabase/tests/database/001_identity_roles_status_audit.test.sql`
- `supabase/tests/database/002_founder_admin_governance.test.sql`
- `supabase/tests/http/migration1-identity.mjs`
- `supabase/tests/http/migration2-governance.mjs`

These cover database permissions/RLS/ownership, provisioning, metadata escalation attempts, role integrity, audit restrictions, identity and governance authorization, founder lifecycle, race/concurrency cases and actual local Data API requests. The HTTP suites create synthetic local Auth users and exercise API operations; the M2 script requires bootstrap state to be pristine and is designed to run after local DB reset. It refuses to run if bootstrap is already completed.

Recorded latest results from the implementation/hardening work: both migrations applied successfully after local reset; **132 pgTAP assertions passed; 59 HTTP/Data API checks passed**. Concurrency used separate PostgreSQL sessions and HTTP requests: two simultaneous bootstrap calls yielded exactly one success; concurrent administrator restore/revoke was exercised; founder-removal request/approval races were tested; last-admin protections were exercised; suspended account with retained admin grant was rejected for administrator operation. ESLint, Node syntax validation, `git diff --check`, and Supabase schema lint (`npx supabase db lint --schema app_private --fail-on error`) passed. No hosted Supabase connection was made. This handover author did not rerun those commands; use the evidence as the latest recorded result, not as a fresh run on 18 November.

### Design document state and discrepancy

`docs/backend/database-and-security-design.md` contains the approved schema/security decisions and design roadmap. Some introductory status language and implementation-gate/acceptance prose still reflects the earlier pre-migration design stage. Migrations 1 and 2 now exist and have passed the stated local tests. When updating the design doc later, reconcile its status/roadmap against actual migrations rather than treating outdated “no database changes yet” wording as current. Do not change approved requirements to fit implementation; report any actual mismatch first.

## E. Governance and product decisions

The rules in this section are approved requirements. Future implementation must preserve them unless the project owner explicitly changes them.

### Identity and administrator governance

- One Auth account may hold multiple roles; one sign-in, role-specific dashboard switching only among assigned roles.
- Exactly three original founding-administrator slots. Founder designation is separate from an administrator role and grants **no** authority by itself. Effective admin power requires an active account plus an active administrator role grant.
- Bootstrap uses three distinct existing, properly provisioned Auth UUIDs supplied only by a trusted operator through a direct PostgreSQL session as `postgres`; it is atomic and permanently one-time. Do not hardcode UUIDs, derive founder status from email/metadata, or invent an email-verification condition. Vacant slots are not automatically reassigned.
- One active founder can appoint/revoke an ordinary administrator and restore administrator privileges to a former administrator, including a former founder.
- Any administrator may voluntarily step down without approval. A founder retains their founder designation/slot, but all administrator privileges end immediately. Restoration of any former administrator role requires one active original founder.
- Involuntary founder administrator-role removal: one of the other two active founders initiates, both other active founders independently approve; affected founder cannot initiate or approve; unavailable founder means blocked, no bypass. Role removal does not remove founder designation/slot.
- No operation may leave zero active administrators. Concurrency safety is database-enforced, not only a frontend check.
- Suspension is distinct from role revocation/step-down. Suspended accounts cannot exercise admin actions even if the role grant remains. Approved future principle: any active administrator may restore access to a suspended administrator. Suspension endpoints and detailed policy are not in M1/M2. Who may initiate suspension, Auth session/token revocation mechanics and appeal UX remain unresolved.

### Accounts and personal data

- Account statuses: Active, Suspended, Closed. Closed must represent the coordinated deletion lifecycle and not a normal usable profile.
- Users may request deletion of their own accounts; administrators may delete accounts. Deletion must coordinate Auth identity, all database/account content and Storage objects. Do not silently retain user content. Founder account deletion vacates its slot (`NULL` reference) but does not transfer/reassign the slot. Preserve last-active-admin safeguard.
- Any legally required retention exception must be explicitly identified, legally reviewed and narrowly documented before implementation. No approved blanket retention exception exists. Immutable business events must be designed to scrub personal identifiers where needed; append-only does not authorize indefinite personal-data retention.

### Listings and contacts

- Property approval/publishing is administrator controlled. Contributors cannot approve their own listings or set protected status fields.
- Editing an approved/public listing creates a pending version; the currently approved version remains public until the new version is approved. Rejected corrections can be resubmitted under the review lifecycle.
- Monthly rent is Kenyan shillings, minimum KSh 3,500. Bedrooms and bathrooms nonnegative; optional floor area positive. Representative name and phone required; WhatsApp optional. Up to 10 property images, 5 MB each, JPG/PNG/WebP. Earlier open field decisions include details noted in section I.
- Representative contact fields are visible only to authenticated users; anonymous API, views, search and other data-access paths must not disclose them. They are distinct from official platform support contacts.
- Suspending a contributor blocks contributor actions immediately. Existing properties are not automatically hidden; an administrator chooses whether to keep published, unpublish or soft-remove.

### User features, reports, ads and settings

- Saved Properties/favourites remain separate from My Search Preferences. Preferences can include locations/estates, rent ranges, house types and bedroom counts. No enquiry-history table is approved.
- Only authenticated users may submit property reports, with reporter identity derived from Auth. Users may read their own reports in read-only form; administrators may access all. Report statuses/history remain admin-controlled.
- Ads are admin-managed, no billing or advertiser self-service. States: Draft, Scheduled, Active, Paused, Expired, Archived. Campaign history retained. Placements: homepage, property search and guide page. Public display only for eligible active/in-range campaign content and clearly sponsored.
- Public platform settings and admin-only/internal settings are separate data/access classes. Permissions must be enforced at API/database, not just hidden UI.
- Email preferences cover property submission/moderation and saved-search matches. Essential account/security notifications cannot be fully disabled. Email provider and delivery operations are not selected/implemented.

### Operations decisions

- Separate development, staging and production environments.
- Encrypted backups, documented retention, deletion reconciliation, documented restoration, periodic restore tests, monitoring for application errors/auth failures/suspicious activity. Project objectives: RPO 24 hours and RTO 8 hours. These are project requirements/SLOs, not Supabase provider guarantees.
- Exact backup retention, provider plan/PITR and encryption/key-management details remain unresolved. Hosted founder bootstrap privileges must be established securely per environment; the local procedure does not establish hosted access policy.

## F. Security requirements

Use this as a non-negotiable checklist for future implementation. Frontend validation and visibility are for usability only; the authoritative controls are trusted backend/database/Auth/Storage rules.

- Derive identity from verified Supabase Auth (`auth.uid()`/trusted request subject), never browser-provided role, owner, account status or founder claim. Check account status and active role for every protected operation.
- Every API-exposed table/view/function requires intentional explicit grants and RLS. Keep internal tables/functions in non-exposed schema. Use least privilege; no client membership in function-owner roles and no broad `auth` schema grants.
- Preserve the proven pattern: exposed `SECURITY INVOKER` wrapper validates `auth.uid()` and supplied actor mismatch, delegates to narrow private `SECURITY DEFINER`; private operation independently verifies request subject. Dedicated `NOLOGIN`, `NOBYPASSRLS` owners; RLS and FORCE RLS; fixed empty `search_path`; fully qualified names; no unsafe dynamic SQL; exact EXECUTE ACLs.
- Never use `service_role` for ordinary user operations or in browser code. Keep privileged secrets server-side/environment-managed. No secret values in docs, source, logs, commits or test output.
- Validate all untrusted input at runtime and with database constraints; use parameterized operations. Encode/render user text safely; reject unsafe URL schemes and avoid XSS. Client-side password rules do not replace Supabase Auth enforcement.
- Property image uploads must be private and ownership-scoped; validate actual file content, raster format, count, size/dimensions, safe object paths and deletion/replacement. Keep unapproved media private; serve only authorized/private or approved public material using an explicit secure approach. Ad creatives have separate access policy as appropriate.
- Add rate limits/abuse controls, especially auth, public-report (authenticated only), upload, and email-triggering paths. Protect email endpoints from enumeration and bulk abuse.
- For cookie-authenticated mutations, validate Origin/CSRF protections; use narrow CORS allowlists and secure cookie settings. Verify the actual Supabase/Next integration model before selecting controls.
- Audit privileged transitions append-only to application roles, with authenticated actor, target, action and time. Audit immutability must coexist with deletion/privacy: scrub identifiers where required; no indefinite personal data without legal basis.
- Enforce suspended/closed account behavior in trusted database/server operations, not just route guards. Keep last-active-admin checks transaction-safe under concurrent changes.
- Protect encrypted backups and restore credentials separately; reconcile deletion requests against backup retention and restored environments. Monitor and rehearse recovery.

## G. Testing and verification history

### Latest recorded database/backend verification

**IMPLEMENTED AND VERIFIED LOCALLY (recorded evidence; not rerun for this handover):**

- Local reset applied Migrations 1 and 2 together.
- 132 pgTAP assertions passed.
- 59 actual local HTTP/Data API checks passed.
- Separate PostgreSQL sessions used for concurrency tests; competing bootstrap attempts had exactly one success.
- Concurrent administrator restoration/revocation, founder-removal initiation/approval races and last-admin safeguards were exercised.
- Suspended account retained a role row but was denied administrator operation.
- ESLint passed; Node syntax validation passed; `git diff --check` passed; `supabase db lint --schema app_private --fail-on error` passed.
- No hosted Supabase connection was made.

The relevant files are the two SQL tests and two HTTP scripts listed in section D. Inspect them for exact assertions before relying on this summary. No result here implies property or production integration tests have passed.

### Playwright and frontend

Playwright infrastructure exists (`playwright.config.ts`, `e2e/`, `playwright-report/`, `test-results/`). Tests cover public/auth/role workflows, property representative contacts and header breakpoints. Previous project work stabilized selectors, responsive viewport assumptions, worker count and generated-artifact lint exclusion. Current Playwright report artifacts are local generated output and must not be mistaken for source or fresh results. This handover did not rerun the suite or inspect a fresh HTML report; do not state a current pass count without rerunning.

### Commands and their effects

| Command | Effect / safety note |
|---|---|
| `npm run lint` | Runs ESLint; read-only to application functionality (tool caches may update). |
| `npm run build` | Production build; writes `.next/`. |
| `npm run test:e2e` | Playwright against local web server configured in `playwright.config.ts`; may write reports/results and may exercise demo browser storage. |
| `npm run test:db:migration1` | Runs `supabase test db supabase/tests/database` and Migration 1 HTTP script; requires running local stack and synthetic local Auth users. It does not reset first, and database test directory includes both SQL test files. |
| `npm run test:db:migration2` | **Destructive to local Supabase state:** executes `supabase db reset --no-seed`, then all database tests and both HTTP scripts. It removes local DB state/data, applies migrations from scratch, and tests one-time bootstrap. Use only on the disposable local project after checking Supabase is not linked/pointing remotely. |
| `npx supabase db lint --schema app_private --fail-on error` | Schema lint against configured database; ensure local target is intended. |

## H. Local development setup

### Machine requirements/status observed

The existing Ubuntu environment had Node 24.20.0, npm 11.19.0, Docker Engine 29.9.3, Compose 5.7.1, rootless Docker context `rootless`, Supabase CLI 3.1.0 and local PostgreSQL 17. The Supabase stack had been started previously. Check current state rather than assuming containers remain running after a month.

### Start services

From repository root:

```bash
docker context show
npx supabase --version
npx supabase start
npx supabase status
```

Supabase Studio: `http://127.0.0.1:54323` (or the URL printed by `supabase status`). API: `http://127.0.0.1:54321`; database port 54322; local email capture UI: `http://127.0.0.1:54324`. Use only local synthetic accounts and data. Do not publish `supabase status` key values in logs or reports.

### Start frontend

```bash
npm install
npm run dev
```

Open `http://localhost:3000`. Playwright’s configured web server uses the production app on `http://127.0.0.1:3100` after build; inspect `playwright.config.ts` before choosing browser command/port.

### Database verification

Before using reset scripts, check the local project target and that no hosted link/credentials are in use. To reproduce the full clean database test flow:

```bash
npm run test:db:migration2
```

This resets the local database, reapplies both migrations, runs pgTAP, then HTTP identity/governance tests. It is intentionally not safe for a database containing local data you need. Database/HTTP tests require the local Supabase services and use synthetic accounts. To run lint:

```bash
npm run lint
```

To run E2E:

```bash
npm run build
npm run test:e2e
```

Consult `e2e/README.md` and `playwright.config.ts` for browser requirements, environment overrides and test scope. No current frontend environment variable file was found. No `NEXT_PUBLIC_SUPABASE_*` app wiring is present yet. Do not invent or commit `.env` credentials; future integration must define public project URL/anon key only where needed and keep service-role/database credentials server-only. The local config includes optional provider variable names for Studio/integrations; they are not required for ordinary local app development.

### Stop services

```bash
npx supabase stop
```

The command stops local Supabase containers; it does not delete project files. Avoid `--no-backup`/volume deletion options unless explicitly intended. Rootless Docker is controlled in the user’s Docker context; if Codex cannot see Docker, check PATH, active context and rootless socket without reinstalling Docker.

### Environment files and secrets

No `.env`, `.env.local` or `.env.example` was found during this inspection. `.gitignore` excludes `.env*`, `node_modules/`, `.next/`, Playwright report/results, `dist/`, build output, `.vercel/`, and Supabase temporary `.temp/` and `.branches/`. Migrations/config/tests remain trackable. Confirm the ignore rules before adding any environment setup. Never paste secrets into handover, issue text or terminal output.

## I. Outstanding work and unresolved decisions

### 1. Implementation still required

The list below describes work not implemented by Migrations 1 and 2. Prioritize by the roadmap in section J.

- **PLANNED:** Property relational model, stable public IDs/slugs, locations, representative contacts, amenities/types and constraints.
- **PLANNED:** Property create/edit/resubmit, review/approval/rejection/corrections, publication, unpublishing, version history preserving currently approved version.
- **PLANNED:** Private image Storage bucket/policies, upload validation, public delivery rules for approved images, replacement and deletion cleanup. Property/ad buckets do not exist yet.
- **PLANNED:** Real Supabase Auth integration in Next.js, secure session lifecycle, role-aware server checks and replacement of demo auth/profile switching. Migration 1 provisions profiles on Auth insert, but frontend does not call Supabase.
- **PLANNED:** Saved properties and Saved Search Preferences (replace fictional enquiry history); authenticated report submission/read ownership and admin report workflows.
- **PLANNED:** Admin-managed advertisement campaigns/placements/history and public sponsored integrations; no billing.
- **PLANNED:** User/contributor/admin management integration; account suspension/reactivation endpoints and access revocation; account deletion across Auth, DB and Storage; deletion privacy and audit scrubbing.
- **PLANNED:** Notification preferences and secure transactional email delivery; essential security notifications remain mandatory.
- **PLANNED:** Public/internal platform settings schema and server/database enforcement; connect support contacts without exposing internal settings.
- **PLANNED:** Backend/frontend data adapters, loading/error behavior against real API, production-ready observability and operational practices.
- **PLANNED:** Hosted environment setup, deployment, backups, monitoring, restoration and staging/production verification.

### 2. Product, governance or operational decisions unresolved

Do not guess these or treat recommendations in the design doc as approved:

- Exact legal retention exceptions, legal basis, record categories and expiry; maximum backup retention and how deletion requests reconcile with immutable backup snapshots.
- Backup provider/plan, PITR, encrypted backup implementation/key custody, exact retention window, restore cadence and recovery runbook owner. RPO 24h/RTO 8h are approved objectives; mechanism/provider is not.
- Hosted founder bootstrap procedure: who can establish a direct `postgres` session in each environment, credential custody, approval/recording and change-control. Local direct-database procedure does not answer hosted operations.
- Actual three founder UUIDs per environment are operational inputs, not migration constants; no real UUID should be committed.
- Suspension initiation policy, appeal/user experience, Auth ban/session invalidation, and downstream behavior beyond approved access denial/reactivation principles.
- Whether/how to backfill preexisting hosted Auth users if any (local test users are synthetic); no existing production accounts were established in this repo review.
- Property details still needing final choices include county/estate catalog vs free text, validation/limits for descriptive content, property types/amenities lifecycle, location normalization, phone normalization/country code, slug uniqueness/renaming, image dimension limits and storage quotas.
- Email provider, sender/domain verification, notification defaults, unsubscribe/compliance handling, retries, idempotency and dead-letter behavior.
- Advertisement timezone/scheduling boundary rules, scheduler mechanism, archival semantics beyond approved states and any expiry notifications.
- Production CORS/origin list, domain/redirect allowlist, session-cookie strategy and security headers after actual hosting architecture is selected.

### Technical implementation gaps/dependencies

- Migration 1/2 have local proof and tests, but hosted provider role ownership/privileges and direct bootstrap execution must be validated before hosted deployment.
- Account deletion requires careful FK behavior for role/profile/audit and Storage objects; migrations currently do not implement deletion.
- Migration 2 has no account suspension endpoints. Do not implement a quick frontend-only suspension control as real access protection.
- Audit privacy requires a deliberate scrub/pseudonymization operation that preserves event integrity without retaining personal identifiers beyond legal basis.
- `supabase/config.toml` points to a seed file that is absent; current tests create their own synthetic Auth fixtures. Decide if a non-sensitive local seed is useful later.
- The frontend and DB model are not yet integrated, so the current app can continue to show demo data even while local DB is healthy.

## J. Recommended continuation roadmap

Keep changes small, migration-ordered, and review each phase before proceeding. This is a dependency-aware recommendation, not authorization to implement every phase at once.

### Phase 0 — Resume/checkpoint

- **Objective:** Verify actual git tree and local stack; read this handover, design document, migrations and tests.
- **Deliverables:** Confirm no unexpected edits; run targeted local database tests only after protecting needed local data; reconcile stale design status prose.
- **Dependencies:** Existing M1/M2.
- **Security:** Ensure database target is local; never run reset against hosted database.
- **Gate tests:** M1+M2 SQL and HTTP suites, schema lint, `git diff --check`; record fresh outputs.

### Phase 1 — Property schema and workflow design/implementation

- **Objective:** Store normalized property records and safe versioned listing workflow.
- **Deliverables:** Incremental migration for property core, types/amenities decision as approved, contact data, immutable submission/review history, public stable identifier, constraints, indexes, RLS and narrow wrapper/functions; admin/contributor workflows.
- **Dependencies:** Resolve schema-level open decisions; M1 identity/roles and M2 admin roles.
- **Security:** Owner from `auth.uid()`, active contributor role/status, contact data authenticated-only, public reads of only approved current version, no direct protected status writes, transaction-safe review operations.
- **Gate tests:** pgTAP allowed/denied matrix, HTTP identity/ownership/status tests, concurrent approval/edit tests, public anonymous contact-leak tests.

### Phase 2 — Secure image storage

- **Objective:** Add property image storage and DB metadata tied to versions/properties.
- **Deliverables:** Private bucket, object records, safe path convention, upload/replacement/delete workflow, approved image delivery.
- **Dependencies:** Property/version schema and product image limits (10 images, 5 MB, JPG/PNG/WebP; resolve dimensions/quota).
- **Security:** Verify auth/ownership, actual content, limits, path and status; unapproved images private; deletion coordinated with account/listing lifecycle.
- **Gate tests:** anon denied private media, cross-owner denied, invalid MIME/content/size/count denied, approved-read behavior, replacement/deletion cleanup.

### Phase 3 — Real Supabase Auth in Next.js

- **Objective:** Replace demo session with real Supabase Auth without redesigning approved UX.
- **Deliverables:** Server/client auth setup, email verification/recovery, session refresh/logout, account context and role-aware navigation based on trusted data.
- **Dependencies:** Decide cookie/server integration and deployment domains; use existing M1 Auth trigger.
- **Security:** No role from user metadata/browser storage; server validates status/role; never expose service key; secure redirect/CSRF/CORS handling.
- **Gate tests:** Signup/login/recovery, expired/suspended sessions, direct protected-route/API attempts, profile-role consistency, HTTP RLS tests.

### Phase 4 — Registered-user features and reports

- **Objective:** Replace browser favorites/reports/enquiries with backend saved homes, search preferences and reports.
- **Deliverables:** Favorites, preferences distinct from favorites, authenticated report create and own read-only view, admin report actions/history.
- **Dependencies:** Property schema and real Auth.
- **Security:** reporter/favorite owner derived from verified identity; no anonymous report insertion; report access isolated; no fake enquiry records.
- **Gate tests:** cross-user denial, anonymous denial, preferences validation/matching, reports lifecycle/admin permissions.

### Phase 5 — Admin listings/users and settings

- **Objective:** Connect administrator dashboards to secure data and moderation functions.
- **Deliverables:** Property review/manage UI, account management, suspension/reactivation, public/internal settings split.
- **Dependencies:** Property workflow, real Auth and explicit unresolved suspension rules.
- **Security:** role + active status on every call; founder rules retained; suspension distinct from role revocation; only trusted DB functions mutate protected fields.
- **Gate tests:** all role matrix cases, suspended admin denial/reactivation, last-active admin concurrent tests, contact privacy, public setting only exposure.

### Phase 6 — Advertisements and notifications

- **Objective:** Add campaign persistence and real notification pipeline.
- **Deliverables:** Admin ads with lifecycle and placements/history; notification preference and transactional event delivery.
- **Dependencies:** Decide timezone/scheduler, provider/domain, compliance, retry/idempotency.
- **Security:** no billing; ad image policy; only eligible campaigns public; mail endpoints rate-limited; preferences cannot disable essential security notifications.
- **Gate tests:** scheduling/date boundaries, paused/expired hidden, sponsored labels; delivery auth, abuse/rate limits, retries and preference behavior.

### Phase 7 — Account lifecycle and production operations

- **Objective:** Implement suspension/reactivation and full account deletion, then stage/production readiness.
- **Deliverables:** Coordinated Auth/DB/Storage deletion, audit PII scrubbing, backup deletion reconciliation, support runbooks, monitoring, restore evidence, staging and production configuration.
- **Dependencies:** Legal retention decisions, storage schemas, provider/backup/key decisions, suspension policy and founder bootstrap operation plan.
- **Security:** no silent content retention; last-active-admin safeguards; founder slot vacancy preserved; encrypted backups, restricted secrets and no hosted destructive operation without explicit authorization.
- **Gate tests:** user/admin deletion, cross-account non-deletion, storage cleanup, restore/deletion reconciliation, backup restore drills, RPO/RTO evidence, security review.

## K. Instructions for the next coding assistant

1. Read this handover first, then inspect the actual repository, `AGENTS.md`, `docs/backend/database-and-security-design.md`, migrations and tests before proposing work.
2. Treat finalized governance/product/security decisions above as requirements. Do not invent an answer for unresolved items; list the decision and stop at the relevant boundary.
3. Separate what is in frontend demo code from what is enforced in the database. Never call browser storage an authoritative account, role or property source.
4. Do not rebuild approved frontend layouts/workflows. Make focused changes only for a demonstrated requirement or defect.
5. Do not rewrite completed migrations unnecessarily. If a migration defect is suspected, prove it with an isolated test and report compatibility impact before changing the foundation.
6. Preserve least privilege, RLS, FORCE RLS, private schema boundaries, identity bridge, audit privacy, fixed search paths and concurrency invariants. Never use `service_role` for ordinary user operations.
7. Work on one focused task at a time; report exact files, security implications, tests actually run and remaining limitations. Wait for developer review before proceeding to another phase.
8. Never connect to hosted Supabase, run destructive hosted operations, bootstrap real founders, delete production data, stage/commit/push, or change Git history without explicit authorization.
9. Never expose secrets or credentials in source, reports, logs or screenshots. Inspect `.gitignore` and status before adding configuration.
10. Do not reopen GitHub or use Figma unless explicitly requested.

## Repository state at handover

At inspection, the following changes already existed and were not created by this handover:

```text
 M package.json
?? docs/backend/database-and-security-design.md
?? supabase/migrations/20261118000000_identity_roles_status_audit.sql
?? supabase/migrations/20261118100000_founder_admin_governance.sql
?? supabase/tests/database/001_identity_roles_status_audit.test.sql
?? supabase/tests/database/002_founder_admin_governance.test.sql
?? supabase/tests/http/migration1-identity.mjs
?? supabase/tests/http/migration2-governance.mjs
```

The new `docs/project-handover.md` is this task’s intended addition. Preserve the other working-tree changes. No staging, commit, reset or push was performed for this handover.
