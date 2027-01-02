# `hermes`

> [Hermes Agent](https://github.com/NousResearch/hermes-agent) (Nous Research) running in the cluster, talking to a local OpenAI-compatible model server. Every capability beyond chat is opt-in and least-privilege.

**Status:** in use behind Telegram for light tasks. What was exercised and what was not is listed in "Verified and not verified". Everything below was checked against the image pinned in `deployment.yaml` (v1.1.2); the project website documents keys an image may not implement, so the image's own code is the reference. Line numbers in the sections below are from the previous pin (v2026.9.24); the behaviour they describe was re-tested on v1.1.2 where the text says so.

## What the base ships

- A `Deployment` (one replica, `Recreate`), a `ServiceAccount`, a PVC for `/opt/data` and a ConfigMap of config fragments.
- **No namespace, no Service, no Role, no token mounted.** The overlay picks the namespace. The health endpoint listens on the loopback only.
- Runs as UID 10000 with a read-only root filesystem, all capabilities dropped and `seccomp: RuntimeDefault`. Verified under Pod Security Admission `restricted` on k3d.
- Image pinned by digest (`nousresearch/hermes-agent` v1.1.2).
- Safe defaults in `config.d/00-base.yaml`:
  - The toolsets that execute code, touch files, reach the web or change Home Assistant are off. The agent can talk to the model and keep notes, nothing else.
  - Writes to `MEMORY.md`, `USER.md` and skills wait for a person (see "Human confirmation").
  - Dangerous terminal commands need approval; unattended, cron and single-query runs are denied.
  - A stranger who writes to a messaging bot gets no pairing code and no reply (`unauthorized_dm_behavior: ignore`).
  - No telemetry, no update check, no runtime `pip`/`uv` installs, speech-to-text off.

Chat with it through `kubectl exec -it deploy/hermes -- hermes`. Without a messaging layer there is no other way in.

**The root of the volume must belong to UID 10000 for that command.** The CLI of v1.1.2 refuses to connect to the gateway otherwise (`unsafe_control_path (/opt/data is owned by uid 0 ...)`). Provisioners that hand out a host directory (local-path, for one) leave it as `root`, mode 0777, and `fsGroup` does not change that. The gateway itself and the messaging layers work either way. To use the CLI, run `chown 10000:10000` and `chmod 700` on the volume's directory once, as root, from the node; no restart is needed.

## Contract

| What | Name | Notes |
|---|---|---|
| Secret | `hermes-llm`, key `HERMES_MODEL_API_KEY` | The key of the inference server. Give it a key limited to inference. |
| Model | `model-name` (placeholder) | The model name your server answers to. A stable alias on the server means changing the model behind it does not touch Hermes. |
| Endpoint | `http://inference:8000/v1` (placeholder) | Any OpenAI-compatible server. `provider: custom` is the only provider that honours another `base_url` (`openai` calls api.openai.com whatever you set). |
| Context | `model.context_length: 65536` | Hermes refuses models under 64k tokens. |
| Reasoning | `agent.reasoning_effort` (not set here) | The default of Hermes is `medium`. Some chat templates refuse it with a 400; set a level your model accepts. |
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

### Point it at your inference server

The component ships placeholders for the model name, the URL and the egress peer. An overlay replaces all three: a config fragment and, with `network-policy`, a patch of the inference rule.

```yaml
# overlay/config.d/10-inference.yaml
model:
  default: <model name>
  base_url: http://<svc>.<ns>.svc:<port>/v1   # or just http://<svc>:<port>/v1 in the same namespace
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
      - op: replace
        path: /spec/egress/1
        value:
          to:
            - namespaceSelector:          # drop this entry for the same namespace
                matchLabels:
                  kubernetes.io/metadata.name: <ns>
              podSelector:
                matchLabels:
                  <your server's pod label>
          ports:
            - port: <port>
              protocol: TCP
```

The patch addresses the second egress rule (index 1) of `hermes-base`; the first is DNS. The rule matches only the pods you label, so nothing else of that namespace opens up. The inference namespace may need its own ingress policy that admits the Hermes namespace; that one is yours.

## Opt-in pieces (in this directory)

| Piece | What it adds |
|---|---|
| `network-policy` | No ingress. Egress only to DNS and to the inference peer (placeholder: pods labelled `app: inference` on 8000; the overlay replaces it). Each capability the overlay enables adds its own NetworkPolicy; policies are additive. |
| `readonly-rbac` | Mounts the ServiceAccount token and binds a namespaced `Role` that can `get/list/watch` pods, logs, services, events, PVCs, workloads and ingresses. No `secrets`, no `pods/exec`, no write verb, no cluster scope. |

## Human confirmation: what exists and what does not

This is the part to read before enabling anything that acts.

- **Terminal commands.** `approvals.mode: manual` asks before a dangerous command, and `approvals.deny` blocks command globs. The terminal toolset is off by default, so this is a second line.
- **Memory and skills.** `memory.write_approval: true` and `skills.write_approval: true` (both on in the base) keep the agent's writes to `MEMORY.md`, `USER.md` and skills out of effect. In a gateway session the write is staged under `/opt/data/pending/` and a person applies it from the chat with `/memory approve <id>` (or `reject <id>`; `/skills` for skills). Who may run those commands was not verified.
- **MCP tools.** `mcp_servers.<name>.trust: untrusted` asks a person before running any tool of that server (`tools/mcp_tool_handlers.py`, `_trust_gate_check`). It fails closed: if the approval system is unavailable the call is blocked. It does **not** apply to a tool the server itself declares with `readOnlyHint: true`, and a tool with no hint is treated as write-capable, so the gate is only as honest as the server's annotations. The prompt shows the tool name only, not its arguments, so a person approves "run `x`", not "run `x` with these values". Where the prompt appears for a gateway session (Telegram) was not verified.
- **Everything else has no confirmation.** `approvals.tools` (allow, ask or deny per tool, from v1.1.0 on) exists in this image but is **not used by the base** and its effect was not exercised here; `approvals.approvers` does not exist. Until a layer configures rules, no other per-tool gate exists.
  - **Home Assistant:** since v1.0 it is no longer in the image: it is a catalog plugin (`homeassistant`, with `ha_call_service`) that Hermes installs from GitHub at runtime, which the read-only root filesystem, `allow_lazy_installs: false` and the network policy all refuse. Keep it that way. The `homeassistant` toolset stays in the disabled list of the base for older images. If you need Home Assistant, use an MCP server with `trust: untrusted` and only read tools in `tools.include`; do not enable the toolset.
  - **Holographic memory** (if a layer enables it): `fact_store` writes facts with no approval. `write_approval` covers the built-in files only, and `auto_extract` should stay `false`.
- The consequence is the design rule: **what must not happen without a person must not be given to the agent.**

## Capabilities (the overlay wires them)

Each is a config fragment plus a Secret and, if needed, an egress NetworkPolicy. Names come from the image.

| Capability | Secret keys | Fragment, in short |
|---|---|---|
| Messaging (Telegram) | `TELEGRAM_BOT_TOKEN`, `TELEGRAM_ALLOWED_USERS` | Long polling: outbound only, no inbound port. Without the allowlist everyone is denied. To ignore groups set `telegram.allowed_chats` to an ID that matches no chat and leave `guest_mode` off. Set `HERMES_TELEGRAM_DISABLE_FALLBACK_IPS=1`, or the gateway also queries two public DNS-over-HTTPS resolvers and tries fixed Telegram IPs. |
| Home Assistant | a read-only MCP server's own credential | MCP server under `mcp_servers` with `tools.include` limited to read tools. Not the built-in toolset (see above). |
| Speech | the key of the speech server, if it has one | Speech to text: `stt.enabled: true`, `stt.provider: openai` and `stt.openai.base_url` plus `model`. Text to speech: the same keys under `tts`, and `agent.disabled_toolsets` repeated without `tts` (a fragment replaces the whole list). `openai` here is the client for any compatible server and honours `base_url`. Always set `tts.provider`: the default, `edge`, is a cloud service. |
| MCP servers | a token, or `auth: oauth` with a device login by a person | `mcp_servers.<name>` with `tools.include`. With few tools set `tools.tool_search.enabled: "off"`: by default the model sees optional tools by name and description only, without their parameters, and a local model guessed the arguments. |
| Several models | none | `providers.<name>` with `base_url`, `api_key`, `discover_models: false` and a `models` map (`context_length` for each), and `model.provider: <name>`. `/model` then lists those models. The choice belongs to one chat and survives a restart; `/model reset` goes back to the default. A name typed by hand is not limited to the list. Repeat `request_timeout_seconds` there: it is set per provider. |
| Kubernetes read | none | The `readonly-rbac` piece. A Kubernetes MCP server in read-only mode, or none. |
| E-mail | `EMAIL_ADDRESS`, `EMAIL_PASSWORD`, `EMAIL_IMAP_HOST`, `EMAIL_SMTP_HOST` (+ ports and security), `EMAIL_ALLOWED_USERS` | Toolset `hermes-email`. See the threat model: do not put it in the same instance as the others. |

## Threat model

An e-mail, a web page or a chat message is text the model reads as if it were an instruction (prompt injection). If the same agent can also act on the house or the cluster, a hostile e-mail has a way to execute. The scanner Hermes ships is heuristic, not semantic. So the design does not rely on the model resisting: it relies on the agent having nothing to act with.

1. **One instance per trust level.** Anything that reads untrusted text (e-mail) runs as its own instance: own Deployment, PVC, ServiceAccount and Secrets, in its own namespace, with no Home Assistant credential, no Kubernetes token and no messaging bot. A hostile e-mail can then only produce text. Include this component twice, from two kustomizations with different namespaces, and enable different pieces in each.
2. **Least privilege per capability.** One Secret and one egress policy per capability. The ServiceAccount token is mounted only where `readonly-rbac` is on.
3. **Read-only RBAC.** The ceiling above; widening it is a deliberate overlay decision.
4. **Nothing that changes the world is handed over.** Confirmation exists only where listed in "Human confirmation". Everywhere else the control is not having the tool: toolsets off, MCP `tools.include` read-only (and `trust: untrusted` as a second line).
5. **Allowlists.** `tools.include` on MCP servers, `TELEGRAM_ALLOWED_USERS`, `EMAIL_ALLOWED_USERS`.
6. **Small blast radius.** No Service, no ingress, no write verbs, toolsets that run code or reach the web are off, no telemetry and no runtime installs.

Limits, stated plainly:

- A standard NetworkPolicy cannot filter by domain. Egress to Telegram is "443 outside private ranges"; a FQDN filter needs Cilium or similar.
- The e-mail instance can still be steered into writing a misleading text to its owner. That is social engineering, not execution.
- Do not set provider keys other than the local model's: the auxiliary tasks (summaries, vision) default to `provider: auto` and would use any other key they find.
- **Accepted risk, left open:** remote images and link previews leave through Telegram, not through the pod. See the next section.
- The `tool_search`, `tool_describe` and `tool_call` bridge tools are present unless `tools.tool_search.enabled` is `"off"`. They cannot run a tool of a disabled toolset (see below).

## Accepted risk: remote images and link previews

Status: **open, documented, not mitigated by this component.** Decided on purpose; it is recorded here so an adopter can choose otherwise.

**What happens.** When the Telegram layer is on and the model's answer contains a remote image (`![alt](https://host/x.png?d=...)`, `<img src=...>`, or a `.gif`), the gateway hands that URL to Telegram: `sendMediaGroup` for images and `sendAnimation` for GIFs (`plugins/platforms/telegram/adapter.py:5273`, `:5285` in v2026.9.24; `send_photo` is only the single-image fallback, `:5423`). A URL or link in the text is sent in a `sendMessage` without `link_preview_options`, so Telegram builds a preview. In both cases **Telegram's servers** fetch the URL. The pod never opens that connection, so the `network-policy` piece does not see it and cannot block it. The SSRF filter (`is_safe_url`) only guards the single-image path (`:5416`) and lets public URLs through anyway.

**When it matters.** Only when both hold in the same instance: the agent reads content an attacker can write (web, e-mail, a shared chat) **and** it holds private data in its context or memory. Injected text then tells the model to put the data in the query string of an image URL, and the fetch delivers it to the attacker's host. An instance that reads only trusted input, or holds nothing private, has nothing to leak this way. This is the reason for "one instance per trust level" in the threat model.

**Mitigations available, none applied by default:**

- `telegram.disable_link_previews: true` (`adapter.py:561`, `:1340`). Closes the previews only: the `sendMessage` then carries `link_preview_options={"is_disabled": true}`. The link stays in the text and a click still follows it. It does not touch images.
- A plugin on the `transform_llm_output` hook (`hermes_cli/plugins.py:111`; applied to the final answer before the gateway extracts images, `agent/turn_finalizer.py:451-481`) that removes remote image syntax. It needs `plugins.enabled` to list it and its files under `$HERMES_HOME/plugins/<name>/` (for example from a ConfigMap). This component does not ship one.
- Not having both halves in one instance: no web or mail reading on the instance that holds the personal memory.

**What was tested, and what was not.** Against a fake local Telegram Bot API (through `telegram.extra.base_url`) and a fake model, on the previous pin (v2026.9.24) and again on v1.1.2 for the `.png`, `.gif` and text-link case (same `sendMediaGroup`, `sendAnimation` and `sendMessage`): an answer with `.png`, `.gif` and text links produced `sendMediaGroup`, `sendAnimation` and a `sendMessage` without `link_preview_options` carrying the URLs; with `disable_link_previews: true` the `sendMessage` carried the disabling option and the images still went out; with a throwaway plugin of about ten lines on `transform_llm_output` no image call was made and the image was replaced by a placeholder. Not tested: the real Telegram (that its servers fetch these URLs is the Bot API's documented behaviour, not observed here), cron and background-task deliveries, streamed answers, and any plugin beyond that throwaway one.

## Upgrading the image

v1.1.2 replaced v2026.9.24 (the project changed its numbering). What the move changes for this component, measured with the same config on both images:

- **Memory:** an idle gateway holds about 430 MiB instead of 270 MiB (peak 441 against 307). The requests (512Mi) and the limit (2Gi) still fit.
- **Start:** `/health` answers after 15-19 s instead of 7-10 s. The startup probe allows 150 s.
- **Config:** every start migrates the schema again (`0 -> 69`), because the init container rewrites `config.yaml` without a version. The backups it takes have fixed names, so the volume does not grow. `state.db` moves from schema 30 to 35 the first time.
- **Network at boot:** the new image resolves no external host when idle; the old one looked up five (GitHub, the project site, its portal and an aggregator) even with updates and telemetry off.
- **Going back:** the old image starts on a volume the new one migrated and reads its sessions, pending memory writes and MCP tokens (four switches in a row, no unclean shutdown). Snapshot the PVC first anyway.
- **MCP OAuth:** device login and token renewal (rotating refresh token) work on v1.1.2 against a local issuer, and the old image renews tokens the new one wrote, and the reverse.
- **Telegram:** pending updates are no longer dropped at start (`drop_pending_updates=false`), so messages sent while the pod was down are answered after a restart.

## Verified and not verified

Verified on k3d (v1.35, NetworkPolicy by k3s) with the pinned image:

- Starts under PSA `restricted`, UID 10000, read-only rootfs, `drop: [ALL]`; `/health` answers on the loopback; the probes pass.
- The merged config loads; the disabled toolsets are off for the Telegram platform too: with the base config the platform has 6 tools (`clarify`, `memory`, `vision_analyze` and the three bridge tools) instead of 24.
- `tool_call` cannot run a tool of a disabled toolset. The bridge rebuilds the session's tool list with the session's toolsets and refuses a name outside it (`model_tools.py`, `_dispatch_bridge_tool`); asked for `terminal`, `read_file`, `web_search` and `execute_code` it returned an error and executed nothing. A direct call to a name outside the session's list is refused by the agent loop before dispatch (`agent/turn_tool_validation.py`). The registry-level `handle_function_call` itself does not check the list, so the guarantee lives in the agent loop.
- With `readonly-rbac`: `get pods` yes; `get secrets`, `delete pods` and `create pods/exec` no.
- With `network-policy`, a server in another namespace through the documented patch and fragment (the placeholders replaced): the chat request reaches the server, with the `Bearer` key, over `.svc` DNS; egress to the internet and to another pod of the inference namespace is blocked.

Verified on a k3s cluster in real use, on v1.1.2:

- Chat over the real Telegram (direct messages), against a llama-swap server in another namespace.
- Voice notes in and spoken replies out, through an OpenAI-compatible speech server in the cluster.
- A remote MCP server with device login and read-only tools: web search and page reading.
- `/model` between three models, with a web search on the two larger ones, and back to the default. A model load of 40 to 75 s fits in the 300 s timeout.

Not verified:

- Long or heavy tasks: long agent runs, and very long conversations on the larger models. A model reload longer than 75 s.
- A clean stop on a host where AppArmor blocks signals (see "Why the entrypoint is wrapped"): there it ends in `SIGKILL`.
- Telegram groups (`allowed_chats`, `guest_mode`) against the real service; only against a fake Bot API.
- Who may run `/memory approve`.
- The MCP trust gate and `approvals.tools` on v1.1.2 in a gateway session: the test did not conclude (the fake model's MCP calls never reached the server or returned a result). The code of the gate exists in the image (`tools/mcp/policy.py`).
- The Home Assistant, Kubernetes MCP and e-mail layers.
- Whether `session_search` and `todo` should appear as tools (they do not, in the base).

### Why the entrypoint is wrapped in `sh -c`

The image's init (s6-overlay) only starts as PID 1 and wants `/run` owned by its user, which an `emptyDir` is not, so it exits with "`/run` belongs to uid 0". With `sh` as PID 1 the entrypoint takes its documented fallback path: the bootstrap hook, then the gateway directly. There is no s6 supervision: Kubernetes restarts the pod instead.

That `sh` forwards `SIGTERM`/`SIGINT` to the gateway with a `trap` and waits for it to finish. After a signal the pod exits 143 (128 + 15), not the gateway's own code; without a signal it returns the gateway's code. A PID 1 without a handler ignores `SIGTERM`, so without the trap every pod deletion waited the whole grace period, ended in `SIGKILL` (exit 137) and the next start logged "Previous gateway life ... exited UNCLEANLY". `terminationGracePeriodSeconds: 70` is the budget the image itself computes for its stop path (`max(60, cron drain 30 + reserve 10 + headroom 30)`); an idle gateway stops in a few seconds. The entrypoint is still not PID 1, so the fallback above is unchanged.

**Known limit: hosts where AppArmor blocks signals inside the pod.** On hosts where containerd stacks AppArmor labels (seen on Ubuntu 26.04 with k3s), the default profile denies a signal from one process of the container to another. The trap then cannot reach the gateway: every stop takes the full 70 s, ends in `SIGKILL`, and the next start logs "exited UNCLEANLY" and checks `state.db`. To find out, run `kubectl exec deploy/hermes -- sh -c 'sleep 30 & kill -TERM $!'`: "Permission denied" means the host is affected (`kill -0` succeeds even there, so it proves nothing). The `llama-swap` component has the same problem and sets `appArmorProfile: {type: Unconfined}` in the pod's `securityContext`. This component does not, because Pod Security `baseline` and `restricted` refuse that value. An overlay on such a host can add it if its namespace allows it; that patch was not tested with Hermes.

## Upgrading

Change the digest in `deployment.yaml` (both containers share it through a YAML anchor). The `state.db` file migrates in place; take a snapshot of the PVC first.
