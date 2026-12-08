import { handleReferralRedirect } from "./handler.ts"

Deno.serve((req: Request) => handleReferralRedirect(
  req,
  Deno.env.get("SUPABASE_URL"),
  Deno.env.get("SUPABASE_ANON_KEY"),
))
