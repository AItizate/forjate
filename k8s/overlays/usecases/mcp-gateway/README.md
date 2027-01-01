# Use case: `mcp-gateway`

> An MCP server behind agentgateway with JWT auth from a throwaway issuer, per-tool rules and
> NetworkPolicies that leave the gateway as the only way in.

The end-to-end proof of [`apps/networking/agentgateway`](../../../components/apps/networking/agentgateway/README.md).
CI runs it on every change to anything it composes (`validate-usecases.yml`), so the component's
guarantees do not depend on someone repeating them by hand. It is also the shape a tenant copies:
the gateway config and the upstream NetworkPolicy are the parts to keep. Never copy `issuer/`,
`probe/`, the Jobs, their RBAC or the `mcp-client` and `seed-to-apiserver` policies: they exist
only to test (the issuer mints any token for anything in its namespace that carries the client
label).

## Run it

```bash
./scripts/ephemeral/ephemeral.sh up mcp-gateway        # its own k3d cluster; ~2 min
./scripts/ephemeral/ephemeral.sh validate mcp-gateway  # re-run verify
./scripts/ephemeral/ephemeral.sh down mcp-gateway      # delete the cluster
```

## What it runs

| Piece | Namespace | What it is |
|---|---|---|
| `agentgateway` | `uc-mcp-gateway` | the component, with [`gateway/config.yaml`](gateway/config.yaml): one route `/mcp` with `csrf`, issuer, audience `https://mcp.example.com/mcp`, client `mcp-client` (claim `azp`), roles `mcp-reader` (tool `echo`) and `mcp-writer` (`echo`, `get-sum`, and the probe's tools). The target `keyed` has its own upstream key, a file from a Secret ([`gateway/upstream-key.yaml`](gateway/upstream-key.yaml)) |
| `issuer` | `uc-mcp-gateway` | [`issuer.mjs`](issuer/issuer.mjs), a throwaway token issuer in plain Node: an RSA key generated in memory at start, its JWKS on `:8080`, a `/mint` endpoint on `:8081` that only the test Jobs reach. **Test only.** |
| `everything` | `mcp-upstream` | the MCP reference server `@modelcontextprotocol/server-everything` 2.4.1 in Streamable HTTP mode, built by the runner from [`everything/`](everything/Dockerfile) (lockfile pinned by integrity, no npm at runtime) |
| `probe` | `mcp-upstream` | [`probe.mjs`](probe/probe.mjs), a test-only MCP server: tool `headers` names the credential and identity headers that reached it, tool `egress` tries DNS, the Kubernetes API and a public address; on `/keyed`, tool `credential` says whether the call carried that upstream's own key. **Test only.** |
| `mcp-gateway-seed` | `uc-mcp-gateway` | waits until the issuer serves its JWKS, creates Secrets `agentgateway-session` and `probe-upstream-key` (the latter also in `mcp-upstream`) with random keys through the Kubernetes API ([`client/rbac.yaml`](client/rbac.yaml), [`probe/rbac.yaml`](probe/rbac.yaml): create Secrets, read only those, list pods), then waits until the gateway answers `401` and its upstreams are up. The pods wait for their Secrets; no key is ever committed |
| `mcp-gateway-verify` | `uc-mcp-gateway` | the checks below ([`client.mjs`](client/client.mjs)) |

The gateway exits when it cannot load the JWKS, and here the issuer starts with it. So the seed Job
creates the session key, without which the gateway does not start, only after the issuer answers and
the gateway's pod has an IP. A tenant's IdP is already up; at worst its gateway restarts once.

## What verify proves

Every check runs; verify exits 0 only if all pass.

1. No token: `401` with `resource_metadata` in `WWW-Authenticate`.
2. The protected resource metadata names the issuer as the only authorization server, the explicit
   `resource`, and no `offline_access`.
3. A writer token: `initialize` 200, `tools/list` holds exactly `echo`, `get-sum` and the probe's
   three tools, and `tools/call echo` reaches the server through the gateway.
4. A reader token: `tools/list` holds `echo` only, and a call to `get-sum` is refused.
5. The upstream never sees the client's `Authorization`, cookies or the `x-forwarded-*`/`x-user`
   headers the client sent (the probe's `headers` tool). With `backendAuth.passthrough` on the
   target this check fails.
6. An upstream with its own key (`backendAuth.key.value.file` on the target) gets exactly that key
   in `Authorization`, and neither the client's token nor its identity headers.
7. The upstream has no egress: DNS, the Kubernetes API and `1.1.1.1:443` are all blocked (the
   probe's `egress` tool). Without `mcp-upstream`'s NetworkPolicy this check fails.
8. A request with a cross-site `Origin` gets `403`, even with a valid token (`csrf`).
9. Rejected with `401`: wrong audience, wrong issuer, expired, signed by a key the issuer never
   published.
10. Rejected with `403` at `initialize`: a client that is not allowed, a user with no role of this
    gateway, a token with no roles claim.
11. The server cannot be reached without the gateway: a direct call from the Jobs' namespace is
    refused by `mcp-upstream`'s NetworkPolicy (the Jobs' own egress allows it, so it is the
    upstream's policy that stops it). Deleting that policy makes this check fail.

Nothing in the logs is secret: the Jobs print status codes, tool names and check results, never a
token or key. The issuer's key exists only in its pod's memory; the session key and
the upstream key only in the Secrets the seed creates.

## NetworkPolicies

[`networkpolicies.yaml`](networkpolicies.yaml):

- `mcp-upstream`: ingress only from the gateway pod, egress none.
- `uc-mcp-gateway`: default deny; DNS for every pod; gateway in from the clients on 3000, out to
  the issuer's JWKS and `mcp-upstream` (3001, 8080); issuer in from the gateway (JWKS) and the
  clients; the seed Job alone out to the API server (private ranges, 6443/443).

In a tenant, the clients are the ingress controller's pods, and the IdP is reached over https.

## Not covered here

Exposure through an ingress (and how `csrf` behaves behind it), a real IdP login with PKCE, refresh
tokens and the two-tier pattern are the tenant's (see the component README).
