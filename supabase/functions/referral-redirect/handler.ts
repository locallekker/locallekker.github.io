const PLAY_STORE_URL =
  "https://play.google.com/store/apps/details?id=com.locallekker.app"

export async function handleReferralRedirect(
  req: Request,
  supabaseUrl: string | undefined,
  anonKey: string | undefined,
  fetcher: typeof fetch = fetch,
): Promise<Response> {
  const headers = { "Cache-Control": "no-store" }
  if (req.method !== "GET" && req.method !== "HEAD") {
    return new Response("Use GET to open this referral link.", {
      status: 405, headers: { ...headers, Allow: "GET, HEAD" },
    })
  }
  const code = (new URL(req.url).searchParams.get("code") ?? "").trim().toUpperCase()
  if (!/^(?:LL[A-HJ-NP-Z2-9]{6}|LL-[\p{L}\p{N}]{1,20}-[0-9]{6,19}|LLC\p{L}{1,20}[1-9][0-9]{0,18})$/u.test(code)) {
    return new Response("Invalid referral link. Ask your sales rep for a new link.", {
      status: 400, headers,
    })
  }
  if (!supabaseUrl || !anonKey) {
    console.error("referral-redirect configuration is missing")
    return new Response("Referral lookup is unavailable. Please try again later.", {
      status: 503, headers,
    })
  }
  try {
    const response = await fetcher(`${supabaseUrl}/rest/v1/rpc/validate_referral_code`, {
      method: "POST",
      headers: {
        apikey: anonKey,
        Authorization: `Bearer ${anonKey}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ p_code: code }),
    })
    if (!response.ok) {
      throw new Error(`Referral lookup returned HTTP ${response.status}`)
    }
    const result = await response.json()
    if (result?.valid === false) {
      return new Response("This referral code is inactive or unknown. Please contact your sales rep.", {
        status: 404, headers,
      })
    }
    if (result?.valid !== true) throw new Error("Malformed referral lookup response")
    const target = new URL(PLAY_STORE_URL)
    target.searchParams.set("referrer", new URLSearchParams({
      utm_source: "sales_rep", utm_medium: "qr", utm_content: code,
    }).toString())
    return new Response(null, {
      status: 302, headers: { ...headers, Location: target.toString() },
    })
  } catch (error) {
    console.error("referral-redirect lookup failed:", error)
    return new Response("Referral lookup is unavailable. Please try again later.", {
      status: 503, headers,
    })
  }
}
