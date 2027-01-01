# Obscura

[Obscura](https://github.com/h4ckf0r0day/obscura) 0.3.0 (Apache-2.0) is a headless browser in
Rust. This component runs it as an MCP server, so an AI agent in another pod can open pages,
read them and act on them.

## Contract

- **Endpoint:** `http://obscura-service:3000/mcp`, MCP over HTTP (`POST`, JSON replies), plain
  HTTP inside the cluster. No Ingress and no namespace: the overlay sets the namespace. CDP
  (`obscura serve`) is not exposed.
- **Secret:** the overlay supplies `obscura-secret` with the key `OBSCURA_MCP_TOKEN`, 32 bytes or
  more (`openssl rand -hex 32`). Clients send `Authorization: Bearer <token>`. Without the Secret
  the pod does not start.
- **One instance per client.** The process holds a single browser session. Every client with the
  token sees and moves the same tabs, cookies and storage. Deploy one instance per agent, each in
  its own namespace with its own token, and keep `replicas: 1`.
- **Nothing persists.** There is no PVC or profile. Cookies and storage live in memory until the
  container restarts. Closing tabs does not clear them.
- **Memory:** 256Mi requested, 1Gi limit. A page that exhausts it kills the container, which
  restarts with an empty session. There is no liveness probe, so a stuck browser needs a manual
  restart.
- **Pod Security:** meets `restricted`: UID 65532, read-only root, no ServiceAccount token.
  Page JavaScript runs in the same process as the server, with no browser sandbox. For hostile
  sites, add a sandboxed `runtimeClassName` in the overlay.

## Tools

Obscura 0.3.0 declares **no `readOnlyHint`, or any other annotation, on any of its 38 tools**.
MCP's defaults then apply (not read-only, possibly destructive), so a client that trusts hints
asks for confirmation on all of them, reads included. Classify them by name in the client or in
an MCP gateway:

| Effect | Tools (`browser_` prefix) |
|---|---|
| Read the page | `snapshot`, `markdown`, `links`, `interactive_elements`, `detect_forms`, `extract`, `search`, `count`, `get_attribute`, `wait_for`, `wait_for_text`, `tab_list`, `screenshot`, `pdf`, `network_requests`, `console_messages` |
| Navigate: sends requests, changes the shared page | `navigate`, `back`, `forward`, `reload`, `tab_new`, `tab_switch` |
| Act | `click`, `fill`, `fill_form`, `type`, `press_key`, `select_option`, `scroll`, `evaluate`, `wait_for_function` (runs JavaScript), `set_cookie`, `clear_cookies`, `set_storage_state`, `tab_close`, `close` |
| Read session secrets | `get_cookies`, `storage_state` |

The server cannot disable tools. `--slim` only shortens the list: hidden tools still answer. A
read-only agent needs an allowlist outside Obscura. Navigation can also leak data, in the URL.

After a failed navigation the previous page stays loaded, and `markdown` returns it. Check for
`isError`.

## Network

Obscura refuses private, loopback, link-local and CGNAT addresses, also after DNS and redirects.
Its list is fixed: 0.3.0 cannot add ranges, and `OBSCURA_ALLOW_PRIVATE_NETWORK` turns the whole
filter off ([#856](https://github.com/h4ckf0r0day/obscura/issues/856)). **An internal network on
addresses outside those ranges is open to the browser**, nodes included.

The optional `network-policy` component closes that gap. It needs a CNI that enforces
NetworkPolicy.

```yaml
namespace: my-agent
resources:
  - ../../components/apps/search/obscura
components:
  - ../../components/apps/search/obscura/network-policy
patches:
  # One entry per internal range that is not private by RFC. Include the nodes:
  # otherwise the kubelet and the Kubernetes API are reachable.
  - target: {kind: NetworkPolicy, name: obscura}
    patch: |-
      - op: add
        path: /spec/egress/0/to/0/ipBlock/except/-
        value: 203.0.113.0/24
```

- **Ingress:** only pods labelled `obscura-client: "true"` in the same namespace. Patch
  `/spec/ingress/0/from` for anything else.
- **Egress:** cluster DNS (`k8s-app: kube-dns` in `kube-system`) and public IPv4. All IPv6 is
  blocked. Patch `/spec/egress/1` if the cluster uses NodeLocal DNSCache.

## Verified

2027-01-01, amd64, k3d with k3s 1.35.5, namespace enforcing `restricted`, nodes on a non-RFC1918
range:

- Missing and wrong tokens get 401. The official Python (1.30.0) and TypeScript (1.32.3) MCP SDKs
  connect, although the server answers `notifications/initialized` with an error
  ([#2179](https://github.com/h4ckf0r0day/obscura/issues/2179)).
- Static page, JavaScript page, form filled and submitted, screenshot, public HTTPS sites.
  `file://` is refused.
- Internal targets. The first two rows were tried by direct URL, HTTP redirect, `location` change
  and `fetch()`; iframes and images behaved the same by IP. Nodes were tried by direct URL.

  | Target | No policy | Policy | Policy with the extra ranges |
  |---|---|---|---|
  | Pod IP; name resolving to a private IP | blocked | blocked | blocked |
  | Extra-range IP; name resolving to it | **reached** | **reached** | blocked |
  | Own node on a non-RFC1918 IP (kubelet, API) | **reached** | **reached** | blocked |

  With the browser filter turned off, the policy alone still blocked the private and extra ranges.
- Under the policy, a pod without the client label cannot connect.
- Memory (cgroup): 3Mi idle, 140Mi with a long Wikipedia article, 210Mi after GitHub and BBC
  News, 420Mi after 45 more loads, 580Mi with 11 tabs. A screenshot of a 20,000-row page peaked at
  827Mi. Closing every tab released about 85Mi.

## Not verified

arm64, IPv6, DNS rebinding, WebSocket and WebRTC egress, other CNIs, CDP, stealth mode, and runs
longer than a few minutes. Upstream has an open report of memory growth in long-running CDP
servers ([#783](https://github.com/h4ckf0r0day/obscura/issues/783)).
