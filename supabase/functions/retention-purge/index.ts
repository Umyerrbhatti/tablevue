// TableVue · Edge Function `retention-purge` (Deno entry point). Logic and tests: handler.ts.
// Deploy (only with Umair's approval): supabase functions deploy retention-purge --no-verify-jwt
// (--no-verify-jwt because the scheduler authenticates with x-purge-secret, not a user JWT).
import { handle } from "./handler.ts";

Deno.serve((req) => handle(req, Deno.env.toObject(), fetch));
