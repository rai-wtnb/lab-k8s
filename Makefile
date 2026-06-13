# =============================================================================
# lab-k8s : Makefile for operating the Kind-based Kubernetes learning env
#
# Currently a single cluster (local). More clusters can be added later.
# Prerequisite: Colima must be running (start it with `make colima-up`)
# Usage: make help
# =============================================================================
SHELL := /bin/bash
KIND_DIR := kind
CLUSTER := local-1

# Colima: repo config is the source of truth, copied into the profile path.
PROFILE := default
COLIMA_SRC := colima/colima.yaml
COLIMA_DST := $(HOME)/.colima/$(PROFILE)/colima.yaml

# Kubernetes resources. KUBECTL pins the context so commands never hit the wrong cluster.
KUBECTL := kubectl --context kind-$(CLUSTER)
NS := lab
MANIFESTS := manifests
ENVOY_GATEWAY_VERSION := v1.8.1

.DEFAULT_GOAL := help

## ----- Colima (Docker runtime) -----

.PHONY: colima-up
colima-up: ## Apply colima/colima.yaml and start the Colima VM
	mkdir -p $(dir $(COLIMA_DST))
	cp $(COLIMA_SRC) $(COLIMA_DST)
	colima start --profile $(PROFILE) --save-config=false

.PHONY: colima-down
colima-down: ## Stop the Colima VM
	colima stop --profile $(PROFILE)

.PHONY: colima-status
colima-status: ## Show Colima status
	colima status --profile $(PROFILE)

.PHONY: colima-sync
colima-sync: ## Pull the live Colima config back into the repo (capture manual edits)
	cp $(COLIMA_DST) $(COLIMA_SRC)

## ----- Cluster lifecycle -----

.PHONY: up
up: ## Create the local cluster (control-plane x1 + worker x2)
	kind create cluster --config $(KIND_DIR)/cluster-$(CLUSTER).yaml

.PHONY: down
down: ## Delete the local cluster
	kind delete cluster --name $(CLUSTER)

.PHONY: recreate
recreate: down up ## Delete and recreate the local cluster

## ----- Inspect -----

.PHONY: clusters
clusters: ## List existing kind clusters
	kind get clusters

.PHONY: status
status: ## Show node status of the local cluster
	kubectl --context kind-$(CLUSTER) get nodes -o wide

.PHONY: ctx
ctx: ## Switch kubectl context to the local cluster
	kubectl config use-context kind-$(CLUSTER)

## ----- Kubernetes resources (manifests/base) -----

.PHONY: apply
apply: ## Apply base manifests (ns, configmap, secret, deployment, service)
	$(KUBECTL) apply -f $(MANIFESTS)/base
	$(KUBECTL) -n $(NS) rollout status deploy/whoami --timeout=90s

.PHONY: delete
delete: ## Delete base manifests
	$(KUBECTL) delete -f $(MANIFESTS)/base --ignore-not-found

.PHONY: get
get: ## Show resources in the lab namespace
	$(KUBECTL) -n $(NS) get all,gateway,httproute,configmap,secret

.PHONY: logs
logs: ## Tail whoami logs from all replicas
	$(KUBECTL) -n $(NS) logs -l app=whoami --tail=50 --prefix

.PHONY: verify
verify: ## Curl the Service from a throwaway Pod (watch load-balancing)
	$(KUBECTL) -n $(NS) run curl-test --rm -i --restart=Never \
		--image=curlimages/curl:8.11.1 --command -- \
		sh -c 'for i in $$(seq 1 6); do curl -s http://whoami.$(NS).svc.cluster.local/ | grep Hostname; done'

## ----- Gateway API (optional, manifests/gateway) -----

.PHONY: gateway-install
gateway-install: ## Install Envoy Gateway + Gateway API CRDs (pinned)
	$(KUBECTL) apply --server-side -f https://github.com/envoyproxy/gateway/releases/download/$(ENVOY_GATEWAY_VERSION)/install.yaml
	$(KUBECTL) -n envoy-gateway-system wait --for=condition=available --timeout=180s deployment/envoy-gateway

.PHONY: gateway-apply
gateway-apply: ## Apply GatewayClass, Gateway, HTTPRoute (needs Envoy Gateway)
	$(KUBECTL) apply -f $(MANIFESTS)/gateway
	$(KUBECTL) -n $(NS) wait --for=condition=Accepted --timeout=60s gateway/eg
	@echo "Waiting for the Envoy proxy Deployment to be provisioned..."
	@for i in $$(seq 1 30); do \
		[ -n "$$($(KUBECTL) -n envoy-gateway-system get deploy -l gateway.envoyproxy.io/owning-gateway-name=eg -o name 2>/dev/null)" ] && break; \
		sleep 2; \
	done
	$(KUBECTL) -n envoy-gateway-system wait --for=condition=available --timeout=180s \
		deployment -l gateway.envoyproxy.io/owning-gateway-name=eg
	@echo "Note: on kind the Gateway stays Programmed=False (AddressNotAssigned, no LoadBalancer). Routing still works — try 'make gateway-verify'."

.PHONY: gateway-delete
gateway-delete: ## Delete the Gateway API resources
	$(KUBECTL) delete -f $(MANIFESTS)/gateway --ignore-not-found

.PHONY: gateway-verify
gateway-verify: ## Curl the app through the Gateway from inside the cluster
	@SVC=$$($(KUBECTL) -n envoy-gateway-system get svc \
		-l gateway.envoyproxy.io/owning-gateway-name=eg,gateway.envoyproxy.io/owning-gateway-namespace=$(NS) \
		-o jsonpath='{.items[0].metadata.name}'); \
	echo "Envoy service: $$SVC"; \
	$(KUBECTL) -n $(NS) run gw-test --rm -i --restart=Never --image=curlimages/curl:8.11.1 --command -- \
		sh -c "for i in \$$(seq 1 6); do curl -s -H 'Host: whoami.localtest.me' http://$$SVC.envoy-gateway-system.svc.cluster.local/ | grep Hostname; done"

## ----- Help -----

.PHONY: help
help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| sort \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'
