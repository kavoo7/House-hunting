import { execFileSync } from "node:child_process";
import { spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { fileURLToPath } from "node:url";
import path from "node:path";

const projectRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../..");
const cli = path.join(projectRoot, "node_modules", ".bin", "supabase");

function localStatus() {
  let output;
  try {
    output = execFileSync(cli, ["status", "-o", "env"], {
      cwd: projectRoot,
      encoding: "utf8",
      stdio: ["ignore", "pipe", "ignore"],
    });
  } catch {
    throw new Error("Could not read local Supabase status; start the local stack first.");
  }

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
  if (
    !parsed ||
    !["127.0.0.1", "localhost", "::1"].includes(parsed.hostname) ||
    parsed.port !== "54321"
  ) {
    throw new Error("Refusing HTTP tests unless Supabase API_URL is the local loopback service.");
  }
  const anonKey = values.get("ANON_KEY");
  const serviceKey = values.get("SERVICE_ROLE_KEY");
  if (!anonKey || !serviceKey) throw new Error("Local Supabase status is missing required test credentials.");
  return { apiUrl: apiUrl.replace(/\/$/, ""), anonKey, serviceKey };
}

function localDatabaseContainer() {
  let containers;
  try {
    containers = execFileSync("docker", ["ps", "--filter", "name=supabase_db_", "--format", "{{.Names}}"], {
      encoding: "utf8",
      stdio: ["ignore", "pipe", "pipe"],
    }).trim().split(/\r?\n/).filter(Boolean);
  } catch {
    throw new Error("Could not locate the running local Supabase database container for fixture cleanup.");
  }
  if (containers.length !== 1) {
    throw new Error("Expected exactly one running local Supabase database container for fixture cleanup.");
  }
  return containers[0];
}

function queryLocalDatabase(sql) {
  try {
    return execFileSync("docker", [
      "exec", localDatabaseContainer(), "psql", "-X", "-A", "-t", "-U", "supabase_admin", "-d", "postgres",
      "-v", "ON_ERROR_STOP=1", "-c", sql,
    ], { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
  } catch {
    throw new Error("A local synthetic-fixture database query failed.");
  }
}

function runLocalDatabaseAdminSql(sql) {
  queryLocalDatabase(sql);
}

async function startAdvisoryLockBlocker() {
  const child = spawn("docker", [
    "exec", "-i", localDatabaseContainer(), "psql", "-X", "-U", "supabase_admin", "-d", "postgres",
    "-v", "ON_ERROR_STOP=1", "-A", "-t",
  ], { stdio: ["pipe", "pipe", "pipe"] });
  let output = "";
  let errors = "";
  let readyResolve;
  let readyReject;
  const ready = new Promise((resolve, reject) => {
    readyResolve = resolve;
    readyReject = reject;
  });
  child.stdout.setEncoding("utf8");
  child.stderr.setEncoding("utf8");
  child.stdout.on("data", (chunk) => {
    output += chunk;
    if (output.includes("M1_ADMIN_LOCK_HELD")) readyResolve();
  });
  child.stderr.on("data", (chunk) => { errors += chunk; });
  child.on("error", (error) => readyReject(error));
  child.on("exit", (code) => {
    if (!output.includes("M1_ADMIN_LOCK_HELD")) {
      readyReject(new Error(`Could not acquire concurrency-test lock (exit ${code}; ${errors.trim()}).`));
    }
  });
  child.stdin.write(
    "SELECT pg_catalog.pg_advisory_lock(1212698948, 1);\n" +
    "SELECT 'M1_ADMIN_LOCK_HELD';\n",
  );
  const timeout = new Promise((_, reject) => {
    setTimeout(() => reject(new Error("Timed out acquiring the local concurrency-test lock.")), 8000);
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
  try {
    await Promise.race([ready, timeout]);
  } catch (error) {
    blocker.release();
    await blocker.waitForExit();
    throw error;
  }
  return blocker;
}

async function waitForCompetingDatabaseSessions(minimum, timeoutMs = 8000) {
  const startedAt = Date.now();
  while (Date.now() - startedAt < timeoutMs) {
    const count = Number(queryLocalDatabase(
      "SELECT pg_catalog.count(*) FROM pg_catalog.pg_stat_activity " +
      "WHERE datname = 'postgres' AND wait_event_type = 'Lock' " +
      "AND query ILIKE '%step_down_administrator%' " +
      "AND pid <> pg_catalog.pg_backend_pid()",
    ).trim());
    if (count >= minimum) return count;
    await new Promise((resolve) => setTimeout(resolve, 40));
  }
  throw new Error(`Did not observe ${minimum} distinct HTTP database sessions waiting on the administrator lock.`);
}

function cleanLocalAudit(ids) {
  if (ids.length === 0) return;
  if (ids.some((id) => !/^[0-9a-f-]{36}$/i.test(id))) {
    throw new Error("Refusing local cleanup with a non-UUID fixture identifier.");
  }
  const literals = ids.map((id) => `'${id}'::uuid`).join(", ");
  runLocalDatabaseAdminSql(`DELETE FROM app_private.admin_audit_log WHERE target_id IN (${literals})`);
}

async function request(url, { headers = {}, ...options } = {}) {
  return fetch(url, {
    ...options,
    headers,
    signal: AbortSignal.timeout(12_000),
  });
}

function assert(condition, label) {
  if (!condition) throw new Error(`FAIL: ${label}`);
  console.log(`PASS: ${label}`);
}

const { apiUrl, anonKey, serviceKey } = localStatus();
const userIds = [];
const fixtureTag = randomUUID();

async function createUser(index) {
  const email = `migration1-${fixtureTag}-${index}@example.test`;
  const password = `M1-Test_${randomUUID()}a7`;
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
      user_metadata: {
        full_name: `Synthetic Migration One ${index}`,
        role: "administrator",
        account_status: "suspended",
      },
    }),
  });
  const body = await response.json().catch(() => ({}));
  if (!response.ok || !body.id) throw new Error(`Could not create local synthetic Auth user (${response.status}).`);
  userIds.push(body.id);

  const login = await request(`${apiUrl}/auth/v1/token?grant_type=password`, {
    method: "POST",
    headers: { apikey: anonKey, "content-type": "application/json" },
    body: JSON.stringify({ email, password }),
  });
  const loginBody = await login.json().catch(() => ({}));
  if (!login.ok || !loginBody.access_token) throw new Error(`Synthetic user sign-in failed (${login.status}).`);
  return { id: body.id, token: loginBody.access_token };
}

async function rpc(name, user, body, key = anonKey) {
  return request(`${apiUrl}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: {
      apikey: key,
      authorization: user ? `Bearer ${user.token}` : `Bearer ${key}`,
      "content-type": "application/json",
    },
    body: JSON.stringify(body),
  });
}

try {
  const first = await createUser(1);
  const second = await createUser(2);

  const contextOneResponse = await rpc("get_my_account_context", first, { p_actor_id: first.id });
  const contextOne = await contextOneResponse.json().catch(() => null);
  assert(
    contextOneResponse.ok && contextOne?.[0]?.profile_id === first.id,
    `Data API identity wrapper resolves the first authenticated Auth UUID (HTTP ${contextOneResponse.status}; body ${JSON.stringify(contextOne)})`,
  );
  assert(
    contextOne?.[0]?.account_status === "active" &&
      contextOne?.[0]?.roles?.length === 1 &&
      contextOne?.[0]?.roles?.[0] === "registered_user",
    "hostile user metadata does not change profile status or default role",
  );

  const contextTwoResponse = await rpc("get_my_account_context", second, { p_actor_id: second.id });
  const contextTwo = await contextTwoResponse.json().catch(() => null);
  assert(contextTwoResponse.ok && contextTwo?.[0]?.profile_id === second.id,
    "a second JWT resolves only its own Auth UUID");

  const substituted = await rpc("get_my_account_context", first, { p_actor_id: second.id });
  assert([400, 401, 403].includes(substituted.status),
    "a caller cannot substitute another user's UUID");

  const anonymous = await rpc("get_my_account_context", null, { p_actor_id: first.id });
  assert([401, 403].includes(anonymous.status), "anonymous identity request is rejected");

  const jwtParts = first.token.split(".");
  const alteredClaims = JSON.parse(Buffer.from(jwtParts[1], "base64url").toString("utf8"));
  alteredClaims.sub = second.id;
  const forgedToken = `${jwtParts[0]}.${Buffer.from(JSON.stringify(alteredClaims)).toString("base64url")}.${jwtParts[2]}`;
  const forged = await request(`${apiUrl}/rest/v1/rpc/get_my_account_context`, {
    method: "POST",
    headers: {
      apikey: anonKey,
      authorization: `Bearer ${forgedToken}`,
      "content-type": "application/json",
    },
    body: JSON.stringify({ p_actor_id: second.id }),
  });
  assert(forged.status === 401, "a forged/altered-signature JWT is rejected");

  const privateSchemaCall = await request(`${apiUrl}/rest/v1/profiles?select=id`, {
    headers: {
      apikey: anonKey,
      authorization: `Bearer ${first.token}`,
      "accept-profile": "app_private",
    },
  });
  assert(!privateSchemaCall.ok, "private schema tables are not exposed through PostgREST");

  const privateFunctionCall = await request(`${apiUrl}/rest/v1/rpc/get_my_account_context`, {
    method: "POST",
    headers: {
      apikey: anonKey,
      authorization: `Bearer ${first.token}`,
      "content-type": "application/json",
      "content-profile": "app_private",
    },
    body: JSON.stringify({ p_actor_id: first.id }),
  });
  assert(!privateFunctionCall.ok, "private functions are not exposed through PostgREST");

  const deniedStepDown = await rpc("step_down_administrator", first, { p_actor_id: first.id });
  assert([400, 403].includes(deniedStepDown.status),
    "a registered user without administrator role cannot alter roles through the Data API");

  // Grant synthetic administrator fixtures only in the disposable local DB so
  // the real HTTP role operation and final-admin guard can be exercised.
  runLocalDatabaseAdminSql(
    `INSERT INTO app_private.user_roles (user_id, role, grant_source) VALUES ` +
      `('${first.id}'::uuid, 'administrator', 'founder_bootstrap'), ` +
      `('${second.id}'::uuid, 'administrator', 'founder_bootstrap')`,
  );
  const blocker = await startAdvisoryLockBlocker();
  let concurrentResults;
  let resultsPromise;
  try {
    resultsPromise = Promise.all([
      rpc("step_down_administrator", first, { p_actor_id: first.id }),
      rpc("step_down_administrator", second, { p_actor_id: second.id }),
    ]);
    const waitingSessions = await waitForCompetingDatabaseSessions(2);
    blocker.release();
    concurrentResults = await resultsPromise;
    assert(waitingSessions >= 2, "two separate authenticated HTTP requests contended on the shared database lock");
  } finally {
    blocker.release();
    await blocker.waitForExit();
    if (resultsPromise && !concurrentResults) await Promise.allSettled([resultsPromise]);
  }

  const successfulStepDowns = concurrentResults.filter((response) => response.ok).length;
  const deniedStepDowns = concurrentResults.filter((response) => [400, 403, 409].includes(response.status)).length;
  assert(successfulStepDowns === 1 && deniedStepDowns === 1,
    "concurrent administrator step-downs allow one success and reject the operation that would remove the last active administrator");
  if (![first.id, second.id].every((id) => /^[0-9a-f-]{36}$/i.test(id))) {
    throw new Error("Refusing concurrency verification with a non-UUID synthetic identity.");
  }
  const remainingAdministrators = Number(queryLocalDatabase(
    `SELECT pg_catalog.count(*) FROM app_private.user_roles AS r ` +
    `JOIN app_private.profiles AS p ON p.id = r.user_id ` +
    `WHERE r.user_id IN ('${first.id}'::uuid, '${second.id}'::uuid) ` +
    `AND r.role = 'administrator' AND r.revoked_at IS NULL AND p.status = 'active'`,
  ).trim());
  assert(remainingAdministrators === 1,
    "database state retains exactly one active administrator after concurrent requests");

  console.log("Migration 1 local HTTP identity checks completed.");
} finally {
  if (userIds.length > 0) {
    for (const id of userIds) {
      const response = await request(`${apiUrl}/auth/v1/admin/users/${id}`, {
        method: "DELETE",
        headers: {
          apikey: serviceKey,
          authorization: `Bearer ${serviceKey}`,
        },
      });
      if (!response.ok && response.status !== 404) {
        throw new Error(`Could not remove local synthetic Auth user (${response.status}).`);
      }
    }
    cleanLocalAudit(userIds);
  }
}
