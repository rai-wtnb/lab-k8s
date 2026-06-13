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
│  browser ──► 127.0.0.1:8080   (HTTP → node :80, e.g. a Gateway proxy)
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

| Cluster | Purpose | Nodes | API port | HTTP in (host→node) |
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
├── kind/
│   └── cluster-local-1.yaml
└── manifests/
    ├── base/                # core resources, applied by `make apply`
    │   ├── 00-namespace.yaml
    │   ├── 10-configmap.yaml
    │   ├── 15-secret.yaml
    │   ├── 20-deployment.yaml
    │   └── 30-service.yaml
    └── gateway/             # optional, needs the Envoy Gateway controller
        ├── 00-gatewayclass.yaml
        ├── 10-gateway.yaml
        └── 20-httproute.yaml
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

## Kubernetes resources (manifests)

`manifests/base/` holds a small but complete example app: a `whoami` Deployment
(3 replicas) behind a ClusterIP Service, plus a Namespace, ConfigMap, and Secret.
`whoami` echoes its own Pod hostname, which makes Service load-balancing visible.

```bash
make apply     # kubectl apply -f manifests/base, then wait for rollout
make get       # list everything in the `lab` namespace
make verify    # curl the Service from a throwaway Pod, 6x
make logs      # tail logs from all whoami replicas
make delete    # remove the base resources
```

`make verify` prints the Pod that served each request, so you can watch traffic
spread across the 3 replicas:

```
Hostname: whoami-68bf8974c7-qh4jz
Hostname: whoami-68bf8974c7-c6g7m
Hostname: whoami-68bf8974c7-4p7fz
```

Inspect the injected config:

```bash
kubectl -n lab exec deploy/whoami -- env | grep APP_          # ConfigMap + Secret as env vars
kubectl -n lab exec deploy/whoami -- cat /etc/whoami/app.conf # ConfigMap mounted as a file
```

### Gateway API

Instead of an Ingress, this lab uses the [Gateway API](https://gateway-api.sigs.k8s.io/)
with [Envoy Gateway](https://gateway.envoyproxy.io/) as the implementation.
`manifests/gateway/` defines a GatewayClass, a Gateway (HTTP listener on :80),
and an HTTPRoute that points `whoami.localtest.me` at the whoami Service.

```bash
make gateway-install   # Envoy Gateway + Gateway API CRDs, pinned to v1.8.1
make gateway-apply     # apply GatewayClass/Gateway/HTTPRoute, wait until Programmed
make gateway-verify    # curl through the Gateway from inside the cluster
make gateway-delete    # remove the Gateway API resources
```

Envoy Gateway provisions an Envoy proxy (Deployment + Service) in
`envoy-gateway-system` for the Gateway. Its Service is type LoadBalancer, which
stays `Pending` on kind (no cloud LB), so the Gateway reports
`Programmed=False` / `AddressNotAssigned`. That's expected here — the listener is
`Programmed=True` and routing works, which is why `make gateway-verify` curls the
proxy in-cluster. (Install [cloud-provider-kind](https://github.com/kubernetes-sigs/cloud-provider-kind)
if you want a real external address.) To reach it from the host, port-forward the
provisioned Envoy Service:

```bash
SVC=$(kubectl -n envoy-gateway-system get svc \
  -l gateway.envoyproxy.io/owning-gateway-name=eg -o name | head -1)
kubectl -n envoy-gateway-system port-forward $SVC 8080:80
curl -H 'Host: whoami.localtest.me' http://localhost:8080/
```

## Notes when using Colima

- Port forwarding: kind's `extraPortMappings` publishes ports on the Colima VM.
  Colima 0.10 auto-forwards published container ports to macOS, so you can reach
  e.g. `http://localhost:8080` (an HTTP proxy mapped to the node's :80).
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
