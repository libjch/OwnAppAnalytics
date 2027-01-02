// Sign-in with Cognito: authorization code with PKCE. Tokens are never written in the address. This browser stays signed
// in for 30 days (RefreshTokenValidity), until "Sign out": the tokens only read the page. It then remembers the email.
// Without a sign-in address (server/local.sh), the page is on this computer only and asks for nothing.

const config = fetch("config.json").then((response) => response.json());
const here = `${location.origin}/`;
const store = localStorage;

const encode = (bytes) => btoa(String.fromCharCode(...new Uint8Array(bytes))).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
const random = () => encode(crypto.getRandomValues(new Uint8Array(32)));

async function leave(path) {
  const { signIn, client } = await config;
  const verifier = random(), state = random();
  sessionStorage.setItem("pending", JSON.stringify({ verifier, state, hash: location.hash }));
  const challenge = encode(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier)));
  const email = store.getItem("email");
  location.assign(`${signIn}/${path}?${new URLSearchParams({ client_id: client, redirect_uri: here, response_type: "code", scope: "openid", state, code_challenge: challenge, code_challenge_method: "S256", lang: navigator.language.startsWith("fr") ? "fr" : "en", ...(email && { login_hint: email }) })}`);
}

/// Asks for tokens and keeps them. False: refused, a new sign-in is needed. Throws when the server cannot answer.
async function exchange(grant) {
  const { signIn, client } = await config;
  const response = await fetch(`${signIn}/oauth2/token`, { method: "POST", body: new URLSearchParams({ client_id: client, ...grant }) });
  if (response.status === 400) return false;
  if (!response.ok) throw new Error(response.status);
  const { access_token, refresh_token = grant.refresh_token, id_token, expires_in } = await response.json();
  store.setItem("session", JSON.stringify({ token: access_token, until: Date.now() + (expires_in - 60) * 1000, refresh: refresh_token }));
  const email = emailIn(id_token);
  if (email) store.setItem("email", email);
  return true;
}

/// Only to fill in the next sign-in: nothing trusts it.
function emailIn(token) {
  try {
    return JSON.parse(atob(token.split(".")[1].replaceAll("-", "+").replaceAll("_", "/"))).email;
  } catch {
    return null;
  }
}

const session = () => JSON.parse(store.getItem("session") ?? "null");

/// Back from the sign-in page: exchanges the code, once, if it answers our own request.
async function finish() {
  const answer = new URLSearchParams(location.search);
  const pending = JSON.parse(sessionStorage.getItem("pending") ?? "null");
  if (!answer.has("code") && !answer.has("error")) return;
  sessionStorage.removeItem("pending");
  history.replaceState(null, "", `/${pending?.hash ?? ""}`);
  if (!pending || answer.get("state") !== pending.state || !answer.has("code")) return;
  await exchange({ grant_type: "authorization_code", code: answer.get("code"), redirect_uri: here, code_verifier: pending.verifier });
}
const finished = finish().catch(() => {});
let renewing = null;

/// Headers of a request, or null when the page is leaving for the sign-in. `refused`: the server did not take the token.
export async function access(refused = false) {
  if (!(await config).signIn) return {};
  await finished;
  if (refused) store.removeItem("session");
  const current = session();
  if (current && current.until <= Date.now()) {
    // One renewal at a time, whatever the number of requests.
    renewing ??= exchange({ grant_type: "refresh_token", refresh_token: current.refresh }).finally(() => { renewing = null; });
    if (!(await renewing)) store.removeItem("session");
  }
  const valid = session();
  if (valid) return { Authorization: `Bearer ${valid.token}` };
  await leave("oauth2/authorize");
  return null;
}

export const addPasskey = () => leave("passkeys/add");

export async function signOut() {
  const { signIn, client } = await config;
  const refresh = session()?.refresh;
  store.removeItem("session");
  if (refresh) await fetch(`${signIn}/oauth2/revoke`, { method: "POST", body: new URLSearchParams({ client_id: client, token: refresh }) }).catch(() => {});
  location.assign(`${signIn}/logout?${new URLSearchParams({ client_id: client, logout_uri: here })}`);
}
