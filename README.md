# lab-k8s

A local Kubernetes learning environment built with Colima + Lima + Kind.
Starting simple: a single multi-node cluster with Kind. More clusters can be
added later as learning progresses.

## Architecture

Kind does not run Kubernetes directly on macOS. Colima (via Lima) boots a Linux
VM, runs Docker inside it, and Kind then starts one Docker container per
Kubernetes node. So the layering is: macOS host → Lima VM → Docker → Kind node
containers → Pods.

```
macOS host (Apple Silicon / arm64)
│
│  kubectl ──► 127.0.0.1:6443   (kube-apiserver)
│  browser ──► 127.0.0.1:8080   (Ingress HTTP → node :80)
│        │
│        ▼  Colima forwards these host ports into the VM
▼
┌─ Lima VM (Linux guest) ─────────────────────────────────────────────
│   Booted by Colima via macOS Virtualization.framework
│   virtiofs file sharing · Docker runtime inside the VM
│
│   dockerd
│   │
│   └─ Kind cluster "local-1"   (1 Kubernetes node = 1 Docker container)
│      │
│      ├─ [container] local-1-control-plane    role: control-plane
│      │      kube-apiserver · etcd · scheduler · controller-manager
│      │      kubelet · containerd
│      │
│      ├─ [container] local-1-worker           role: worker
│      │      kubelet · containerd · ( your Pods )
│      │
│      └─ [container] local-1-worker2          role: worker
│             kubelet · containerd · ( your Pods )
└─────────────────────────────────────────────────────────────────────
```

Each Kind "node" is itself a Docker container running its own `containerd` +
`kubelet`; your Pods run as containers nested inside those node containers.
Verify the layers with: `colima status` (VM), `docker ps` (node containers),
`kubectl get nodes` (Kubernetes view).

## Topology

| Cluster | Purpose | Nodes | API port | Ingress (host→node) |
|---|---|---|---|---|
| `local-1` | Multi-node learning | control-plane×1 + worker×2 | `127.0.0.1:6443` | `8080→80`, `8443→443` |

- Node image: the official `kindest/node:v1.36.1` from kind v0.32.0 (pinned by SHA256).
- The `local-1` config uses a fixed API port and dedicated Pod/Service subnets, so a
  second cluster can be added later without conflicts.

```
lab-k8s/
├── README.md
├── Makefile
├── colima/
│   └── colima.yaml          # declarative Colima VM config (source of truth)
└── kind/
    └── cluster-local-1.yaml
```

## Required tools (verified versions)

| Tool | Version |
|---|---|
| kind | v0.32.0 |
| colima | 0.10.3 |
| docker (server) | 29.2.1 (arm64) |
| limactl / kubectl | installed |

## Quick start

```bash
# 1. Start the Docker runtime (Colima)
make colima-up        # copies colima/colima.yaml into place, then `colima start`

# 2. Create the cluster
make up               # kind create cluster --config kind/cluster-local-1.yaml
make ctx              # switch kubectl context to kind-local-1
kubectl get nodes -o wide   # 1 control-plane + 2 workers become Ready

# 3. Tear down
make down
```

Run `make help` to see all targets.

## Notes when using Colima

- Port forwarding: kind's `extraPortMappings` publishes ports on the Colima VM.
  Colima 0.10 auto-forwards published container ports to macOS, so you can reach
  e.g. `http://localhost:8080` (the local cluster's Ingress).
- API server: the kubeconfig points to `127.0.0.1:6443` and is reached via Colima.
- Confirm the Docker context is `colima`: `docker context show`

### Declarative Colima config

`colima/colima.yaml` is the source of truth for the VM (CPU/memory/disk, `vz`,
`virtiofs`, runtime `docker`, built-in Kubernetes disabled). Colima has no
`--config <file>` flag, so `make colima-up` copies this file to
`~/.colima/default/colima.yaml` and then runs `colima start`.

- After editing `colima/colima.yaml`: `make colima-down && make colima-up` to
  apply CPU/memory/disk changes (a running VM is not resized in place).
- `arch`, `runtime`, `vmType`, `mountType` cannot change after the VM exists, and
  `disk` can only grow — to change them, `colima delete` then `make colima-up`.
- `make colima-sync` copies the live config back into the repo to capture any
  changes made via `colima start --edit`.

## Example learning topics

- Scheduling with `nodeSelector` / `affinity` using node labels (`tier=app`).
- Install an Ingress controller (ingress-nginx onto the `ingress-ready=true` node).
- Roll out a Deployment and watch it spread across the two worker nodes.

## Tweaking the config

- Change Kubernetes version: replace `image:` in `kind/cluster-local-1.yaml` with one of the following (all shipped with kind v0.32.0):
  - `kindest/node:v1.35.5@sha256:ce977ae6d65918d0b58a5f8b5e940429c2ce42fa3a5619ec2bbc60b949c0ac95`
  - `kindest/node:v1.34.8@sha256:02722c2dedddcfc00febf5d27fbeb9b7b2c14294c82109ff4a85d89ac9ba3256`
  - `kindest/node:v1.33.12@sha256:3f5c8443c620245e4d355cfe09e96a91ead32ceaa569d3f1ca9edf0cb2fe2ff4`
- Add nodes: append `- role: worker` under `nodes:` and recreate (`make recreate`).
- Bring your own CNI (Calico/Cilium practice): add `networking.disableDefaultCNI: true`.

## References (primary sources)

- Kind config schema: https://kind.sigs.k8s.io/docs/user/configuration/
- Kind v0.32.0 release (node images): https://github.com/kubernetes-sigs/kind/releases/tag/v0.32.0
