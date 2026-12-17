// Run: node --experimental-strip-types --test supabase/functions/retention-purge/handler.test.ts
import { test } from "node:test";
import assert from "node:assert/strict";
import { handle, safeEqual } from "./handler.ts";

const SECRET = "s".repeat(40);
const ENV = { PURGE_JOB_SECRET: SECRET, SUPABASE_URL: "https://db.example", SUPABASE_SERVICE_ROLE_KEY: "service-key" };
const req = (opts: { method?: string; secret?: string; query?: string } = {}) =>
  new Request(`https://fn.example/retention-purge${opts.query ?? ""}`, {
    method: opts.method ?? "POST",
    headers: opts.secret === undefined ? { "x-purge-secret": SECRET } : { "x-purge-secret": opts.secret },
  });
const rpc = (status: number, body: unknown, seen: { url?: string; init?: RequestInit } = {}) =>
  async (url: string, init: RequestInit) => { seen.url = url; seen.init = init; return new Response(JSON.stringify(body), { status }); };
const silent = () => {};

test("EF01 only POST", async () => {
  assert.equal((await handle(req({ method: "GET" }), ENV, rpc(200, {}), silent)).status, 405);
});
test("EF02 wrong or missing secret is refused and the database is not called", async () => {
  let called = false;
  const f = async () => { called = true; return new Response("{}"); };
  assert.equal((await handle(req({ secret: "nope" }), ENV, f, silent)).status, 401);
  assert.equal((await handle(req({ secret: "" }), ENV, f, silent)).status, 401);
  assert.equal(called, false);
});
test("EF03 refuses to run with no secret or a short one configured", async () => {
  assert.equal((await handle(req(), { ...ENV, PURGE_JOB_SECRET: undefined }, rpc(200, {}), silent)).status, 500);
  assert.equal((await handle(req({ secret: "short" }), { ...ENV, PURGE_JOB_SECRET: "short" }, rpc(200, {}), silent)).status, 500);
});
test("EF04 calls the RPC as the service role, dry_run passed through", async () => {
  const seen: { url?: string; init?: RequestInit } = {};
  const r = await handle(req({ query: "?dry_run=true" }), ENV, rpc(200, { ok: true, dry_run: true, results: {} }, seen), silent);
  assert.equal(r.status, 200);
  assert.equal(seen.url, "https://db.example/rest/v1/rpc/run_retention_purges");
  assert.deepEqual(JSON.parse(String(seen.init?.body)), { p_dry_run: true });
  assert.equal((seen.init?.headers as Record<string, string>).authorization, "Bearer service-key");
});
test("EF05 a failing purge makes the run non-2xx so the scheduler alerts", async () => {
  const r = await handle(req(), ENV, rpc(200, { ok: false, dry_run: false, results: { purge_x: { error: "22012" } } }), silent);
  assert.equal(r.status, 500);
});
test("EF06 RPC errors are reported by status only; the body is never logged or returned", async () => {
  const logs: string[] = [];
  const r = await handle(req(), ENV, rpc(400, { message: "value +966501234567 broke" }), (m) => logs.push(m));
  assert.equal(r.status, 502);
  assert.ok(!(await r.text()).includes("+966"));
  assert.ok(!logs.join("\n").includes("+966"));
});
test("EF07 the secret and service key never appear in logs or responses", async () => {
  const logs: string[] = [];
  const r = await handle(req(), ENV, rpc(200, { ok: true, dry_run: false, results: { purge_rate_limits: { deleted: 3 } } }), (m) => logs.push(m));
  const all = (await r.text()) + logs.join("\n");
  assert.ok(!all.includes(SECRET) && !all.includes("service-key"));
  assert.ok(logs.join("\n").includes('"deleted":3'));
});
test("EF08 database unreachable -> 502", async () => {
  const r = await handle(req(), ENV, async () => { throw new Error("ECONNREFUSED db.example"); }, silent);
  assert.equal(r.status, 502);
});
test("EF09 safeEqual", () => {
  assert.equal(safeEqual("abc", "abc"), true);
  assert.equal(safeEqual("abc", "abd"), false);
  assert.equal(safeEqual("abc", "abcd"), false);
});
