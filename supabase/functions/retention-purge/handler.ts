// TableVue · Edge Function `retention-purge` · request handling (pure; unit-tested under Node, served by Deno).
// Called once a day by the scheduler with the shared secret. It runs public.run_retention_purges()
// as the service role and returns per-purge counts. It never logs or returns row data.
// Env (Supabase secrets, never in code or config): PURGE_JOB_SECRET; SUPABASE_URL and
// SUPABASE_SERVICE_ROLE_KEY are provided by the Edge runtime.

export type Env = Record<string, string | undefined>;
export type FetchLike = (url: string, init: RequestInit) => Promise<Response>;

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

/** Constant-time comparison so the secret cannot be guessed byte by byte from response timing. */
export function safeEqual(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a), y = new TextEncoder().encode(b);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  return diff === 0;
}

export async function handle(req: Request, env: Env, fetchImpl: FetchLike, log: (m: string) => void = console.log): Promise<Response> {
  if (req.method !== "POST") return json(405, { error: "method_not_allowed" });
  const secret = env.PURGE_JOB_SECRET;
  if (!secret || secret.length < 32) {
    log("retention-purge: PURGE_JOB_SECRET missing or shorter than 32 chars; refusing to run");
    return json(500, { error: "not_configured" });
  }
  if (!safeEqual(req.headers.get("x-purge-secret") ?? "", secret)) return json(401, { error: "unauthorized" });
  if (!env.SUPABASE_URL || !env.SUPABASE_SERVICE_ROLE_KEY) return json(500, { error: "not_configured" });

  const dryRun = new URL(req.url).searchParams.get("dry_run") === "true";
  let res: Response;
  try {
    res = await fetchImpl(`${env.SUPABASE_URL}/rest/v1/rpc/run_retention_purges`, {
      method: "POST",
      headers: {
        apikey: env.SUPABASE_SERVICE_ROLE_KEY,
        authorization: `Bearer ${env.SUPABASE_SERVICE_ROLE_KEY}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({ p_dry_run: dryRun }),
    });
  } catch {
    log("retention-purge: database unreachable");
    return json(502, { error: "upstream_unreachable" });
  }
  if (!res.ok) {
    log(`retention-purge: rpc failed with HTTP ${res.status}`);   // status only: the body can quote values
    return json(502, { error: "rpc_failed", status: res.status });
  }
  const out = await res.json() as { ok: boolean; dry_run: boolean; results: Record<string, unknown> };
  log(`retention-purge: ok=${out.ok} dry_run=${out.dry_run} results=${JSON.stringify(out.results)}`);   // counts/SQLSTATEs only
  // Non-2xx when any purge failed, so the scheduler marks the run red and alerts.
  return json(out.ok ? 200 : 500, out);
}
