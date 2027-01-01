# agentgateway (MCP gateway)

[agentgateway](https://github.com/agentgateway/agentgateway) v1.9.0 (Rust, Apache-2.0, Linux
Foundation Agentic AI Foundation) in standalone mode: one Deployment and one flat YAML config, no
controller and no Gateway API CRDs. It puts MCP servers behind OAuth as a **resource server**:

- validates the JWT access tokens of any OIDC issuer (signature from its JWKS, `iss`, `aud`, `exp`);
- answers a request without a valid token with `401` and `WWW-Authenticate: Bearer resource_metadata=...`,
  and serves the protected resource metadata (RFC 9728), so MCP clients can start the login;
- authorizes every request and every tool with CEL rules over the token's claims, and leaves the
  tools a caller may not use out of `tools/list`;
- strips the client's token before it calls the upstream (no token passthrough).

The identity provider mints the tokens. The gateway never acts as an authorization server.

## What the component ships

| File | Content |
|---|---|
| `deployment.yaml` | 1 replica; uid 65532, `runAsNonRoot`, `RuntimeDefault` seccomp, drop ALL, read-only root FS, no ServiceAccount token, no Service links; requests and a memory limit; readiness on `:15021`; image pinned by digest; `SESSION_KEY` from Secret `agentgateway-session` (required) |
| `service.yaml` | ClusterIP, port 3000 only. Admin (`localhost:15000`), stats (`15020`) and readiness (`15021`) stay off the Service; stats and readiness still answer on the pod IP unless the namespace's NetworkPolicy denies them |
| `serviceaccount.yaml` | `automountServiceAccountToken: false` |
| `config.yaml` | closed default: **no listener**, so nothing answers on port 3000 until the overlay replaces it. Generated with a hash suffix, so every config change rolls the pod |

It sets no namespace and ships no NetworkPolicy, Ingress or Secret: those are the overlay's. The
pod does not start until the overlay supplies the session-key Secret.

## What the overlay adds

1. **Its config**, replacing the closed one:

   ```yaml
   configMapGenerator:
     - name: agentgateway-config
       behavior: replace
       files:
         - config.yaml
   ```

   The inputs it carries:

   | Input | Where in `config.yaml` | Notes |
   |---|---|---|
   | Issuer | `mcpAuthentication.issuer` | https; it becomes the PRM's only authorization server. An in-cluster `http://*.svc.cluster.local` IdP works too, but plaintext JWKS can be spoofed by anything on the pod network path: prefer https there too |
   | JWKS | `mcpAuthentication.jwks.url` | the IdP's key set; agentgateway refreshes it every 15 min |
   | Audience | `mcpAuthentication.audiences` | **never empty**: agentgateway turns the audience check off when it is. The value your IdP puts in `aud` for this resource (the resource URL with RFC 8707; some IdPs put a project or client ID there) |
   | Resource | `mcpAuthentication.resourceMetadata.resource` | the explicit public `https://` URL of the route; behind a TLS-terminating ingress the default would be `http://` |
   | Allowed clients | `authorization` and `mcpAuthorization` `require` rules | `jwt.azp` or `jwt.client_id`, depending on the IdP |
   | Roles | allow rules | any claim, e.g. `jwt.roles` or `jwt["<namespaced claim>"]` |
   | Routes and upstreams | `binds[].listeners[].routes[]`, `backends[].mcp.targets[]` | one path per MCP endpoint, plus its PRM path |

   A complete, working example is the use case's
   [`gateway/config.yaml`](../../../../overlays/usecases/mcp-gateway/gateway/config.yaml).

2. **A namespace**, and a `namePrefix` plus an `instance` label when it runs more than one
   instance (see Two tiers).
3. **Exposure** (optional): any ingress, with no middleware that rewrites `401`/`403` into a
   login redirect (MCP clients need the raw `401`) and no compression on the route (it breaks
   SSE). The MCP spec requires a `403` for a present but invalid `Origin`: that is the route's
   `csrf` policy, which rejects a state-changing request whose `Origin` or `Sec-Fetch-Site` is
   cross-site. Clients that send no `Origin` (CLIs, server-side connectors) pass; list browser
   origins you trust in `csrf.additionalOrigins`, and test it behind your ingress (a same-host
   `Origin` is not guaranteed to match after TLS termination). The `Origin` header is still
   passed on, and some MCP servers refuse the ones they do not know: with `additionalOrigins`, add
   `origin` to `requestHeaderModifier.remove` (`csrf` has already checked it by then).
4. **The session key**: Secret `agentgateway-session`, key `key`, 64 hex characters
   (`openssl rand -hex 32`), from the tenant's secret strategy. It encrypts the MCP session IDs;
   without it they would show the upstream's session IDs and pod addresses. Since v1.9.0 a session
   also belongs to the user who opened it: for any other user it does not exist.
5. **NetworkPolicies** (see below) and **the MCP servers**.

### Rules an overlay must follow

agentgateway accepts configs that leave a server open, and nothing here checks yours: review these.

- **Every route has `mcpAuthentication`** with `mode: strict`, a non-empty `audiences`, an https issuer
  and JWKS, and no `clientId` or `provider` (they turn the gateway into an authorization server).
- **Every route has an `authorization` rule** that requires an allowed client **and** a role. The MCP
  rules alone do not cover `initialize` and `ping`.
