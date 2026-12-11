import { execFileSync, spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { fileURLToPath } from "node:url";
import path from "node:path";

const projectRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../..");
const cli = path.join(projectRoot, "node_modules", ".bin", "supabase");

function localStatus() {
  const output = execFileSync(cli, ["status", "-o", "env"], {
    cwd: projectRoot,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "ignore"],
  });
  const values = new Map();
  for (const line of output.split(/\r?\n/)) {
    const match = line.match(/^(API_URL|ANON_KEY|SERVICE_ROLE_KEY)=(.*)$/);
    if (!match) continue;
    let value = match[2];
    if (value.startsWith('"') && value.endsWith('"')) value = JSON.parse(value);
    else if (value.startsWith("'") && value.endsWith("'")) value = value.slice(1, -1);
    values.set(match[1], value);
  }
  const apiUrl = values.get("API_URL");
  const parsed = apiUrl ? new URL(apiUrl) : null;
  if (!parsed || !["127.0.0.1", "localhost", "::1"].includes(parsed.hostname) || parsed.port !== "54321") {
    throw new Error("Refusing governance tests unless the Supabase API is local loopback.");
  }
  const anonKey = values.get("ANON_KEY");
  const serviceKey = values.get("SERVICE_ROLE_KEY");
  if (!anonKey || !serviceKey) throw new Error("Local Supabase status is missing required test credentials.");
  return { apiUrl: apiUrl.replace(/\/$/, ""), anonKey, serviceKey };
}

function dbContainer() {
  const containers = execFileSync("docker", ["ps", "--filter", "name=supabase_db_", "--format", "{{.Names}}"], {
    encoding: "utf8",
    stdio: ["ignore", "pipe", "pipe"],
  }).trim().split(/\r?\n/).filter(Boolean);
  if (containers.length !== 1) throw new Error("Expected exactly one local Supabase database container.");
  return containers[0];
}

