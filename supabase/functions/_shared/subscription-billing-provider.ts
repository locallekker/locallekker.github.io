import type { BillingProvider, VerifiedTransaction } from "./subscription-billing.ts"

interface ProviderResponse<T = Record<string, unknown>> {
  status: boolean
  message: string
  data: T
  meta?: { total?: number }
}

export class PaystackBillingProvider implements BillingProvider {
  private secret: string

  constructor(secret: string) {
    if (!secret) throw new Error("PAYSTACK_SECRET_KEY is not configured")
    this.secret = secret
  }

  private async request<T = Record<string, unknown>>(path: string, body?: Record<string, unknown>): Promise<ProviderResponse<T>> {
    const response = await fetch(`https://api.paystack.co${path}`, {
      method: body ? "POST" : "GET",
      headers: { Authorization: `Bearer ${this.secret}`, "Content-Type": "application/json" },
      ...(body ? { body: JSON.stringify(body) } : {}),
      signal: AbortSignal.timeout(20000),
    })
    const result = await response.json() as ProviderResponse<T>
    if (!response.ok || result.status !== true) {
      throw new Error(`Paystack request failed (${response.status}): ${result.message}`)
    }
    return result
  }

  async ensureCustomer(email: string, customerCode: string | null, name?: string | null, surname?: string | null): Promise<string> {
    if (customerCode) return customerCode
    // Customer creation also resolves an existing customer with the same email.
    const result = await this.request("/customer", {
      email, ...(name ? { first_name: name } : {}), ...(surname ? { last_name: surname } : {}),
    })
    if (typeof result.data.customer_code !== "string") throw new Error("Customer code missing from Paystack")
    return result.data.customer_code
  }

  async assertNoRecurringSubscription(customerCode: string): Promise<void> {
    const result = await this.request(`/customer/${encodeURIComponent(customerCode)}`)
    if (!Array.isArray(result.data.subscriptions)) throw new Error("Provider subscription inventory unavailable")
    const subscriptions: unknown[] = result.data.subscriptions
    const unresolved = subscriptions.some(subscription => {
      if (typeof subscription !== "object" || subscription === null || !("status" in subscription)) return true
      return !["complete", "cancelled", "disabled"].includes(String(subscription.status))
    })
    if (unresolved) throw new Error("billing_migration_required: A provider-managed subscription must be resolved first")
  }

  async submit(path: string, body: Record<string, unknown>): Promise<Record<string, unknown>> {
    return (await this.request(path, body)).data
  }

  async cancellationInventory(customerCode: string | null, email: string): Promise<{ customerCode: string; codes: string[]; renewingCodes: string[] }> {
    const customer = (await this.request(`/customer/${encodeURIComponent(customerCode || email)}`)).data
    if (typeof customer.id !== "number" || typeof customer.customer_code !== "string" ||
      typeof customer.email !== "string" || customer.email.toLowerCase() !== email.toLowerCase() ||
      (customerCode && customer.customer_code !== customerCode)) {
      throw new Error("Provider cancellation customer identity mismatch")
    }
    const codes = new Set<string>()
    const renewingCodes: string[] = []
    let seen = 0
    let total: number | undefined
    for (let page = 1; page <= 20; page++) {
      const result = await this.request<unknown[]>(`/subscription?customer=${customer.id}&perPage=100&page=${page}`)
      const pageTotal = result.meta?.total
      if (!Array.isArray(result.data) || typeof pageTotal !== "number" || !Number.isInteger(pageTotal) || pageTotal < 0) {
        throw new Error("Provider cancellation inventory unavailable")
      }
      if (total !== undefined && total !== pageTotal) throw new Error("Provider inventory changed during pagination")
      total = pageTotal
      for (const entry of result.data) {
        if (typeof entry !== "object" || entry === null ||
          !("subscription_code" in entry) || typeof entry.subscription_code !== "string" ||
          !entry.subscription_code.startsWith("SUB_") ||
          !("status" in entry) || !["active","attention","cancelled","complete","completed","disabled","non-renewing"].includes(String(entry.status)) ||
          !("customer" in entry) || typeof entry.customer !== "object" || entry.customer === null ||
          !("customer_code" in entry.customer) || entry.customer.customer_code !== customer.customer_code ||
          codes.has(entry.subscription_code)) {
          throw new Error("Provider cancellation inventory identity mismatch")
        }
        codes.add(entry.subscription_code)
        if (["active","attention"].includes(String(entry.status))) renewingCodes.push(entry.subscription_code)
      }
      seen += result.data.length
      if (seen === total) return { customerCode: customer.customer_code, codes: [...codes], renewingCodes }
      if (seen > total || result.data.length === 0) throw new Error("Provider cancellation inventory incomplete")
    }
    throw new Error("Provider cancellation inventory exceeds safe batch limit")
  }

  async disableSubscription(subscriptionCode: string, expectedCustomerCode?: string): Promise<void> {
    const result = await this.request(`/subscription/${encodeURIComponent(subscriptionCode)}`)
    const assertCustomer = (data: Record<string, unknown>) => {
      const customer = data.customer
      if (expectedCustomerCode && (typeof customer !== "object" || customer === null ||
        !("customer_code" in customer) || customer.customer_code !== expectedCustomerCode)) {
        throw new Error("Provider subscription cancellation ownership mismatch")
      }
    }
    assertCustomer(result.data)
    const stopped = ["cancelled", "complete", "completed", "disabled", "non-renewing"]
    const status = String(result.data.status ?? "")
    if (stopped.includes(status)) return
    if (!["active", "attention"].includes(status)) throw new Error("Unknown provider subscription status")
    const token = typeof result.data.email_token === "string" ? result.data.email_token.trim() : ""
    if (!token) throw new Error("Paystack subscription email token unavailable")
    await this.request("/subscription/disable", { code: subscriptionCode, token })
    const confirmed = (await this.request(`/subscription/${encodeURIComponent(subscriptionCode)}`)).data
    assertCustomer(confirmed)
    if (!stopped.includes(String(confirmed.status))) throw new Error("Provider cancellation is not confirmed")
  }

  async verify(reference: string): Promise<VerifiedTransaction | null> {
    try {
      const result = await this.request(`/transaction/verify/${encodeURIComponent(reference)}`)
      const data = result.data
      if ((typeof data.id !== "number" && typeof data.id !== "string") ||
        typeof data.reference !== "string" || typeof data.status !== "string" ||
        typeof data.amount !== "number" || typeof data.currency !== "string") {
        throw new Error("Invalid Paystack verification response")
      }
      return {
        id: data.id, reference: data.reference, status: data.status,
        amount: data.amount, currency: data.currency,
        paid_at: typeof data.paid_at === "string" ? data.paid_at : null,
        metadata: typeof data.metadata === "object" && data.metadata !== null ? data.metadata as Record<string, unknown> : null,
        authorization: typeof data.authorization === "object" && data.authorization !== null
          ? data.authorization as Record<string, unknown> : undefined,
        customer: typeof data.customer === "object" && data.customer !== null
          ? data.customer as Record<string, unknown> : undefined,
      }
    } catch (error) {
      console.error(`Paystack verification unavailable ref=${reference}`, error)
      return null
    }
  }
}
