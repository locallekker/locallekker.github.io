import { serve } from "https://deno.land/std@0.168.0/http/server.ts"
import { createClient } from "https://esm.sh/@supabase/supabase-js@2"
import { PaystackBillingProvider } from "../_shared/subscription-billing-provider.ts"
import { processProviderCancellation, type CancellationRequest, type CancellationStore } from "../_shared/provider-cancellations.ts"

function isCancellationRequest(value: unknown): value is CancellationRequest {
  if (typeof value !== "object" || value === null) return false
  return "member_id" in value && typeof value.member_id === "string" &&
    "email" in value && typeof value.email === "string" &&
    "customer_code" in value && (value.customer_code === null || typeof value.customer_code === "string") &&
    "claim_token" in value && typeof value.claim_token === "string" &&
    "subscription_codes" in value && Array.isArray(value.subscription_codes) &&
    value.subscription_codes.every(code => typeof code === "string")
}

serve(async req => {
  const headers = { "Content-Type": "application/json" }
  const secret = Deno.env.get("CRON_SECRET")
  if (!secret || req.headers.get("x-cron-secret") !== secret) {
    return new Response(JSON.stringify({ error: "Unauthorized" }), { status: 401, headers })
  }
  if (req.method !== "POST") return new Response("Method not allowed", { status: 405 })
  try {
    const client = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!)
    const provider = new PaystackBillingProvider((Deno.env.get("PAYSTACK_SECRET_KEY") ?? "").trim())
    const store: CancellationStore = {
      async assertUnsharedCustomer(request, customerCode) {
        const checks = await Promise.all([
          client.from("profiles").select("id").neq("id",request.member_id)
            .eq("paystack_customer_code",customerCode).limit(1),
          client.from("profiles").select("id").neq("id",request.member_id)
            .ilike("email",request.email.replace(/[\\%_]/g,"\\$&")).limit(1),
        ])
        let shared = false
        for (const result of checks) {
          if (result.error) throw result.error
          if (!result.data) throw new Error("App identity inventory unavailable")
          if (result.data.length > 0) shared = true
        }
        if (shared) {
          throw new Error("Customer matches another app identity; administrator reconciliation required")
        }
      },
      async finish(request, error) {
        const { error: failure } = await client.rpc("finish_provider_cancellation", {
          p_member_id: request.member_id, p_token: request.claim_token, p_error: error,
        })
        if (failure) throw failure
      },
    }
    const { data: requests, error } = await client.rpc("claim_provider_cancellations", { p_limit: 5 })
    if (error) throw error
    if (!Array.isArray(requests) || !requests.every(isCancellationRequest)) throw new Error("Cancellation claims unavailable")
    const results = await Promise.all(requests.map(async request => ({
      member_id: request.member_id, state: await processProviderCancellation(store, provider, request),
    })))
    return new Response(JSON.stringify({ processed: results.length, results }), { headers })
  } catch (error) {
    console.error("Provider cancellation worker failed", error)
    return new Response(JSON.stringify({ error: "Provider cancellation worker failed; inspect durable requests" }),
      { status: 500, headers })
  }
})
