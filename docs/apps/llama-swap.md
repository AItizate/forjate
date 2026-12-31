# llama-swap

**GitHub:** [https://github.com/mostlygeek/llama-swap](https://github.com/mostlygeek/llama-swap)

## Purpose in Architecture

`llama-swap` serves several local models behind one OpenAI-compatible endpoint. It starts each model server on demand and unloads it when memory is needed or after an idle timeout. The unified image bundles llama.cpp and whisper.cpp, so chat, vision, transcription and decision models share one address.

## Project Integration

- **Component:** `k8s/components/apps/ai-models/llama-swap/`, a single `Recreate` Deployment with its Service, PVC and generated ConfigMap.
- **Service:** `llama-swap-service:8080`. Every route except `/health` needs the API key.
- **Secret:** the overlay supplies `llama-swap-secret` with the key `LLAMA_SWAP_API_KEY`. The pod does not start without it.
- **Models:** GGUF files on `pvc-llama-swap`, mounted read-only at `/models`. Nothing downloads them: put them there first.
- **GPU:** not requested by default. The overlay adds the device-plugin resource and gives UID/GID 10001 access to the render node. Without access llama.cpp falls back to the CPU and reports no error.

## Customization via Overlays

- Replace the catalog: `configMapGenerator` with `name: llama-swap-config`, `behavior: replace` and your own `config.yaml`.
- Prefer `routing.router.use: capacity` when models share memory: declare what each one needs and llama-swap never loads more than the pool.
- Patch `resources`. On integrated AMD GPUs, model memory lives in GTT and may not be charged to the pod's cgroup, so a memory limit does not bound it.
- A Ready pod does not mean a loaded model. `GET /running` lists loaded models.

## AppArmor

The Deployment sets `securityContext.appArmorProfile.type: Unconfined` at pod level.

- **Why:** on a node running Ubuntu 26.04 (kernel 7.0) with k3s and containerd 2.3, container processes carry a stacked AppArmor label (`cri-containerd.apparmor.d//&unconfined`). The `cri-containerd.apparmor.d` profile allows signals and ptrace toward itself but not toward that stacked label. The kernel then denies llama-swap's signals to its child servers (`llama-server`, `whisper-server`), so a model swap hangs with the old model stuck in `stopping`, and denies ptrace reads of the children's `/proc` by the performance monitors.
- **What stays in force:** non-root user, `capabilities.drop: [ALL]`, `allowPrivilegeEscalation: false`, seccomp `RuntimeDefault` and a read-only root filesystem.
- **Other hosts:** if the host does not show the denials, patch the pod back to `appArmorProfile: {type: RuntimeDefault}`, or to `{type: Localhost, localhostProfile: <name>}` with a profile you load on the node.