- **`mcpAuthorization` has a client `require` and narrow `allow` rules**: a role, `mcp.tool.target == "..."`
  and the tool names, joined only with `&&`. An empty rule set allows everything, and a plain-string rule
  is an allow.
- **Every route has `csrf`** (`{}` at least), and `requestHeaderModifier.remove` drops the identity headers
  (`x-forwarded-user`, `x-forwarded-email`, `x-forwarded-groups`).
- **The client's token stops here**: no `backendAuth.passthrough`, `jwtAuth` or `transformations`.
- **No secret in `config.yaml`**: an upstream's key is a file from a Secret (next section), and the session
  key comes from `SESSION_KEY`.
- **No `$` in `config.yaml`**, not even in a comment: agentgateway expands `$VAR` before it parses the file.
- **The admin API stays on localhost**, and certificates are verified (no `backendTLS.insecure`).

### Upstreams with their own key

Mount the key from a Secret and name the file on the target that needs it:

```yaml
targets:
  - name: browser
    mcp:
      host: http://browser.mcp-upstream.svc.cluster.local:3000/mcp
    policies:
      backendAuth:
        key:
          value:
            file: /secrets/browser/token
```

The gateway sends `Authorization: Bearer <file content>` (white space at both ends is trimmed)
after it has stripped the client's token. The agent never holds the key. Keep it on the target: on
the route or the backend, every target would receive it. `key.location.header` changes the header
name and prefix. Patch the Deployment to add the `secret` volume and its mount, not `optional`.

### Sessions and slow upstreams

- `backends[].mcp.statefulMode` is `stateful` by default: one MCP session per client, closed after
  30 minutes idle (`config.mcp.sessionTtl`). `stateless` opens an upstream session for every
  request and refuses `GET` and `DELETE`, so there is no server-to-client stream. Keep the default
  for a server that holds state per session. Neither mode isolates clients inside an upstream that
  shares one state between sessions (a single browser, for example): give each client its own
  instance.
- **An upstream has 10 seconds to start answering by default** (v1.9.0; not in its schema docs).
  After that the client gets an HTTP 500, `failed to send message`, and the gateway logs
  `upstream call timeout`. For slow tools set `policies.timeout.backendRequestTimeout` on the
  route: above the upstream's own limit, so the client gets the upstream's error, and below the
  ingress's. `requestTimeout` can only shorten the call (HTTP 504), never extend it. Both stop
  counting at the response headers, so they do not cut an open stream; `responseIdleTimeout`
  bounds a stream that goes quiet.
- `failureMode` is `failClosed` by default: one target that is down makes `initialize` fail for the
  whole route. Put servers that must not take each other down on separate routes.

### Two tiers

Servers you are still trying out get their own instance: a second kustomization over this
component with its own config, client, role and upstream namespace. `namePrefix` alone is not
enough: it renames objects but not labels, so two instances in one namespace would select each
other's pods. Give each tier its own namespace, or label it with selectors included:

```yaml
namePrefix: trial-
labels:
  - pairs:
      app.kubernetes.io/instance: trial
    includeSelectors: true
```

and make each upstream namespace's NetworkPolicy select that `instance` label too, so the trial
gateway cannot reach vetted servers. The vetted instance's `require` must not list the trial
client. One gateway process for
both tiers would share state, memory and connections, and a hostile server can steer the model
inside the client anyway: load trial servers only in a client profile with no write tools.

### NetworkPolicies (the overlay's)

Most MCP servers take no inbound credential, so the gateway must be the only way in:

- Upstream namespace: ingress only from the gateway pod (`app.kubernetes.io/name: agentgateway`,
  plus `app.kubernetes.io/instance` with two tiers), never from the ingress controller's namespace;
  egress none, or DNS plus public 443 for a server that calls a SaaS API (an MCP server can be
  steered into fetching URLs). Never the cluster or private ranges.
- Gateway namespace: default deny; ingress on port 3000 from the ingress controller (and 15020 from
  monitoring); egress to DNS, the IdP's JWKS and its own upstream namespace.
- The upstream policy trusts a pod label in the gateway namespace: whoever can create pods there,
  or port-forward or proxy into the upstream namespace, can bypass the gateway. Restrict who may
  deploy into those namespaces.

The use case [`mcp-gateway`](../../../../overlays/usecases/mcp-gateway/README.md) ships this set
and proves it on k3d.

## Known gaps

- **No maximum token lifetime check.** Keep access tokens short (minutes) in the IdP.
- **Key rotation.** The JWKS is refreshed every 15 minutes and not fetched on an unknown key ID:
  publish a new signing key at least 15 minutes before it signs.
- **Fails closed at start.** If the JWKS cannot be loaded, the process exits and the pod restarts
  until the IdP answers.
- **Spec deviations.** A call to a denied tool is refused as if the tool did not exist (an HTTP
  400 in the use case), not with an HTTP 403;
  `initialize` may include the instructions of targets the caller cannot use
  ([agentgateway#3708](https://github.com/agentgateway/agentgateway/issues/3708)).
- **One replica.** A rollout drops open SSE streams; clients reconnect. Raise replicas (with a
  session key) if that matters.
- **Releases.** agentgateway releases often and published 18 advisories in 2026, six of them fixed
  only in v1.9.0 (2026-12-30). None lists v1.9.0 as affected (checked 2027-01-01).
  Watch <https://github.com/agentgateway/agentgateway/security/advisories> and bump the digest.
