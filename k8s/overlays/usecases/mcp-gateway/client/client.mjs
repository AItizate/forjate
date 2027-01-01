// The test client of the mcp-gateway use case: `seed` waits for the issuer, creates the session key
// and the keyed upstream's key, and waits until the gateway and its upstreams answer; `verify`
// proves the gateway's claims. Node standard library only. It never prints a token or a key: only status codes, tool names and check results.
import { generateKeyPairSync, randomBytes, sign } from "node:crypto";
import { readFileSync } from "node:fs";

const { GATEWAY, ISSUER, MINT, UPSTREAM, AUDIENCE, RESOURCE } = process.env;
const PROTOCOL = "2025-06-18";
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function post(url, body, headers = {}, timeout = 10000) {
  const res = await fetch(url, {
    method: "POST",
    headers: { "content-type": "application/json", accept: "application/json, text/event-stream", ...headers },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(timeout),
  });
  return { status: res.status, headers: res.headers, text: await res.text() };
}

// A JSON-RPC answer arrives as plain JSON or as an SSE stream of `data:` lines.
function rpcResult(text, id) {
  const messages = text.trim().startsWith("{")
    ? [JSON.parse(text)]
    : text
        .split("\n")
        .filter((line) => line.startsWith("data:"))
        .map((line) => line.slice(5).trim())
        .filter(Boolean)
        .map((line) => JSON.parse(line));
  return messages.find((message) => message.id === id);
}

async function mint(claims) {
  const res = await fetch(MINT, { method: "POST", body: JSON.stringify(claims), signal: AbortSignal.timeout(5000) });
  if (res.status !== 200) throw new Error(`mint answered ${res.status}`);
  return res.text();
}

const good = { aud: AUDIENCE, azp: "mcp-client", sub: "user-a" };

// One MCP session: initialize, then the methods the caller asks for. Returns the HTTP status of
// initialize and a function for later calls (null if initialize did not succeed).
async function session(token, extra = {}) {
  const auth = { ...(token ? { authorization: `Bearer ${token}` } : {}), ...extra };
  const init = await post(
    GATEWAY,
    { jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: PROTOCOL, capabilities: {}, clientInfo: { name: "uc-mcp-gateway", version: "1" } } },
    auth,
  );
  if (init.status !== 200) return { status: init.status, init };
  const headers = { ...auth, "mcp-protocol-version": PROTOCOL };
  const sessionId = init.headers.get("mcp-session-id");
  if (sessionId) headers["mcp-session-id"] = sessionId;
  await post(GATEWAY, { jsonrpc: "2.0", method: "notifications/initialized" }, headers);
  let next = 2;
  const call = async (method, params = {}) => {
    const id = next++;
    const res = await post(GATEWAY, { jsonrpc: "2.0", id, method, params }, headers);
    return { status: res.status, message: res.status === 200 ? rpcResult(res.text, id) : undefined };
  };
  return { status: init.status, init, call };
}

// The text a tool answered, parsed as JSON.
async function toolJson(token, name, extra = {}) {
  const s = await session(token, extra);
  if (!s.call) throw new Error(`initialize answered ${s.status}`);
  const { status, message } = await s.call("tools/call", { name, arguments: {} });
  const text = message?.result?.content?.[0]?.text;
  if (!text) throw new Error(`${name} answered HTTP ${status}: ${JSON.stringify(message ?? null).slice(0, 200)}`);
  return JSON.parse(text);
}

async function toolNames(token) {
  const s = await session(token);
  if (!s.call) return null;
  const { message } = await s.call("tools/list");
  return (message?.result?.tools ?? []).map((tool) => tool.name).sort();
}

