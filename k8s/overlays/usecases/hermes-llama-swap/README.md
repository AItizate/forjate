# Use case: `hermes-llama-swap`

> Hermes, the agent, talking to a private model server ([llama-swap](../../../components/apps/ai-models/llama-swap)) in another namespace.

The [`agents/hermes`](../../../components/apps/agents/hermes/README.md) component knows nothing about any model server: it ships a placeholder model name, URL and egress peer. This overlay is the worked example of replacing them. Copy the parts you need.

It has no `usecase.yaml`, so CI only renders it (`kustomize build`) and validates the result; no cluster starts and no model is downloaded.

## What it shows

| Where | What leaves the component |
|---|---|
| [`agent/config.d/10-inference.yaml`](agent/config.d/10-inference.yaml) | `model.default: principal` and `model.base_url` with the server's Service in its own namespace. Merged into the component's `hermes-config` with `behavior: merge`. |
| [`agent/kustomization.yaml`](agent/kustomization.yaml), patch | Replaces the egress rule of `hermes-base` with the model server's pods (`app: llama-swap`, port 8080, in namespace `llama-swap`). |
| [`agent/secrets/hermes-llm.env.example`](agent/secrets/hermes-llm.env.example) | `HERMES_MODEL_API_KEY`, the same value as the server's `LLAMA_SWAP_API_KEY`. |
| [`inference/`](inference/kustomization.yaml) | The model server, its catalog ([`config.yaml`](inference/config.yaml): the alias `principal`) and a NetworkPolicy that admits only the agent's pod. |
| [`namespaces.yaml`](namespaces.yaml) | `hermes` under Pod Security `restricted`; `llama-swap` without it (its GPU setup needs an AppArmor profile `restricted` refuses). |

## Before you apply it

- Write the real keys to `agent/secrets/hermes-llm.env` and `inference/secrets/llama-swap.env` (git-ignored). The `.example` files hold no value.
- Put a GGUF at `/models/model.gguf` in the server's volume, and add the GPU as the component's `deployment.yaml` header says. The catalog here is a placeholder.
