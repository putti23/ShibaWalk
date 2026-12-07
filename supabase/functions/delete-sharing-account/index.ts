import { createClient } from "jsr:@supabase/supabase-js@2";
import { createRemoteJWKSet, importPKCS8, jwtVerify, SignJWT } from "npm:jose@6";

const appleKeys = createRemoteJWKSet(new URL("https://appleid.apple.com/auth/keys"));
const json = (status: number, error: string) => Response.json({ error }, { status });

Deno.serve(async (request: Request) => {
  if (request.method !== "POST") return json(405, "Method not allowed");
  const bearer = request.headers.get("Authorization");
  if (!bearer?.startsWith("Bearer ")) return json(401, "Authentication required");

  try {
    const url = Deno.env.get("SUPABASE_URL")!;
    const secret = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const appleClientId = Deno.env.get("APPLE_CLIENT_ID")!;
    const admin = createClient(url, secret, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: { user }, error } = await admin.auth.getUser(bearer.slice(7));
    if (error || !user) return json(401, "Authentication required");
    const apple = user.identities?.find((identity) => identity.provider === "apple");
    if (!apple) return json(403, "Apple identity required");

    const { code, identity_token: identityToken, nonce } = await request.json();
    if (typeof code !== "string" || code.length > 1500 ||
        typeof identityToken !== "string" || identityToken.length > 6000 ||
        typeof nonce !== "string" || !/^[0-9a-f]{64}$/.test(nonce)) {
      return json(400, "Fresh Apple authorization required");
    }
    const appleClaims = { issuer: "https://appleid.apple.com", audience: appleClientId, maxTokenAge: "5m" };
    const { payload } = await jwtVerify(identityToken, appleKeys, appleClaims);
    const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(nonce));
    const expectedNonce = [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
    if (payload.sub !== apple.id || payload.nonce !== expectedNonce) {
      return json(403, "Apple identity does not match");
    }

    const signingKey = await importPKCS8(Deno.env.get("APPLE_SIGNING_KEY")!.replaceAll("\\n", "\n"), "ES256");
    const clientSecret = await new SignJWT({})
      .setProtectedHeader({ alg: "ES256", kid: Deno.env.get("APPLE_KEY_ID")! })
      .setIssuer(Deno.env.get("APPLE_TEAM_ID")!)
      .setAudience("https://appleid.apple.com")
      .setSubject(appleClientId).setIssuedAt().setExpirationTime("5m").sign(signingKey);
    const callApple = (action: string, values: Record<string, string>) =>
      fetch("https://appleid.apple.com/auth/" + action, {
        method: "POST",
        body: new URLSearchParams({ client_id: appleClientId, client_secret: clientSecret, ...values }),
        signal: AbortSignal.timeout(10_000),
      });
    const exchange = await callApple("token", { grant_type: "authorization_code", code });
    if (!exchange.ok) return json(400, "Apple authorization expired");
    const tokens = await exchange.json();
    const exchanged = await jwtVerify(tokens.id_token, appleKeys, appleClaims);
    if (exchanged.payload.sub !== payload.sub) return json(403, "Apple identity does not match");
    const token = tokens.refresh_token ?? tokens.access_token;
    if (typeof token !== "string") return json(502, "Apple authorization unavailable");
    const revocation = await callApple("revoke", { token, token_type_hint: tokens.refresh_token ? "refresh_token" : "access_token" });
    if (!revocation.ok) return json(502, "Apple revocation unavailable");

    const result = await admin.auth.admin.deleteUser(user.id);
    return result.error ? json(502, "Account deletion unavailable") : new Response(null, { status: 204 });
  } catch {
    return json(400, "Account deletion could not be completed");
  }
});
