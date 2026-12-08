import test from "node:test"
import assert from "node:assert/strict"
import { PaystackBillingProvider } from "./subscription-billing-provider.ts"

test("provider subscription inventory fails closed for active or malformed results", async () => {
  const original = globalThis.fetch
  const provider = new PaystackBillingProvider("fixture-not-a-real-key")
  try {
    for (const data of [{}, { subscriptions: null }, { subscriptions: [{ status: "active" }] },
      { subscriptions: [{ status: "non-renewing" }] }, { subscriptions: [{ status: "attention" }] },
      { subscriptions: [{}] }]) {
      globalThis.fetch = async () => Response.json({ status: true, data })
      await assert.rejects(provider.assertNoRecurringSubscription("CUS_fixture"))
    }
    globalThis.fetch = async () => Response.json({ status: true, data: { subscriptions: [] } })
    await provider.assertNoRecurringSubscription("CUS_fixture")
  } finally { globalThis.fetch = original }
})

test("provider HTTP failures and missing transactions remain unknown, not failed", async () => {
  const original = globalThis.fetch
  const provider = new PaystackBillingProvider("fixture-not-a-real-key")
  try {
    globalThis.fetch = async () => Response.json({ status: false, message: "Transaction reference not found" }, { status: 404 })
    assert.equal(await provider.verify("ll-sub-fixture"), null)
    globalThis.fetch = async () => { throw new Error("connection interrupted") }
    assert.equal(await provider.verify("ll-sub-fixture"), null)
  } finally { globalThis.fetch = original }
})

test("provider verifies the exact reference with GET and preserves its recorded status", async () => {
  const original = globalThis.fetch
  const provider = new PaystackBillingProvider("fixture-not-a-real-key")
  try {
    globalThis.fetch = async (url, options) => {
      assert.equal(url, "https://api.paystack.co/transaction/verify/ll-sub-fixture")
      assert.equal(options.method, "GET")
      return Response.json({ status: true, data: {
        id: 42, reference: "ll-sub-fixture", status: "pending", amount: 9900, currency: "ZAR",
      } })
    }
    assert.equal((await provider.verify("ll-sub-fixture")).status, "pending")
  } finally { globalThis.fetch = original }
})

test("disableSubscription posts the subscription code with its email token", async () => {
  const original = globalThis.fetch
  const provider = new PaystackBillingProvider("fixture-not-a-real-key")
  try {
    const calls = []
    globalThis.fetch = async (url, options) => {
      calls.push({ url, method: options.method, body: options.body })
      if (options.method === "GET") {
        return Response.json({ status: true, data: { status: calls.length > 1 ? "non-renewing" : "active", email_token: "tok_fixture" } })
      }
      return Response.json({ status: true, data: {} })
    }
    await provider.disableSubscription("SUB_fixture")
    assert.equal(calls.length, 3)
    assert.equal(calls[0].url, "https://api.paystack.co/subscription/SUB_fixture")
    assert.equal(calls[1].url, "https://api.paystack.co/subscription/disable")
    assert.deepEqual(JSON.parse(calls[1].body), { code: "SUB_fixture", token: "tok_fixture" })
  } finally { globalThis.fetch = original }
})

test("disableSubscription requires confirmed stopped status and matching ownership", async () => {
  const original=globalThis.fetch
  const provider=new PaystackBillingProvider("fixture-not-a-real-key")
  try {
    let posts=0
    globalThis.fetch=async (url,options)=>{
      if(options.method==="POST") posts++
      return Response.json({status:true,data:{status:"active",email_token:"fixture",
        customer:{customer_code:"CUS_fixture"}}})
    }
    await assert.rejects(provider.disableSubscription("SUB_fixture","CUS_fixture"),/not confirmed/)
    assert.equal(posts,1)
    posts=0
    await assert.rejects(provider.disableSubscription("SUB_fixture","CUS_other"),/ownership mismatch/)
    assert.equal(posts,0)
  } finally {globalThis.fetch=original}
})

test("cancellation inventory discovers missing codes, paginates, and rejects cross-customer rows", async () => {
  const original=globalThis.fetch
  const provider=new PaystackBillingProvider("fixture-not-a-real-key")
  try {
    const calls=[]
    globalThis.fetch=async url=>{
      calls.push(url)
      if(url.includes("/customer/")) return Response.json({status:true,data:{id:42,
        email:"member@example.invalid",customer_code:"CUS_fixture"}})
      const page=url.includes("page=2")?2:1
      return Response.json({status:true,meta:{total:2},data:[{
        subscription_code:`SUB_${page}`,status:page===1?"active":"non-renewing",
        customer:{customer_code:"CUS_fixture"},
      }]})
    }
    const result=await provider.cancellationInventory(null,"member@example.invalid")
    assert.deepEqual(result.codes,["SUB_1","SUB_2"])
    assert.deepEqual(result.renewingCodes,["SUB_1"])
    assert(calls[0].includes("member%40example.invalid"))
    assert(calls[2].includes("page=2"))
    await assert.rejects(provider.cancellationInventory("CUS_wrong","member@example.invalid"),/identity mismatch/)
    globalThis.fetch=async url=>url.includes("/customer/")
      ? Response.json({status:true,data:{id:42,email:"member@example.invalid",customer_code:"CUS_fixture"}})
      : Response.json({status:true,meta:{total:1},data:[{subscription_code:"SUB_wrong",status:"active",
          customer:{customer_code:"CUS_other"}}]})
    await assert.rejects(provider.cancellationInventory("CUS_fixture","member@example.invalid"),/identity mismatch/)
  } finally {globalThis.fetch=original}
})

test("disableSubscription skips the disable call when the provider already stopped renewals", async () => {
  const original = globalThis.fetch
  const provider = new PaystackBillingProvider("fixture-not-a-real-key")
  try {
    for (const status of ["cancelled", "complete", "completed", "disabled", "non-renewing"]) {
      let postCalls = 0
      globalThis.fetch = async (url, options) => {
        if (options.method !== "GET") postCalls++
        return Response.json({ status: true, data: { status, email_token: "tok_fixture" } })
      }
      await provider.disableSubscription("SUB_fixture")
      assert.equal(postCalls, 0)
    }
  } finally { globalThis.fetch = original }
})

test("disableSubscription stays pending on missing token or provider failure", async () => {
  const original = globalThis.fetch
  const provider = new PaystackBillingProvider("fixture-not-a-real-key")
  try {
    globalThis.fetch = async () => Response.json({ status: true, data: { status: "active" } })
    await assert.rejects(provider.disableSubscription("SUB_fixture"))
    globalThis.fetch = async (url, options) => options.method === "GET"
      ? Response.json({ status: true, data: { status: "active", email_token: "tok_fixture" } })
      : Response.json({ status: false, message: "Subscription not disabled" }, { status: 400 })
    await assert.rejects(provider.disableSubscription("SUB_fixture"))
  } finally { globalThis.fetch = original }
})
