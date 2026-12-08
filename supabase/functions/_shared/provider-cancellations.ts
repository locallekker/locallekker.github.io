export interface CancellationRequest {
  member_id: string
  email: string
  customer_code: string | null
  subscription_codes: string[]
  claim_token: string
}

export interface CancellationStore {
  assertUnsharedCustomer(request: CancellationRequest, customerCode: string): Promise<void>
  finish(request: CancellationRequest, error: string | null): Promise<void>
}

export interface CancellationProvider {
  cancellationInventory(customerCode: string | null, email: string): Promise<{ customerCode: string; codes: string[]; renewingCodes: string[] }>
  disableSubscription(code: string, expectedCustomerCode: string): Promise<void>
}

export async function processProviderCancellation(
  store: CancellationStore, provider: CancellationProvider, request: CancellationRequest,
): Promise<"complete" | "pending"> {
  try {
    const inventory = await provider.cancellationInventory(request.customer_code, request.email)
    await store.assertUnsharedCustomer(request, inventory.customerCode)
    for (const code of new Set([...inventory.codes, ...request.subscription_codes])) {
      await provider.disableSubscription(code, inventory.customerCode)
    }
    const confirmed = await provider.cancellationInventory(inventory.customerCode, request.email)
    if (confirmed.renewingCodes.length > 0 ||
      confirmed.codes.some(code => !inventory.codes.includes(code) && !request.subscription_codes.includes(code))) {
      throw new Error("Provider inventory changed during cancellation; another review is required")
    }
  } catch (error) {
    console.error(`Provider cancellation pending member=${request.member_id}`, error)
    await store.finish(request, error instanceof Error ? error.message : "Provider cancellation failed")
    return "pending"
  }
  await store.finish(request, null)
  return "complete"
}