// A token signed with a key the issuer never published, under the issuer's own key ID.
async function forgedToken() {
  const jwks = await (await fetch(`${ISSUER}/jwks`)).json();
  const { privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
  const b64 = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
  const now = Math.floor(Date.now() / 1000);
  const input = `${b64({ alg: "RS256", typ: "at+jwt", kid: jwks.keys[0].kid })}.${b64({ iss: ISSUER, iat: now, exp: now + 300, ...good, roles: ["mcp-writer"] })}`;
  return `${input}.${sign("sha256", Buffer.from(input), privateKey).toString("base64url")}`;
}

// Retry fn while the network is not ready yet (see waitForNetwork).
async function waitFor(what, fn) {
  for (let attempt = 1; attempt <= 30; attempt++) {
    try {
      return await fn();
    } catch (err) {
      if (!err.cause?.code && err.name !== "TimeoutError") throw err;
      await sleep(2000);
    }
  }
  throw new Error(`${what} never answered`);
}

// The NetworkPolicy controller admits a new pod a few seconds after it starts; until then its
// connections are refused. Wait for the gateway and the issuer to answer at all.
async function waitForNetwork() {
  for (let attempt = 1; attempt <= 30; attempt++) {
    try {
      await fetch(`${ISSUER}/jwks`, { signal: AbortSignal.timeout(3000) });
      await post(GATEWAY, {}, {}, 3000);
      return;
    } catch {
      await sleep(2000);
    }
  }
  throw new Error("the gateway or the issuer never answered");
}

// A Secret with one value, `key`, created once; returns the value it holds.
async function ensureSecret(ns, name, value) {
  const sa = "/var/run/secrets/kubernetes.io/serviceaccount";
  const api = `https://${process.env.KUBERNETES_SERVICE_HOST}:${process.env.KUBERNETES_SERVICE_PORT}/api/v1/namespaces/${ns}/secrets`;
  const headers = { authorization: `Bearer ${readFileSync(`${sa}/token`, "utf8").trim()}`, "content-type": "application/json" };
  const existing = await fetch(`${api}/${name}`, { headers, signal: AbortSignal.timeout(10000) });
  if (existing.status === 200) {
    console.log(`seed: Secret ${ns}/${name} already exists`);
    return Buffer.from((await existing.json()).data.key, "base64").toString();
  }
  if (existing.status !== 404) throw new Error(`reading Secret ${name} answered ${existing.status}`);
  const created = await fetch(api, {
    method: "POST",
    headers,
    body: JSON.stringify({ apiVersion: "v1", kind: "Secret", metadata: { name }, type: "Opaque", stringData: { key: value } }),
    signal: AbortSignal.timeout(10000),
  });
  if (created.status !== 201) throw new Error(`creating Secret ${name} answered ${created.status}`);
  console.log(`seed: created Secret ${ns}/${name} (random 32-byte key)`);
  return value;
}

// The pod gets its IP once the Secret it mounts exists, and the NetworkPolicy controller admits it a
// few seconds later. Its container still waits for the session key, so it starts with a network.
async function waitForGatewayPod(ns) {
  const token = readFileSync("/var/run/secrets/kubernetes.io/serviceaccount/token", "utf8").trim();
  const api = `https://${process.env.KUBERNETES_SERVICE_HOST}:${process.env.KUBERNETES_SERVICE_PORT}/api/v1/namespaces/${ns}/pods?labelSelector=app.kubernetes.io/name%3Dagentgateway`;
  for (let attempt = 1; attempt <= 90; attempt++) {
    const res = await fetch(api, { headers: { authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(10000) });
    if (res.status !== 200) throw new Error(`listing pods answered ${res.status}`);
    if ((await res.json()).items.some((pod) => pod.status.podIP)) return sleep(10000);
    await sleep(2000);
  }
  throw new Error("the gateway's pod never got an IP");
}

// The keyed upstream's key for both the gateway and the probe, then the gateway's session key.
async function ensureSecrets() {
  const ns = readFileSync("/var/run/secrets/kubernetes.io/serviceaccount/namespace", "utf8").trim();
  const key = await ensureSecret(ns, "probe-upstream-key", randomBytes(32).toString("hex"));
  await ensureSecret("mcp-upstream", "probe-upstream-key", key);
  await waitForGatewayPod(ns);
  await ensureSecret(ns, "agentgateway-session", randomBytes(32).toString("hex"));
}

async function seed() {
  // The gateway exits if it cannot load the JWKS at start, and it does not start without its session
  // key: so that key is created last, once the issuer answers and the gateway's pod has a network.
  await waitFor("the issuer's JWKS", async () => {
    const jwks = await fetch(`${ISSUER}/jwks`, { signal: AbortSignal.timeout(3000) });
    if (jwks.status !== 200) throw new Error(`jwks answered ${jwks.status}`);
  });
  await waitFor("the Kubernetes API", ensureSecrets);
  for (let attempt = 1; attempt <= 60; attempt++) {
    try {
      const gateway = await post(GATEWAY, {}, {}, 3000);
      if (gateway.status === 401) {
        console.log("seed: the gateway answers 401 without a token");
        // The gateway fails closed while any target is down: wait for the upstreams too.
        const { status } = await session(await mint({ ...good, roles: ["mcp-writer"] }));
        if (status === 200) return;
        console.log(`seed: waiting for the upstreams (initialize ${status})`);
      } else {
        console.log(`seed: waiting (gateway ${gateway.status})`);
      }
    } catch (err) {
      console.log(`seed: waiting (${err.cause?.code ?? err.name})`);
    }
    await sleep(5000);
  }
  throw new Error("the gateway never became ready");
}

async function verify() {
  await waitForNetwork();
  const results = [];
  const check = async (name, fn) => {
    try {
      const detail = await fn();
      results.push(true);
      console.log(`PASS ${name}${detail ? ` (${detail})` : ""}`);
    } catch (err) {
      results.push(false);
      console.log(`FAIL ${name}: ${err.message}`);
    }
  };
  const expect = (cond, message) => {
    if (!cond) throw new Error(message);
  };
  const expectStatus = async (claims, want) => {
    const s = await session(await mint(claims));
    expect(s.status === want, `initialize answered ${s.status}, want ${want}`);
    return `${s.status}`;
  };

  await check("no token: 401 with resource_metadata", async () => {
    const res = await post(GATEWAY, { jsonrpc: "2.0", id: 1, method: "initialize", params: {} });
    const challenge = res.headers.get("www-authenticate") ?? "";
    expect(res.status === 401, `status ${res.status}`);
    expect(/resource_metadata=/.test(challenge), "no resource_metadata in WWW-Authenticate");
    return "401";
  });

  await check("protected resource metadata names the issuer and the explicit resource", async () => {
    const url = new URL(GATEWAY);
    const res = await fetch(`${url.origin}/.well-known/oauth-protected-resource${url.pathname}`);
    const prm = await res.json();
    expect(res.status === 200, `status ${res.status}`);
    expect(prm.resource === RESOURCE, `resource ${prm.resource}`);
    expect(JSON.stringify(prm.authorization_servers) === JSON.stringify([ISSUER]), `authorization_servers ${JSON.stringify(prm.authorization_servers)}`);
    expect(!(prm.scopes_supported ?? []).includes("offline_access"), "offline_access listed");
    return `scopes ${JSON.stringify(prm.scopes_supported)}`;
  });

  const writer = await mint({ ...good, roles: ["mcp-writer"] });
  const reader = await mint({ ...good, roles: ["mcp-reader"] });
  let echoName;

  await check("writer: initialize 200 and tools/list holds only its named tools", async () => {
    const names = await toolNames(writer);
    expect(names !== null, "initialize failed");
    const want = ["everything_echo", "everything_get-sum", "keyed_credential", "probe_egress", "probe_headers"];
    expect(JSON.stringify(names) === JSON.stringify(want), `tools ${JSON.stringify(names)}`);
    echoName = "everything_echo";
    return names.join(", ");
  });

  await check("writer: tools/call echo reaches the upstream through the gateway", async () => {
    const s = await session(writer);
    const { message } = await s.call("tools/call", { name: echoName, arguments: { message: "through the gateway" } });
    const text = JSON.stringify(message?.result?.content ?? message?.error ?? null);
    expect(text.includes("through the gateway"), `answer ${text.slice(0, 200)}`);
    return "echoed";
  });

  await check("reader: tools/list holds echo only, and get-sum is refused", async () => {
    const names = await toolNames(reader);
    expect(names !== null, "initialize failed");
    expect(names.length === 1 && names[0] === echoName, `tools ${JSON.stringify(names)}`);
    const s = await session(reader);
    const { status, message } = await s.call("tools/call", { name: echoName.replace(/echo$/, "get-sum"), arguments: { a: 1, b: 2 } });
    expect(status !== 200 || message?.error || message?.result?.isError, `get-sum answered ${JSON.stringify(message?.result ?? null).slice(0, 200)}`);
    return `get-sum: HTTP ${status}${message?.error ? `, ${message.error.message}` : ""}`;
  });

  await check("the upstream never sees the client's token or identity headers", async () => {
    const spoofed = { cookie: "session=client", "x-forwarded-user": "someone-else", "x-forwarded-email": "someone@example.com", "x-forwarded-groups": "admins", "x-user": "someone-else" };
    const { seen } = await toolJson(writer, "probe_headers", spoofed);
    expect(Array.isArray(seen) && seen.length === 0, `upstream saw ${JSON.stringify(seen)}`);
    return "none of authorization, cookie, x-forwarded-*, x-user";
  });

  await check("an upstream with its own key gets that key and never the client's token", async () => {
    const spoofed = { cookie: "session=client", "x-forwarded-user": "someone-else" };
    const { authorization, others } = await toolJson(writer, "keyed_credential", spoofed);
    expect(authorization === "own key" && others.length === 0, `upstream saw authorization: ${authorization}, others ${JSON.stringify(others)}`);
    return "Authorization is the upstream's own key";
  });

  await check("the upstream has no egress (DNS, Kubernetes API, public address)", async () => {
    const reach = await toolJson(writer, "probe_egress");
    const open = Object.entries(reach).filter(([, result]) => result !== "blocked");
    expect(Object.keys(reach).length === 3 && open.length === 0, `reached ${JSON.stringify(reach)}`);
    return JSON.stringify(reach);
  });

  await check("cross-site Origin: 403 even with a valid token", async () => {
    const s = await session(writer, { origin: "https://evil.example" });
    expect(s.status === 403, `initialize answered ${s.status}`);
    return "403";
  });

  await check("wrong audience: 401", () => expectStatus({ ...good, aud: "https://other.example.com/mcp", roles: ["mcp-writer"] }, 401));
  await check("wrong issuer: 401", () => expectStatus({ ...good, iss: "http://other-issuer.example.com", roles: ["mcp-writer"] }, 401));
  await check("expired token: 401", () => expectStatus({ ...good, roles: ["mcp-writer"], iat: 1000000000, exp: 1000000300 }, 401));
  await check("signature from an unpublished key: 401", async () => {
    const s = await session(await forgedToken());
    expect(s.status === 401, `initialize answered ${s.status}`);
    return "401";
  });
  await check("client not allowed: 403 at initialize", () => expectStatus({ ...good, azp: "other-client", roles: ["mcp-writer"] }, 403));
  await check("no role of this gateway: 403 at initialize", () => expectStatus({ ...good, roles: ["some-other-role"] }, 403));
  await check("no roles claim: 403 at initialize", () => expectStatus({ ...good }, 403));

  await check("upstream unreachable without the gateway", async () => {
    try {
      const res = await post(UPSTREAM, { jsonrpc: "2.0", id: 1, method: "initialize", params: {} }, {}, 5000);
      throw new Error(`upstream answered ${res.status} directly`);
    } catch (err) {
      if (err.message.startsWith("upstream answered")) throw err;
      return `refused: ${err.cause?.code ?? err.name}`;
    }
  });

  const passed = results.filter(Boolean).length;
  console.log(`KPI checks_passed=${passed}/${results.length}`);
  if (passed !== results.length) process.exit(1);
}

const command = process.argv[2];
if (command === "seed") await seed();
else if (command === "verify") await verify();
else throw new Error(`usage: client.mjs seed|verify`);
