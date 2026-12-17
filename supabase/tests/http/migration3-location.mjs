import { execFileSync } from "node:child_process";
import { randomUUID } from "node:crypto";

const cli = "./node_modules/.bin/supabase";
const env = execFileSync(cli, ["status", "-o", "env"], { encoding: "utf8" });
const values = new Map([...env.matchAll(/^(API_URL|ANON_KEY|SERVICE_ROLE_KEY)=(.*)$/gm)].map((m) => [m[1], m[2].replace(/^['\"]|['\"]$/g, "")]));
const api = values.get("API_URL")?.replace(/\/$/, "");
const anonKey = values.get("ANON_KEY");
const serviceKey = values.get("SERVICE_ROLE_KEY");
if (!api || !/^https?:\/\/(127\.0\.0\.1|localhost):54321$/.test(api) || !anonKey || !serviceKey) throw new Error("Migration 3 tests require local Supabase status credentials.");

async function request(path, options = {}) {
  return fetch(`${api}${path}`, { ...options, headers: { apikey: anonKey, "content-type": "application/json", ...(options.headers || {}) }});
}
async function rpc(name, token, body) {
  return request(`/rest/v1/rpc/${name}`, { method: "POST", headers: { authorization: `Bearer ${token || anonKey}` }, body: JSON.stringify(body) });
}
async function createUser(email, password, fullName) {
  const response = await request("/auth/v1/admin/users", { method: "POST", headers: { authorization: `Bearer ${serviceKey}` }, body: JSON.stringify({ email, password, email_confirm: true, user_metadata: { full_name: fullName } }) });
  if (!response.ok) throw new Error(`Could not create local test user (${response.status})`);
  return response.json();
}
async function signIn(email, password) {
  const response = await request("/auth/v1/token?grant_type=password", { method: "POST", body: JSON.stringify({ email, password }) });
  if (!response.ok) throw new Error(`Could not sign in local test user (${response.status})`);
  return response.json();
}
function psql(sql) {
  const container = execFileSync("docker", ["ps", "--filter", "name=supabase_db_", "--format", "{{.Names}}"], { encoding: "utf8" }).trim();
  return execFileSync("docker", ["exec", container, "psql", "-X", "-A", "-t", "-U", "supabase_admin", "-d", "postgres", "-v", "ON_ERROR_STOP=1", "-c", sql], { encoding: "utf8" });
}
function assert(value, message) { if (!value) throw new Error(`FAIL: ${message}`); console.log(`PASS: ${message}`); }

const password = "Migration3-Test!Password9";
const createdUsers = [];
const createTracked = async (email, fullName) => { const user = await createUser(email, password, fullName); createdUsers.push(user); return user; };
let contributor;
let other;
let admin;
try {
  contributor = await createTracked(`m3-contributor-${randomUUID()}@example.test`, "Migration Three Contributor");
  other = await createTracked(`m3-other-${randomUUID()}@example.test`, "Migration Three Other User");
  admin = await createTracked(`m3-admin-${randomUUID()}@example.test`, "Migration Three Administrator");
  psql(`INSERT INTO app_private.user_roles (user_id, role, grant_source) VALUES ('${contributor.id}', 'contributor', 'administrator_grant'), ('${other.id}', 'contributor', 'administrator_grant'), ('${admin.id}', 'administrator', 'founder_bootstrap')`);
  const contributorSession = await signIn(contributor.email, password);
  const otherSession = await signIn(other.email, password);
  const adminSession = await signIn(admin.email, password);
  const publicRead = await request("/rest/v1/active_location_catalog?kind=eq.county&select=id,name");
  assert(publicRead.ok && (await publicRead.json()).length === 47, "anonymous can read the 47 active counties");
  const county = (await (await request("/rest/v1/active_location_catalog?kind=eq.county&select=id&limit=1")).json())[0].id;
  const equivalent = await Promise.all([
    rpc("submit_location_suggestion", contributorSession.access_token, { p_actor_id: contributor.id, p_parent_location_id: county, p_kind: "estate", p_suggested_name: "Concurrent Estate" }),
    rpc("submit_location_suggestion", otherSession.access_token, { p_actor_id: other.id, p_parent_location_id: county, p_kind: "estate", p_suggested_name: "  concurrent   estate " }),
  ]);
  assert(equivalent.filter((response) => response.ok).length === 1, "concurrent equivalent submissions create one suggestion");
  const submitted = await rpc("submit_location_suggestion", contributorSession.access_token, { p_actor_id: contributor.id, p_parent_location_id: county, p_kind: "estate", p_suggested_name: "HTTP Test Estate" });
  assert(submitted.ok, "active contributor can submit a suggestion");
  const suggestionId = await submitted.json();
  const own = await rpc("list_my_location_suggestions", contributorSession.access_token, { p_actor_id: contributor.id });
  assert(own.ok && (await own.json()).some((row) => row.id === suggestionId), "contributor can read own suggestions");
  const spoof = await rpc("list_my_location_suggestions", otherSession.access_token, { p_actor_id: contributor.id });
  assert(!spoof.ok, "cross-user suggestion access is denied");
  const unauthorized = await rpc("moderate_location_suggestion", contributorSession.access_token, { p_actor_id: contributor.id, p_suggestion_id: suggestionId, p_decision: "approved" });
  assert(!unauthorized.ok, "contributors cannot moderate suggestions");
  const approved = await rpc("moderate_location_suggestion", adminSession.access_token, { p_actor_id: admin.id, p_suggestion_id: suggestionId, p_decision: "approved" });
  assert(approved.ok, "administrator can approve a suggestion");
  const concurrentSuggestion = await rpc("submit_location_suggestion", contributorSession.access_token, { p_actor_id: contributor.id, p_parent_location_id: county, p_kind: "estate", p_suggested_name: "Concurrent Approval Estate" });
  const concurrentId = await concurrentSuggestion.json();
  const approvalRace = await Promise.all([
    rpc("moderate_location_suggestion", adminSession.access_token, { p_actor_id: admin.id, p_suggestion_id: concurrentId, p_decision: "approved" }),
    rpc("moderate_location_suggestion", adminSession.access_token, { p_actor_id: admin.id, p_suggestion_id: concurrentId, p_decision: "approved" }),
  ]);
  assert(approvalRace.filter((response) => response.ok).length === 1, "concurrent approvals finalize a suggestion once");
  const rejectedSubmission = await rpc("submit_location_suggestion", contributorSession.access_token, { p_actor_id: contributor.id, p_parent_location_id: county, p_kind: "estate", p_suggested_name: "HTTP Rejected Estate" });
  assert(rejectedSubmission.ok, "contributor can submit a second suggestion");
  const rejectedId = await rejectedSubmission.json();
  const missingReason = await rpc("moderate_location_suggestion", adminSession.access_token, { p_actor_id: admin.id, p_suggestion_id: rejectedId, p_decision: "rejected" });
  assert(!missingReason.ok, "administrator rejection without a reason is denied");
  const rejected = await rpc("moderate_location_suggestion", adminSession.access_token, { p_actor_id: admin.id, p_suggestion_id: rejectedId, p_decision: "rejected", p_reason: "Not sufficiently specific" });
  assert(rejected.ok, "administrator can reject with a reason");
  const privateRead = await request("/rest/v1/location_suggestions");
  assert(privateRead.status === 404, "private suggestion table is not exposed through the Data API");
} finally {
  for (const user of createdUsers) await request(`/auth/v1/admin/users/${user.id}`, { method: "DELETE", headers: { authorization: `Bearer ${serviceKey}` } });
}