function psql(sql, user = "supabase_admin", allowFailure = false) {
  try {
    return execFileSync("docker", [
      "exec", dbContainer(), "psql", "-X", "-A", "-t", "-U", user, "-d", "postgres",
      "-v", "ON_ERROR_STOP=1", "-c", sql,
    ], { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
  } catch {
    if (allowFailure) return null;
    throw new Error(`Local database operation failed for trusted test role ${user}.`);
  }
}

function startPsql(sql, user = "postgres") {
  return new Promise((resolve, reject) => {
    const child = spawn("docker", [
      "exec", dbContainer(), "psql", "-X", "-A", "-t", "-U", user, "-d", "postgres",
      "-v", "ON_ERROR_STOP=1", "-c", sql,
    ], { stdio: ["ignore", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    child.stdout.setEncoding("utf8");
    child.stderr.setEncoding("utf8");
    child.stdout.on("data", (chunk) => { stdout += chunk; });
    child.stderr.on("data", (chunk) => { stderr += chunk; });
    child.once("error", reject);
    child.once("exit", (code) => resolve({ code, stdout, stderr }));
  });
}

function assert(condition, label) {
  if (!condition) throw new Error(`FAIL: ${label}`);
  console.log(`PASS: ${label}`);
}

async function request(url, { headers = {}, ...options } = {}) {
  return fetch(url, { ...options, headers, signal: AbortSignal.timeout(15_000) });
}

async function rpc(apiUrl, anonKey, name, user, body) {
  return request(`${apiUrl}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: {
      apikey: anonKey,
      authorization: user ? `Bearer ${user.token}` : `Bearer ${anonKey}`,
      "content-type": "application/json",
    },
    body: JSON.stringify(body ?? {}),
  });
}

async function startAdvisoryLockBlocker() {
  const child = spawn("docker", [
    "exec", "-i", dbContainer(), "psql", "-X", "-U", "supabase_admin", "-d", "postgres",
    "-v", "ON_ERROR_STOP=1", "-A", "-t",
  ], { stdio: ["pipe", "pipe", "pipe"] });
  let output = "";
  let errors = "";
  let resolveReady;
  let rejectReady;
  const ready = new Promise((resolve, reject) => { resolveReady = resolve; rejectReady = reject; });
  child.stdout.setEncoding("utf8");
  child.stderr.setEncoding("utf8");
  child.stdout.on("data", (chunk) => {
    output += chunk;
    if (output.includes("M2_GOVERNANCE_LOCK_HELD")) resolveReady();
  });
  child.stderr.on("data", (chunk) => { errors += chunk; });
  child.on("error", rejectReady);
  child.on("exit", (code) => {
    if (!output.includes("M2_GOVERNANCE_LOCK_HELD")) {
      rejectReady(new Error(`Could not acquire local governance lock (exit ${code}; ${errors.trim()}).`));
    }
  });
  const blocker = {
    child,
    release() {
      if (!child.stdin.destroyed && child.exitCode === null) {
        child.stdin.write("SELECT pg_catalog.pg_advisory_unlock(1212698948, 1);\n\\q\n");
      }
    },
    async waitForExit() {
      if (child.exitCode !== null) return;
      await new Promise((resolve, reject) => {
        child.once("exit", resolve);
        child.once("error", reject);
        if (child.exitCode !== null) resolve();
      });
    },
  };
  child.stdin.write(
    "SELECT pg_catalog.pg_advisory_lock(1212698948, 1);\n" +
    "SELECT 'M2_GOVERNANCE_LOCK_HELD';\n",
  );
  try {
    await Promise.race([
      ready,
      new Promise((_, reject) => setTimeout(() => reject(new Error("Timed out acquiring governance lock.")), 8000)),
    ]);
  } catch (error) {
    blocker.release();
    await blocker.waitForExit();
    throw error;
  }
  return blocker;
}

async function waitForContendingSessions(functionNames, minimum = 2, timeoutMs = 8000) {
  const names = Array.isArray(functionNames) ? functionNames : [functionNames];
  const queryFilter = names.map((name) => `query ILIKE '%${name}%'`).join(" OR ");
  const started = Date.now();
  while (Date.now() - started < timeoutMs) {
    const count = Number(psql(
      "SELECT pg_catalog.count(*) FROM pg_catalog.pg_stat_activity " +
      `WHERE datname = 'postgres' AND wait_event_type = 'Lock' AND (${queryFilter}) ` +
      "AND pid <> pg_catalog.pg_backend_pid()",
    ).trim());
    if (count >= minimum) return count;
    await new Promise((resolve) => setTimeout(resolve, 40));
  }
  throw new Error(`Did not observe ${minimum} HTTP sessions contending in ${functionName}.`);
}

const { apiUrl, anonKey, serviceKey } = localStatus();
if (Number(psql("SELECT pg_catalog.count(*) FROM app_private.founding_admin_bootstrap_state").trim()) !== 0) {
  throw new Error("This test permanently completes local bootstrap; run the migration test command, which resets the disposable local DB first.");
}

const fixtureTag = randomUUID();
const users = [];
const requestIds = [];
const userIds = [];

async function createUser(index, displayName) {
  const email = `migration2-${fixtureTag}-${index}@example.test`;
  const password = `M2_Test_${randomUUID()}q8`;
  const response = await request(`${apiUrl}/auth/v1/admin/users`, {
    method: "POST",
    headers: {
      apikey: serviceKey,
      authorization: `Bearer ${serviceKey}`,
      "content-type": "application/json",
    },
    body: JSON.stringify({
      email,
      password,
      email_confirm: true,
      user_metadata: { full_name: displayName, role: "administrator", status: "suspended" },
    }),
  });
  const created = await response.json().catch(() => ({}));
  if (!response.ok || !created.id) throw new Error(`Could not create local synthetic account (${response.status}).`);
  users.push({ id: created.id, token: null });
  userIds.push(created.id);
  const tokenResponse = await request(`${apiUrl}/auth/v1/token?grant_type=password`, {
    method: "POST",
    headers: { apikey: anonKey, "content-type": "application/json" },
    body: JSON.stringify({ email, password }),
  });
  const tokenBody = await tokenResponse.json().catch(() => ({}));
  if (!tokenResponse.ok || !tokenBody.access_token) throw new Error(`Synthetic account sign-in failed (${tokenResponse.status}).`);
  return { id: created.id, token: tokenBody.access_token };
}

function checkedUuidList(ids) {
  if (ids.some((id) => !/^[0-9a-f-]{36}$/i.test(id))) throw new Error("Refusing SQL fixture operation with an invalid UUID.");
  return ids.map((id) => `'${id}'::uuid`);
}

async function cleanup() {
  if (requestIds.length) {
    const literals = checkedUuidList(requestIds).join(", ");
    psql(`DELETE FROM app_private.founder_admin_removal_requests WHERE id IN (${literals})`);
  }
  for (const id of userIds) {
    const response = await request(`${apiUrl}/auth/v1/admin/users/${id}`, {
      method: "DELETE",
      headers: { apikey: serviceKey, authorization: `Bearer ${serviceKey}` },
    });
    if (!response.ok && response.status !== 404) throw new Error(`Could not delete local synthetic account (${response.status}).`);
  }
  if (userIds.length) {
    const literals = checkedUuidList(userIds).join(", ");
    psql(`DELETE FROM app_private.admin_audit_log WHERE target_id IN (${literals})`);
  }
}

try {
  const [founderA, founderB, founderC, ordinaryD, userE] = await Promise.all([
    createUser(1, "Migration Two Founder A"),
    createUser(2, "Migration Two Founder B"),
    createUser(3, "Migration Two Founder C"),
    createUser(4, "Migration Two Ordinary Admin D"),
    createUser(5, "Migration Two User E"),
  ]);
  users.splice(0, users.length, founderA, founderB, founderC, ordinaryD, userE);

  const privateBootstrap = await request(`${apiUrl}/rest/v1/rpc/bootstrap_founding_administrators`, {
    method: "POST",
    headers: {
      apikey: anonKey,
      authorization: `Bearer ${founderA.token}`,
      "content-type": "application/json",
      "content-profile": "app_private",
    },
    body: JSON.stringify({
      p_founder_one: founderA.id,
      p_founder_two: founderB.id,
      p_founder_three: founderC.id,
    }),
  });
  assert(!privateBootstrap.ok, "authenticated Data API requests cannot reach private bootstrap");

  const founderIds = checkedUuidList([founderA.id, founderB.id, founderC.id]);
  const bootstrapSql = `SELECT app_private.bootstrap_founding_administrators(${founderIds.join(", ")});`;
  const bootstrapBlocker = await startAdvisoryLockBlocker();
  let bootstrapResults;
  let bootstrapAttempts;
  try {
    bootstrapAttempts = [startPsql(bootstrapSql), startPsql(bootstrapSql)];
    const waiting = await waitForContendingSessions("bootstrap_founding_administrators");
    bootstrapBlocker.release();
    bootstrapResults = await Promise.all(bootstrapAttempts);
    assert(waiting >= 2, "two trusted PostgreSQL bootstrap sessions contended on the database lock");
  } finally {
    bootstrapBlocker.release();
    await bootstrapBlocker.waitForExit();
    if (bootstrapAttempts && !bootstrapResults) await Promise.allSettled(bootstrapAttempts);
  }
  assert(bootstrapResults.filter((result) => result.code === 0).length === 1,
    "simultaneous bootstrap attempts produce exactly one success");
  assert(Number(psql("SELECT pg_catalog.count(*) FROM app_private.founding_admin_slots WHERE founder_user_id IS NOT NULL").trim()) === 3,
    "trusted database operator bootstrap assigns exactly three founder slots");
  assert(Number(psql("SELECT pg_catalog.count(*) FROM app_private.admin_audit_log WHERE action='founding_admin_bootstrap_completed'").trim()) === 1,
    "operator bootstrap creates one immutable audit event");
  assert(psql(bootstrapSql, "postgres", true) === null,
    "trusted operator repeat bootstrap is rejected");

  const noBootstrapWrapper = await rpc(apiUrl, anonKey, "bootstrap_founding_administrators", founderA, {
    p_founder_one: founderA.id, p_founder_two: founderB.id, p_founder_three: founderC.id,
  });
  assert(!noBootstrapWrapper.ok, "no bootstrap RPC is exposed through the public Data API");

  const appointment = await rpc(apiUrl, anonKey, "appoint_ordinary_administrator", founderA, { p_target_id: ordinaryD.id });
  assert(appointment.ok, "founder appoints an ordinary administrator through the Data API");
  const deniedAppointment = await rpc(apiUrl, anonKey, "appoint_ordinary_administrator", ordinaryD, { p_target_id: userE.id });
  assert(!deniedAppointment.ok, "ordinary administrator cannot appoint another administrator");
  const revoked = await rpc(apiUrl, anonKey, "revoke_ordinary_administrator", founderB, { p_target_id: ordinaryD.id });
  assert(revoked.ok, "founder revokes an ordinary administrator through the Data API");
  const restoredD = await rpc(apiUrl, anonKey, "restore_administrator", founderC, { p_target_id: ordinaryD.id });
  assert(restoredD.ok, "one founder restores a former administrator through the Data API");

  psql(`UPDATE app_private.profiles SET status='suspended', status_reason='local test fixture' WHERE id='${founderC.id}'::uuid`);
  const suspendedContextResponse = await rpc(apiUrl, anonKey, "get_my_account_context", founderC, { p_actor_id: founderC.id });
  const suspendedContext = await suspendedContextResponse.json().catch(() => []);
  assert(suspendedContextResponse.ok && suspendedContext[0]?.account_status === "suspended"
    && suspendedContext[0]?.roles?.includes("administrator"),
    "account context keeps status distinct from an assigned administrator role");
  const suspendedGovernance = await rpc(apiUrl, anonKey, "appoint_ordinary_administrator", founderC, { p_target_id: userE.id });
  assert(!suspendedGovernance.ok, "suspended founder cannot exercise administrator authority while its role grant remains assigned");
  psql(`UPDATE app_private.profiles SET status='active', status_reason=NULL WHERE id='${founderC.id}'::uuid`);

  const steppedDown = await rpc(apiUrl, anonKey, "step_down_administrator", founderA, { p_actor_id: founderA.id });
  assert(steppedDown.ok, "founder voluntarily steps down using Migration 1's existing operation");
  const contextAfterStepDown = await rpc(apiUrl, anonKey, "get_my_account_context", founderA, { p_actor_id: founderA.id });
  const steppedDownContext = await contextAfterStepDown.json().catch(() => []);
  assert(contextAfterStepDown.ok && !steppedDownContext[0]?.roles?.includes("administrator"),
    "step-down removes administrator capability while founder designation remains");
  assert(Number(psql(`SELECT pg_catalog.count(*) FROM app_private.founding_admin_slots WHERE founder_user_id='${founderA.id}'::uuid`).trim()) === 1,
    "step-down preserves the founder slot");
  const founderDesignationAlone = await rpc(apiUrl, anonKey, "appoint_ordinary_administrator", founderA, { p_target_id: userE.id });
  assert(!founderDesignationAlone.ok, "retained founder designation alone grants no administrator operation");
  const restoredFounder = await rpc(apiUrl, anonKey, "restore_administrator", founderB, { p_target_id: founderA.id });
  assert(restoredFounder.ok, "active founder restores a stepped-down founding administrator");

  const appointE = await rpc(apiUrl, anonKey, "appoint_ordinary_administrator", founderA, { p_target_id: userE.id });
  assert(appointE.ok, "founder appoints the second ordinary administrator for concurrency coverage");
  const revokeE = await rpc(apiUrl, anonKey, "revoke_ordinary_administrator", founderC, { p_target_id: userE.id });
  assert(revokeE.ok, "founder revokes the second ordinary administrator before restoration race");
  const roleRaceBlocker = await startAdvisoryLockBlocker();
  let roleRaceResults;
  let roleRaceAttempts;
  try {
    roleRaceAttempts = Promise.all([
      rpc(apiUrl, anonKey, "restore_administrator", founderA, { p_target_id: userE.id }),
      rpc(apiUrl, anonKey, "revoke_ordinary_administrator", founderB, { p_target_id: ordinaryD.id }),
    ]);
    const waiting = await waitForContendingSessions(["restore_administrator", "revoke_ordinary_administrator"]);
    roleRaceBlocker.release();
    roleRaceResults = await roleRaceAttempts;
    assert(waiting >= 2, "restoration and revocation HTTP requests contended on the shared database lock");
  } finally {
    roleRaceBlocker.release();
    await roleRaceBlocker.waitForExit();
    if (roleRaceAttempts && !roleRaceResults) await Promise.allSettled([roleRaceAttempts]);
  }
  assert(roleRaceResults.every((response) => response.ok),
    "concurrent restoration and revocation both complete without privilege-write races");
  assert(Number(psql(`SELECT pg_catalog.count(*) FROM app_private.user_roles WHERE user_id='${userE.id}'::uuid AND role='administrator' AND revoked_at IS NULL`).trim()) === 1
    && Number(psql(`SELECT pg_catalog.count(*) FROM app_private.user_roles WHERE user_id='${ordinaryD.id}'::uuid AND role='administrator' AND revoked_at IS NULL`).trim()) === 0,
    "concurrent restoration and revocation leave one restored grant and no revoked target grant");
  assert(Number(psql("SELECT pg_catalog.count(*) FROM app_private.user_roles r JOIN app_private.profiles p ON p.id=r.user_id WHERE p.status='active' AND r.role='administrator' AND r.revoked_at IS NULL").trim()) === 4,
    "active administrator count remains nonzero after concurrent restoration and revocation");
  const roleRaceAudit = Number(psql(`SELECT pg_catalog.count(*) FROM app_private.admin_audit_log WHERE target_id IN ('${userE.id}'::uuid, '${ordinaryD.id}'::uuid) AND action IN ('administrator_role_restored','administrator_role_revoked')`).trim());
  assert(roleRaceAudit === 5, "concurrent role changes retain audit events for all related grant/revocation transitions");
  const revokeRestoredE = await rpc(apiUrl, anonKey, "revoke_ordinary_administrator", founderA, { p_target_id: userE.id });
  assert(revokeRestoredE.ok, "restored ordinary administrator can be revoked after race assertions");

  const selfInitiation = await rpc(apiUrl, anonKey, "initiate_founder_admin_removal", founderA, { p_target_id: founderA.id });
  assert(!selfInitiation.ok, "founder cannot initiate their own involuntary removal");
  const initiationBlocker = await startAdvisoryLockBlocker();
  let initiationResults;
  let initiationPromise;
  try {
    initiationPromise = Promise.all([
      rpc(apiUrl, anonKey, "initiate_founder_admin_removal", founderB, { p_target_id: founderA.id }),
      rpc(apiUrl, anonKey, "initiate_founder_admin_removal", founderC, { p_target_id: founderA.id }),
    ]);
    const waiting = await waitForContendingSessions("initiate_founder_admin_removal");
    initiationBlocker.release();
    initiationResults = await initiationPromise;
    assert(waiting >= 2, "two independently authenticated initiation requests contended on the database lock");
  } finally {
    initiationBlocker.release();
    await initiationBlocker.waitForExit();
    if (initiationPromise && !initiationResults) await Promise.allSettled([initiationPromise]);
  }
  const initiationBodies = await Promise.all(initiationResults.map((response) => response.json().catch(() => null)));
  const successfulInitiation = initiationResults.findIndex((response) => response.ok);
  const initiated = initiationBodies[successfulInitiation];
  const requestId = initiated?.[0]?.request_id;
  assert(successfulInitiation >= 0 && initiationResults.filter((response) => response.ok).length === 1
    && requestId && initiated?.[0]?.request_status === "pending",
    "concurrent duplicate removal initiations produce exactly one pending request");
  requestIds.push(requestId);

  const pendingList = await rpc(apiUrl, anonKey, "list_pending_founder_removals", founderB);
  const pendingRows = await pendingList.json().catch(() => []);
  assert(pendingList.ok && pendingRows.some((row) => row.request_id === requestId && row.approvals_received === 0),
    "required founder can inspect a pending removal request");
  const targetApproval = await rpc(apiUrl, anonKey, "approve_founder_admin_removal", founderA, { p_request_id: requestId });
  assert(!targetApproval.ok, "affected founder cannot approve their own removal");

  const blocker = await startAdvisoryLockBlocker();
  let approvalResults;
  let approvalPromise;
  try {
    approvalPromise = Promise.all([
      rpc(apiUrl, anonKey, "approve_founder_admin_removal", founderB, { p_request_id: requestId }),
      rpc(apiUrl, anonKey, "approve_founder_admin_removal", founderC, { p_request_id: requestId }),
    ]);
    const waiting = await waitForContendingSessions("approve_founder_admin_removal");
    blocker.release();
    approvalResults = await approvalPromise;
    assert(waiting >= 2, "two independently authenticated approvals contended on the database lock");
  } finally {
    blocker.release();
    await blocker.waitForExit();
    if (approvalPromise && !approvalResults) await Promise.allSettled([approvalPromise]);
  }
  const approvalBodies = await Promise.all(approvalResults.map((response) => response.json().catch(() => null)));
  assert(approvalResults.every((response) => response.ok) && approvalBodies.includes("pending") && approvalBodies.includes("completed"),
    "concurrent required approvals serialize as one pending approval and one atomic completion");
  assert(Number(psql(`SELECT pg_catalog.count(*) FROM app_private.user_roles WHERE user_id='${founderA.id}'::uuid AND role='administrator' AND revoked_at IS NULL`).trim()) === 0,
    "two-founder completion revokes the target founder's administrator role");
  assert(Number(psql(`SELECT pg_catalog.count(*) FROM app_private.founding_admin_slots WHERE founder_user_id='${founderA.id}'::uuid`).trim()) === 1,
    "two-founder removal retains the target founder designation and slot");
  assert(Number(psql(`SELECT pg_catalog.count(*) FROM app_private.founder_admin_removal_approvals WHERE request_id='${requestId}'::uuid`).trim()) === 2,
    "two distinct approval records are stored");
  assert(Number(psql(`SELECT pg_catalog.count(*) FROM app_private.admin_audit_log WHERE request_id='${requestId}'::uuid AND action IN ('founding_admin_removal_initiated','founding_admin_removal_approved','founding_admin_role_revoked')`).trim()) === 4,
    "initiation, both approvals and final removal are audited");

  const blockedByA = await rpc(apiUrl, anonKey, "initiate_founder_admin_removal", founderC, { p_target_id: founderB.id });
  const blockedAResult = await blockedByA.json().catch(() => []);
  assert(blockedByA.ok && blockedAResult[0]?.request_status === "blocked",
    "removal is blocked when one required founder has lost active administrator privileges");
  requestIds.push(blockedAResult[0].request_id);
  const restoreA = await rpc(apiUrl, anonKey, "restore_administrator", founderB, { p_target_id: founderA.id });
  assert(restoreA.ok, "active founder restores a removed founder's administrator role");
  const stepDownC = await rpc(apiUrl, anonKey, "step_down_administrator", founderC, { p_actor_id: founderC.id });
  assert(stepDownC.ok, "required founder can step down, making the other slot unavailable");
  const blockedByC = await rpc(apiUrl, anonKey, "initiate_founder_admin_removal", founderA, { p_target_id: founderB.id });
  const blockedCResult = await blockedByC.json().catch(() => []);
  assert(blockedByC.ok && blockedCResult[0]?.request_status === "blocked",
    "removal is blocked when the other required founder is unavailable");
  requestIds.push(blockedCResult[0].request_id);
  const restoreC = await rpc(apiUrl, anonKey, "restore_administrator", founderA, { p_target_id: founderC.id });
  assert(restoreC.ok, "active founder restores a stepped-down founder's administrator role");

  assert(Number(psql(`SELECT pg_catalog.count(*) FROM app_private.user_roles WHERE user_id='${ordinaryD.id}'::uuid AND role='administrator' AND revoked_at IS NULL`).trim()) === 0,
    "ordinary administrator remains revoked after concurrency checks");
  const stepDownA = await rpc(apiUrl, anonKey, "step_down_administrator", founderA, { p_actor_id: founderA.id });
  const stepDownCAgain = await rpc(apiUrl, anonKey, "step_down_administrator", founderC, { p_actor_id: founderC.id });
  assert(stepDownA.ok && stepDownCAgain.ok, "two of three active founders may step down while one remains");
  const finalAdminAttempt = await rpc(apiUrl, anonKey, "step_down_administrator", founderB, { p_actor_id: founderB.id });
  assert(!finalAdminAttempt.ok, "last-active-administrator safeguard rejects the final concurrent governance reduction");
  assert(Number(psql("SELECT pg_catalog.count(*) FROM app_private.user_roles r JOIN app_private.profiles p ON p.id=r.user_id WHERE p.status='active' AND r.role='administrator' AND r.revoked_at IS NULL").trim()) === 1,
    "database retains one active administrator after governance transitions");

  const anonymousGovernance = await rpc(apiUrl, anonKey, "appoint_ordinary_administrator", null, { p_target_id: userE.id });
  assert(!anonymousGovernance.ok, "anonymous caller cannot perform administrator governance");
  console.log("Migration 2 local governance HTTP checks completed.");
} finally {
  await cleanup();
}
