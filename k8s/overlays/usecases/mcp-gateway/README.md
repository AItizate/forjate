# Use case: `mcp-gateway`

> An MCP server behind agentgateway with JWT auth from a throwaway issuer, per-tool rules and
> NetworkPolicies that leave the gateway as the only way in.

The end-to-end proof of [`apps/networking/agentgateway`](../../../components/apps/networking/agentgateway/README.md).
CI runs it on every change to anything it composes (`validate-usecases.yml`), so the component's
guarantees do not depend on someone repeating them by hand. It is also the shape a tenant copies:
the gateway config and the NetworkPolicies are the parts to keep.

## Run it

```bash
./scripts/ephemeral/ephemeral.sh up mcp-gateway        # its own k3d cluster; ~2 min
./scripts/ephemeral/ephemeral.sh validate mcp-gateway  # re-run verify
./scripts/ephemeral/ephemeral.sh down mcp-gateway      # delete the cluster
```

## What it runs

| Piece | Namespace | What it is |
|---|---|---|
| `agentgateway` | `uc-mcp-gateway` | the component, with [`gateway/config.yaml`](gateway/config.yaml): one route `/mcp`, issuer, audience `https://mcp.example.com/mcp`, client `mcp-client` (claim `azp`), roles `mcp-reader` (tool `echo`) and `mcp-writer` (`echo`, `get-sum`) |
| `issuer` | `uc-mcp-gateway` | [`issuer.mjs`](issuer/issuer.mjs), a throwaway token issuer in plain Node: an RSA key generated in memory at start, its JWKS on `:8080`, a `/mint` endpoint on `:8081` that only the test Jobs reach. **Test only.** |
| `everything` | `mcp-upstream` | the MCP reference server `@modelcontextprotocol/server-everything` 2.4.1 in Streamable HTTP mode, built by the runner from [`everything/`](everything/Dockerfile) (lockfile pinned by integrity, no npm at runtime) |
| `mcp-gateway-seed` | `uc-mcp-gateway` | waits until the issuer serves its JWKS and the gateway answers `401` |
| `mcp-gateway-verify` | `uc-mcp-gateway` | the checks below ([`client.mjs`](client/client.mjs)) |

The gateway waits for the issuer before it starts ([`gateway/wait-for-issuer.yaml`](gateway/wait-for-issuer.yaml)):
it exits when it cannot load the JWKS, and here the issuer starts with it. A tenant's IdP is
already up and needs no such patch.

## What verify proves

Every check runs; verify exits 0 only if all pass.

1. No token: `401` with `resource_metadata` in `WWW-Authenticate`.
2. The protected resource metadata names the issuer as the only authorization server, the explicit
   `resource`, and no `offline_access`.
3. A writer token: `initialize` 200, `tools/list` holds exactly `echo` and `get-sum`, and
   `tools/call echo` reaches the server through the gateway.
4. A reader token: `tools/list` holds `echo` only, and a call to `get-sum` is refused.
5. Rejected with `401`: wrong audience, wrong issuer, expired, signed by a key the issuer never
   published.
6. Rejected with `403` at `initialize`: a client that is not allowed, a user with no role of this
   gateway, a token with no roles claim.
7. The server cannot be reached without the gateway: a direct call from the Jobs' namespace is
   refused by `mcp-upstream`'s NetworkPolicy (the Jobs' own egress allows it, so it is the
   upstream's policy that stops it). Deleting that policy makes this check fail.

Nothing in the logs is secret: the Jobs print status codes, tool names and check results, never a
token. The issuer's key exists only in its pod's memory.

## NetworkPolicies

[`networkpolicies.yaml`](networkpolicies.yaml):

- `mcp-upstream`: ingress only from the gateway pod, egress none.
- `uc-mcp-gateway`: default deny; DNS for every pod; gateway in from the clients on 3000, out to
  the issuer's JWKS and `mcp-upstream:3001`; issuer in from the gateway (JWKS) and the clients.

In a tenant, the clients are the ingress controller's pods, and the IdP is reached over https.

## Not covered here

Exposure through an ingress (and its `Origin` rule), a real IdP login with PKCE, refresh tokens,
the two-tier pattern and the session key are the tenant's (see the component README). The
upstream never receiving the client's token is a property of agentgateway's `mcpAuthentication`
(it strips the credential after validating it); `server-everything` has no tool that would show
request headers, so it is not re-checked here.
