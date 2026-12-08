import test from "node:test"
import assert from "node:assert/strict"
import { handleReferralRedirect } from "./handler.ts"

const request = (code) => new Request(`https://example.test/referral?code=${encodeURIComponent(code)}`)

test("valid codes redirect to the correct Play listing with normalized attribution", async () => {
  const response = await handleReferralRedirect(request(" ll234abc "), "https://example.test", "fixture-anon",
    async (url, options) => {
      assert.equal(url, "https://example.test/rest/v1/rpc/validate_referral_code")
      assert.deepEqual(JSON.parse(options.body), { p_code: "LL234ABC" })
      assert.equal(options.headers.apikey, "fixture-anon")
      return Response.json({ valid: true })
    })
  assert.equal(response.status, 302)
  const target = new URL(response.headers.get("Location"))
  assert.equal(target.searchParams.get("id"), "com.locallekker.app")
  const referrer = new URLSearchParams(target.searchParams.get("referrer"))
  assert.equal(referrer.get("utm_content"), "LL234ABC")
  assert.equal(referrer.get("utm_source"), "sales_rep")
})

test("invalid codes are rejected without a lookup", async () => {
  const response = await handleReferralRedirect(request("invalid"), "https://example.test", "fixture",
    async () => { throw new Error("Unexpected lookup") })
  assert.equal(response.status, 400)
})

test("name-and-number codes preserve the complete code in the Play referrer", async () => {
  for (const code of ["LLCTHABO1", "LLCTHABO1000000", "LLC\u674E124", "LL-THABO-000123", "LL-THABO-1000000", "LL-\u674E-000124"]) {
    const response = await handleReferralRedirect(request(code.toLowerCase()), "https://example.test", "fixture",
      async (_url, options) => {
        assert.deepEqual(JSON.parse(options.body), { p_code: code })
        return Response.json({ valid: true })
      })
    assert.equal(response.status, 302)
    const target = new URL(response.headers.get("Location"))
    assert.equal(new URLSearchParams(target.searchParams.get("referrer")).get("utm_content"), code)
  }
})

test("malformed compact codes are rejected without a lookup", async () => {
  for (const code of ["LLCTHABO0", "LLCTHABO01", "LLC1", "LLCTHABO-1", `LLCTHABO${"9".repeat(20)}`]) {
    const response = await handleReferralRedirect(request(code), "https://example.test", "fixture",
      async () => { throw new Error("Unexpected lookup") })
    assert.equal(response.status, 400, code)
  }
})

test("inactive codes are not silently redirected without attribution", async () => {
  const response = await handleReferralRedirect(request("LL234ABC"), "https://example.test", "fixture",
    async () => Response.json({ valid: false }))
  assert.equal(response.status, 404)
  assert.equal(response.headers.get("Location"), null)
})

test("missing configuration and lookup failures are explicit retryable errors", async () => {
  const missing = await handleReferralRedirect(request("LL234ABC"), undefined, undefined)
  assert.equal(missing.status, 503)
  for (const fetcher of [
    async () => new Response(null, { status: 500 }),
    async () => Response.json({}),
    async () => { throw new Error("Simulated network failure") },
  ]) {
    const response = await handleReferralRedirect(request("LL234ABC"), "https://example.test", "fixture", fetcher)
    assert.equal(response.status, 503)
    assert.equal(response.headers.get("Location"), null)
  }
})
