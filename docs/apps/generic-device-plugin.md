# generic-device-plugin

**GitHub:** [https://github.com/squat/generic-device-plugin](https://github.com/squat/generic-device-plugin)

## Purpose in Architecture

`generic-device-plugin` advertises a host device (by default `/dev/dri/renderD128`, as `devic.es/dri`) to the kubelet, so a pod can use the GPU without `privileged`.

## Project Integration

- **Component:** `k8s/components/apps/hardware/generic-device-plugin/`, a DaemonSet.
- `count` is how many pods may share the device. Slots are repeated permissions: they do not partition memory or performance.

## Customization via Overlays

- Patch `args` for other devices; add `nodeSelector` and tolerations to pin it to GPU nodes.

## AppArmor

The DaemonSet sets `securityContext.appArmorProfile.type: Unconfined` at pod level.

- **Why:** on a node running Ubuntu 26.04 (kernel 7.0) with k3s and containerd 2.3, container processes carry a stacked AppArmor label (`cri-containerd.apparmor.d//&unconfined`), and the `cri-containerd.apparmor.d` profile does not allow signals toward it. The Go runtime's `urg` signals are denied. The plugin keeps working, but the kernel logs denials.
- **What stays in force:** `capabilities.drop: [ALL]`, `allowPrivilegeEscalation: false`, seccomp `RuntimeDefault` and a read-only root filesystem.
- **Other hosts:** if the host does not show the denials, patch the pod back to `appArmorProfile: {type: RuntimeDefault}`, or to `{type: Localhost, localhostProfile: <name>}` with a profile you load on the node.
