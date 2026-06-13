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

## ----- Help -----

.PHONY: help
help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| sort \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'
