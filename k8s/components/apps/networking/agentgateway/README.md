# agentgateway (MCP gateway)

[agentgateway](https://github.com/agentgateway/agentgateway) v1.8.1 (Rust, Apache-2.0, Linux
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
| `deployment.yaml` | 1 replica; uid 65532, `runAsNonRoot`, `RuntimeDefault` seccomp, drop ALL, read-only root FS, no ServiceAccount token, no Service links; requests and a memory limit; readiness on `:15021`; image pinned by digest |
| `service.yaml` | ClusterIP, port 3000 only. Admin (`localhost:15000`), stats (`15020`) and readiness (`15021`) stay off the Service |
| `serviceaccount.yaml` | `automountServiceAccountToken: false` |
| `config.yaml` | closed default: **no listener**, so nothing answers on port 3000 until the overlay replaces it. Generated with a hash suffix, so every config change rolls the pod |
| `contract-check.sh` | render-time contract for overlays (below) |

It sets no namespace and ships no NetworkPolicy, Ingress or Secret: those are the overlay's.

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
   | Issuer | `mcpAuthentication.issuer` | https; it becomes the PRM's only authorization server |
   | JWKS | `mcpAuthentication.jwks.url` | the IdP's key set; agentgateway refreshes it every 15 min |
   | Audience | `mcpAuthentication.audiences` | **never empty**: agentgateway turns the audience check off when it is. The value your IdP puts in `aud` for this resource (the resource URL with RFC 8707; some IdPs put a project or client ID there) |
   | Resource | `mcpAuthentication.resourceMetadata.resource` | the explicit public `https://` URL of the route; behind a TLS-terminating ingress the default would be `http://` |
   | Allowed clients | `authorization` and `mcpAuthorization` `require` rules | `jwt.azp` or `jwt.client_id`, depending on the IdP |
   | Roles | allow rules | any claim, e.g. `jwt.roles` or `jwt["<namespaced claim>"]` |
   | Routes and upstreams | `binds[].listeners[].routes[]`, `backends[].mcp.targets[]` | one path per MCP endpoint, plus its PRM path |

   A complete, working example is the use case's
   [`gateway/config.yaml`](../../../../overlays/usecases/mcp-gateway/gateway/config.yaml).

2. **A namespace**, and `namePrefix` when it runs more than one instance.
3. **Exposure** (optional): any ingress, with no middleware that rewrites `401`/`403` into a
   login redirect (MCP clients need the raw `401`) and no compression on the route (it breaks
   SSE). The MCP spec also requires a `403` for a present but invalid `Origin`; agentgateway does
   not check it, so add that rule at the ingress, or record the deviation.
4. **NetworkPolicies** (see below), **the MCP servers**, and the session key: a Secret
   `agentgateway-session` with key `key` encrypts the MCP session IDs. It is optional; without it
   the IDs are not encrypted and agentgateway logs a warning.

### Rules that keep the door closed

`contract-check.sh` enforces these on a rendered overlay. CI runs it over every target that
carries this component's label (`validate-kustomize.yml`); run it by hand with
`kustomize build <overlay> > r.yaml && k8s/components/apps/networking/agentgateway/contract-check.sh r.yaml`.

- `mcpAuthentication` on every route with a backend, `mode: strict`, a non-empty `audiences`, an
  https issuer and JWKS (or an in-cluster `http://*.svc.cluster.local` IdP), no `clientId`,
  `provider` or `resourceMetadata.authorizationServers` (they turn on the authorization-server
  proxy mode), an explicit https `resource`, no `offline_access` in `scopesSupported`.
- `requestHeaderModifier.remove` drops the client identity headers (`x-forwarded-user`, `-email`,
  `-groups` at least), so an upstream that trusts one cannot be fooled.
- An HTTP `authorization` `require` on the allowed client **and** a role: it covers `initialize`
  and `ping`, which the MCP rules do not filter.
- `mcpAuthorization`: a `require` of the exact form `jwt.<claim> in ["a", "b"]` (or `== "a"`), then
  allow rules that each name a role **and** `mcp.tool.target == "<target>"` (better: also the
  tools). A plain-string rule is an **allow**; an empty rule set allows **everything**; a rule
  without a target also grants a same-named tool of every other target. No `||` or `!` in allow
  rules, no deny rules.
- The admin API stays on localhost.

### Two tiers

Servers you are still trying out get their own instance: a second kustomization over this
component with `namePrefix: trial-`, its own config, its own client and role, and its own upstream
namespace. The vetted instance's `require` must not list the trial client. One gateway process for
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
- **Releases.** agentgateway releases often and had 12 advisories in 2026, all fixed by v1.8.0.
  Watch <https://github.com/agentgateway/agentgateway/security/advisories> and bump the digest.
