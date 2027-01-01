# `hermes`

> [Hermes Agent](https://github.com/NousResearch/hermes-agent) (Nous Research) running in the cluster, talking to a local OpenAI-compatible model server. Every capability beyond chat is opt-in and least-privilege.

**Status: work in progress on `feat/agents/hermes`.** Sections marked _unverified_ were not exercised yet. Everything below was checked against the image pinned in `deployment.yaml` (v2026.9.24); the project website documents keys this image does not implement, so the image's own code is the reference.

## What the base ships

- A `Deployment` (one replica, `Recreate`), a `ServiceAccount`, a PVC for `/opt/data` and a ConfigMap of config fragments.
- **No namespace, no Service, no Role, no token mounted.** The overlay picks the namespace. The health endpoint listens on the loopback only.
- Runs as UID 10000 with a read-only root filesystem, all capabilities dropped and `seccomp: RuntimeDefault`. Verified under Pod Security Admission `restricted` on k3d.
- Image pinned by digest (`nousresearch/hermes-agent` v2026.9.24).
- Safe defaults in `config.d/00-base.yaml`:
  - The toolsets that execute code, touch files, reach the web or change Home Assistant are off. The agent can talk to the model and keep notes, nothing else.
  - Writes to `MEMORY.md`, `USER.md` and skills wait for a person (see "Human confirmation").
  - Dangerous terminal commands need approval; unattended, cron and single-query runs are denied.
  - A stranger who writes to a messaging bot gets no pairing code and no reply (`unauthorized_dm_behavior: ignore`).
  - No telemetry, no update check, no runtime `pip`/`uv` installs, speech-to-text off.

Chat with it through `kubectl exec -it deploy/hermes -- hermes`. Without a messaging layer there is no other way in.

## Contract

| What | Name | Notes |
|---|---|---|
| Secret | `hermes-llm`, key `HERMES_MODEL_API_KEY` | The key of the inference server. Give it a key limited to inference. |
| Model | `principal` | A stable alias on the server, so changing the model behind it does not touch Hermes. |
| Endpoint | `http://llama-swap-service:8080/v1` | Same-namespace Service. For another namespace see below. |
| Context | `model.context_length: 65536` | Hermes refuses models under 64k tokens. |
| Timeout | `providers.custom.request_timeout_seconds: 300` | A model reload can take over a minute. |

## Using it

```yaml
# overlay/kustomization.yaml
namespace: agents            # your choice
resources:
  - ../../components/apps/agents/hermes
components:                  # opt-in pieces, each a Kustomize Component
  - ../../components/apps/agents/hermes/network-policy
  # - ../../components/apps/agents/hermes/readonly-rbac
secretGenerator:
  - name: hermes-llm
    envs: [secrets/hermes-llm.env]   # HERMES_MODEL_API_KEY=...
```

Hermes reads one `config.yaml`. An init container merges every file of the `hermes-config` ConfigMap, in name order, into it (dicts merged, lists replaced). A layer adds a fragment:

```yaml
configMapGenerator:
  - name: hermes-config
    behavior: merge
    files:
      - config.d/10-telegram.yaml
```

Edits made with `hermes config set` do not survive a restart: git is the source.

### Inference server in another namespace

Two changes in the overlay: the URL, and the egress rule. The rule keeps matching only pods with the inference label, now in the namespace you name, so nothing else of that namespace opens up.

```yaml
# overlay/config.d/10-inference.yaml
model:
  base_url: http://<svc>.<ns>.svc:8080/v1
```

```yaml
# overlay/kustomization.yaml
configMapGenerator:
  - name: hermes-config
    behavior: merge
    files:
      - config.d/10-inference.yaml
patches:
  - target:
      kind: NetworkPolicy
      name: hermes-base
    patch: |-
      - op: add
        path: /spec/egress/1/to/0/namespaceSelector
        value:
          matchLabels:
            kubernetes.io/metadata.name: <ns>
```

The patch addresses the second egress rule (index 1) of `hermes-base`; the first is DNS. If your server's pods do not carry `app: llama-swap`, also replace `/spec/egress/1/to/0/podSelector/matchLabels`. The inference namespace may need its own ingress policy that admits the Hermes namespace; that one is yours.

## Opt-in pieces (in this directory)

| Piece | What it adds |
|---|---|
| `network-policy` | No ingress. Egress only to DNS and to pods labelled `app: llama-swap` on 8080. Each capability the overlay enables adds its own NetworkPolicy; policies are additive. |
| `readonly-rbac` | Mounts the ServiceAccount token and binds a namespaced `Role` that can `get/list/watch` pods, logs, services, events, PVCs, workloads and ingresses. No `secrets`, no `pods/exec`, no write verb, no cluster scope. |

## Human confirmation: what exists and what does not

This is the part to read before enabling anything that acts.

- **Terminal commands.** `approvals.mode: manual` asks before a dangerous command, and `approvals.deny` blocks command globs. The terminal toolset is off by default, so this is a second line.
- **Memory and skills.** `memory.write_approval: true` and `skills.write_approval: true` (both on in the base) keep the agent's writes to `MEMORY.md`, `USER.md` and skills out of effect. In a gateway session the write is staged under `/opt/data/pending/` and a person applies it from the chat with `/memory approve <id>` (or `reject <id>`; `/skills` for skills). Who may run those commands was not verified.
- **Everything else has no confirmation.** `approvals.tools` and `approvals.approvers`, described on the project website, **do not exist in this image**: no code reads them. No other per-tool gate was found either.
  - **Home Assistant:** its `ha_call_service` tool changes the house and nothing asks before it runs. The `homeassistant` toolset is therefore off in the base. If you need Home Assistant, use an MCP server and list only read tools in `tools.include`; do not enable the toolset.
  - **Holographic memory** (if a layer enables it): `fact_store` writes facts with no approval. `write_approval` covers the built-in files only, and `auto_extract` should stay `false`.
- The consequence is the design rule: **what must not happen without a person must not be given to the agent.**

## Capabilities (the overlay wires them)

Each is a config fragment plus a Secret and, if needed, an egress NetworkPolicy. Names come from the image.

| Capability | Secret keys | Fragment, in short |
|---|---|---|
| Messaging (Telegram) | `TELEGRAM_BOT_TOKEN`, `TELEGRAM_ALLOWED_USERS` | Long polling: outbound only, no inbound port. Without the allowlist everyone is denied. To ignore groups set `telegram.allowed_chats` to an ID that matches no chat and leave `guest_mode` off. Set `HERMES_TELEGRAM_DISABLE_FALLBACK_IPS=1`, or the gateway also queries two public DNS-over-HTTPS resolvers and tries fixed Telegram IPs. |
| Home Assistant | a read-only MCP server's own credential | MCP server under `mcp_servers` with `tools.include` limited to read tools. Not the built-in toolset (see above). |
| Kubernetes read | none | The `readonly-rbac` piece. A Kubernetes MCP server in read-only mode, or none. |
| E-mail | `EMAIL_ADDRESS`, `EMAIL_PASSWORD`, `EMAIL_IMAP_HOST`, `EMAIL_SMTP_HOST` (+ ports and security), `EMAIL_ALLOWED_USERS` | Toolset `hermes-email`. See the threat model: do not put it in the same instance as the others. |

## Threat model

An e-mail, a web page or a chat message is text the model reads as if it were an instruction (prompt injection). If the same agent can also act on the house or the cluster, a hostile e-mail has a way to execute. The scanner Hermes ships is heuristic, not semantic. So the design does not rely on the model resisting: it relies on the agent having nothing to act with.

1. **One instance per trust level.** Anything that reads untrusted text (e-mail) runs as its own instance: own Deployment, PVC, ServiceAccount and Secrets, in its own namespace, with no Home Assistant credential, no Kubernetes token and no messaging bot. A hostile e-mail can then only produce text. Include this component twice, from two kustomizations with different namespaces, and enable different pieces in each.
2. **Least privilege per capability.** One Secret and one egress policy per capability. The ServiceAccount token is mounted only where `readonly-rbac` is on.
3. **Read-only RBAC.** The ceiling above; widening it is a deliberate overlay decision.
4. **Nothing that changes the world is handed over.** Confirmation exists only where listed in "Human confirmation". Everywhere else the control is not having the tool: toolsets off, MCP `tools.include` read-only.
5. **Allowlists.** `tools.include` on MCP servers, `TELEGRAM_ALLOWED_USERS`, `EMAIL_ALLOWED_USERS`.
6. **Small blast radius.** No Service, no ingress, no write verbs, toolsets that run code or reach the web are off, no telemetry and no runtime installs.

Limits, stated plainly:

- A standard NetworkPolicy cannot filter by domain. Egress to Telegram is "443 outside private ranges"; a FQDN filter needs Cilium or similar.
- The e-mail instance can still be steered into writing a misleading text to its owner. That is social engineering, not execution.
- Do not set provider keys other than the local model's: the auxiliary tasks (summaries, vision) default to `provider: auto` and would use any other key they find.
- The `tool_search`, `tool_describe` and `tool_call` bridge tools are always present. They cannot run a tool of a disabled toolset (see below).

## Verified and not verified

Verified on k3d (v1.35, NetworkPolicy by k3s) with the pinned image:

- Starts under PSA `restricted`, UID 10000, read-only rootfs, `drop: [ALL]`; `/health` answers on the loopback; the probes pass.
- The merged config loads; the disabled toolsets are off for the Telegram platform too: with the base config the platform has 6 tools (`clarify`, `memory`, `vision_analyze` and the three bridge tools) instead of 24.
- `tool_call` cannot run a tool of a disabled toolset. The bridge rebuilds the session's tool list with the session's toolsets and refuses a name outside it (`model_tools.py`, `_dispatch_bridge_tool`); asked for `terminal`, `read_file`, `web_search` and `execute_code` it returned an error and executed nothing. A direct call to a name outside the session's list is refused by the agent loop before dispatch (`agent/turn_tool_validation.py`). The registry-level `handle_function_call` itself does not check the list, so the guarantee lives in the agent loop.
- With `readonly-rbac`: `get pods` yes; `get secrets`, `delete pods` and `create pods/exec` no.
- With `network-policy`, inference in another namespace through the documented patch and fragment: the chat request reaches the server, with the `Bearer` key, over `.svc` DNS; egress to the internet and to another pod of the inference namespace is blocked.

Not verified:

- A real round trip against llama-swap, and a model reload longer than 120 s.
- Who may run `/memory approve`.
- The Telegram, Home Assistant, Kubernetes MCP and e-mail layers.
- Whether `session_search` and `todo` should appear as tools (they do not, in the base).

### Why the entrypoint is wrapped in `sh -c`

The image's init (s6-overlay) only starts as PID 1 and wants `/run` owned by its user, which an `emptyDir` is not, so it exits with "`/run` belongs to uid 0". With `sh` as PID 1 the entrypoint takes its documented fallback path: the bootstrap hook, then the gateway directly. There is no s6 supervision: Kubernetes restarts the pod instead.

That `sh` forwards `SIGTERM`/`SIGINT` to the gateway with a `trap` and returns its exit code. A PID 1 without a handler ignores `SIGTERM`, so without the trap every pod deletion waited the whole grace period, ended in `SIGKILL` (exit 137) and the next start logged "Previous gateway life ... exited UNCLEANLY". `terminationGracePeriodSeconds: 70` is the budget the image itself computes for its stop path (`max(60, cron drain 30 + reserve 10 + headroom 30)`); an idle gateway stops in a few seconds. The entrypoint is still not PID 1, so the fallback above is unchanged.

## Upgrading

Change the digest in `deployment.yaml` (both containers share it through a YAML anchor). The `state.db` file migrates in place; take a snapshot of the PVC first.
