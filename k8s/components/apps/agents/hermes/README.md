# `hermes`

> [Hermes Agent](https://github.com/NousResearch/hermes-agent) (Nous Research) running in the cluster, talking to a local OpenAI-compatible model server. Every capability beyond chat is opt-in and least-privilege.

**Status: work in progress on `feat/agents/hermes`.** Sections marked _unverified_ were not exercised yet.

## What the base ships

- A `Deployment` (one replica, `Recreate`), a `ServiceAccount`, a PVC for `/opt/data` and a ConfigMap of config fragments.
- **No namespace, no Service, no Role, no token mounted.** The overlay picks the namespace. The health endpoint listens on the loopback only.
- Runs as UID 10000 with a read-only root filesystem, all capabilities dropped and `seccomp: RuntimeDefault`. Verified under Pod Security Admission `restricted` on k3d.
- Image pinned by digest (`nousresearch/hermes-agent` v2026.9.24).
- Safe defaults in `config.d/00-base.yaml`: human approval for dangerous actions (`approvals.mode: manual`, unattended and cron runs denied) and the toolsets that execute code, touch files or reach the web turned off. The agent can talk to the model and nothing else.

Chat with it through `kubectl exec -it deploy/hermes -- hermes`. Without a messaging layer there is no other way in.

## Contract

| What | Name | Notes |
|---|---|---|
| Secret | `hermes-llm`, key `HERMES_MODEL_API_KEY` | The key of the inference server. Give it a key limited to inference. |
| Model | `principal` | A stable alias on the server, so changing the model behind it does not touch Hermes. |
| Endpoint | `http://llama-swap-service:8080/v1` | Same-namespace Service. Patch `model.base_url` with a fragment for another place. |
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

## Opt-in pieces (in this directory)

| Piece | What it adds |
|---|---|
| `network-policy` | No ingress. Egress only to DNS and to pods labelled `app: llama-swap` on 8080. Each capability the overlay enables adds its own NetworkPolicy; policies are additive. |
| `readonly-rbac` | Mounts the ServiceAccount token and binds a namespaced `Role` that can `get/list/watch` pods, logs, services, events, PVCs, workloads and ingresses. No `secrets`, no `pods/exec`, no write verb, no cluster scope. |

## Capabilities (the overlay wires them)

Each is a config fragment plus a Secret and, if needed, an egress NetworkPolicy. Names come from the image and the [docs](https://hermesagent.com/docs/user-guide/security).

| Capability | Secret keys | Fragment, in short |
|---|---|---|
| Messaging (Telegram) | `TELEGRAM_BOT_TOKEN`, `TELEGRAM_ALLOWED_USERS` | Long polling: outbound only, no inbound port. `unauthorized_dm_behavior: ignore`. Without the allowlist everyone is denied. |
| Home Assistant | `HASS_URL`, `HASS_TOKEN` | Enable the `homeassistant` toolset. Of its tools, `ha_call_service` changes things: `approvals.tools: {ha_call_service: ask}`. |
| Kubernetes read | none | The `readonly-rbac` piece. A Kubernetes MCP server in read-only mode, or none. |
| E-mail | `EMAIL_ADDRESS`, `EMAIL_PASSWORD`, `EMAIL_IMAP_HOST`, `EMAIL_SMTP_HOST` (+ ports and security), `EMAIL_ALLOWED_USERS` | Toolset `hermes-email`. See the threat model: do not put it in the same instance as the others. |

MCP servers go under `mcp_servers` in a fragment, with `tools.include` as an allowlist.

## Threat model

An e-mail, a web page or a chat message is text the model reads as if it were an instruction (prompt injection). If the same agent can also act on the house or the cluster, a hostile e-mail has a way to execute. The scanner Hermes ships is heuristic, not semantic. So the design does not rely on the model resisting: it relies on the agent having nothing to act with.

1. **One instance per trust level.** Anything that reads untrusted text (e-mail) runs as its own instance: own Deployment, PVC, ServiceAccount and Secrets, in its own namespace, with no Home Assistant token, no Kubernetes token and no messaging bot. A hostile e-mail can then only produce text. Include this component twice, from two kustomizations with different namespaces, and enable different pieces in each.
2. **Least privilege per capability.** One Secret and one egress policy per capability. The ServiceAccount token is mounted only where `readonly-rbac` is on.
3. **Read-only RBAC.** The ceiling above; widening it is a deliberate overlay decision.
4. **Human confirmation for changes.** `approvals.mode: manual`, `approvals.tools: ask` for every tool that changes something, `unattended_mode: deny`, and a timeout that denies. Restrict `approvals.approvers` to the owner's user ID so the confirmation comes over a channel the e-mail does not control.
5. **Allowlists.** `tools.include` on MCP servers, `TELEGRAM_ALLOWED_USERS`, `EMAIL_ALLOWED_USERS`.
6. **Small blast radius.** No Service, no ingress, no write verbs, and toolsets that run code or reach the web are off.

Limits, stated plainly:

- A Home Assistant long-lived token takes the permissions of its user and cannot be scoped. Use a dedicated non-admin user with only the entities exposed to Assist.
- A standard NetworkPolicy cannot filter by domain. Egress to Telegram is "443 outside private ranges"; a FQDN filter needs Cilium or similar.
- The e-mail instance can still be steered into writing a misleading text to its owner. That is social engineering, not execution. Keep `send_message` and SMTP on `ask`.
- Do not set provider keys other than the local model's: the auxiliary tasks (summaries, vision) default to `provider: auto` and would use any other key they find.

## Verified and not verified

Verified on k3d (v1.35, NetworkPolicy by k3s) with the pinned image:

- Starts under PSA `restricted`, UID 10000, read-only rootfs, `drop: [ALL]`; `/health` answers on the loopback; the probes pass.
- The merged config loads; `hermes tools list` shows the disabled toolsets off.
- With `readonly-rbac`: `get pods` yes; `get secrets`, `delete pods` and `create pods/exec` no.
- With `network-policy`: egress to the internet blocked, egress to the model server open.
- A chat request reaches the model server at `/v1/chat/completions` with the `Bearer` key.

Not verified:

- A real round trip against llama-swap, and a model reload longer than 120 s.
- That `approvals.tools` holds for `ha_call_service` and for MCP tools (`mcp_<server>_<tool>`).
- Telegram, Home Assistant, Kubernetes MCP and e-mail layers, the config keys of their fragments (`unauthorized_dm_behavior` is per platform and global), and `approvals.approvers`.
- That `disabled_toolsets` also strips tools from the platform bundles (`hermes-telegram`, `hermes-email`).

### Why the entrypoint is wrapped in `sh -c`

The image's init (s6-overlay) only starts as PID 1 and wants `/run` owned by its user, which an `emptyDir` is not, so it exits with "`/run` belongs to uid 0". With `sh` as PID 1 the entrypoint takes its documented fallback path: the bootstrap hook, then the gateway directly. There is no s6 supervision: Kubernetes restarts the pod instead.

## Upgrading

Change the digest in `deployment.yaml` (both containers share it through a YAML anchor). The `state.db` file migrates in place; take a snapshot of the PVC first.
