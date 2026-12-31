// Sign-in with Cognito: authorization code with PKCE. The token stays in this tab and is never written in the address.
// Without a sign-in address (server/local.sh), the page is on this computer only and asks for nothing.

const config = fetch("config.json").then((response) => response.json());
const here = `${location.origin}/`;
const store = sessionStorage;

const encode = (bytes) => btoa(String.fromCharCode(...new Uint8Array(bytes))).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
const random = () => encode(crypto.getRandomValues(new Uint8Array(32)));

async function leave(path) {
  const { signIn, client } = await config;
  const verifier = random(), state = random();
  store.setItem("pending", JSON.stringify({ verifier, state, hash: location.hash }));
  const challenge = encode(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier)));
  location.assign(`${signIn}/${path}?${new URLSearchParams({ client_id: client, redirect_uri: here, response_type: "code", scope: "openid", state, code_challenge: challenge, code_challenge_method: "S256" })}`);
}

/// Back from the sign-in page: exchanges the code, once, if it answers our own request.
async function finish() {
  const answer = new URLSearchParams(location.search);
  const pending = JSON.parse(store.getItem("pending") ?? "null");
  if (!answer.has("code") && !answer.has("error")) return;
  store.removeItem("pending");
  history.replaceState(null, "", `/${pending?.hash ?? ""}`);
  if (!pending || answer.get("state") !== pending.state || !answer.has("code")) return;
  const { signIn, client } = await config;
  const response = await fetch(`${signIn}/oauth2/token`, { method: "POST", body: new URLSearchParams({ grant_type: "authorization_code", client_id: client, code: answer.get("code"), redirect_uri: here, code_verifier: pending.verifier }) });
  if (!response.ok) return;
  const { access_token, expires_in } = await response.json();
  store.setItem("access", JSON.stringify({ token: access_token, until: Date.now() + (expires_in - 60) * 1000 }));
}
const finished = finish();

/// Headers of a request, or null when the page is leaving for the sign-in. `refused`: the server did not take the token.
export async function access(refused = false) {
  if (!(await config).signIn) return {};
  await finished;
  if (refused) store.removeItem("access");
  const current = JSON.parse(store.getItem("access") ?? "null");
  if (current && current.until > Date.now()) return { Authorization: `Bearer ${current.token}` };
  await leave("oauth2/authorize");
  return null;
}

export const addPasskey = () => leave("passkeys/add");

export async function signOut() {
  const { signIn, client } = await config;
  store.clear();
  location.assign(`${signIn}/logout?${new URLSearchParams({ client_id: client, logout_uri: here })}`);
}
