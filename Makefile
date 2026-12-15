# Include images as env variables
include ./config/overlays/odh/core/params.env

# Cross-platform sed detection for macOS compatibility
# macOS sed has different -i syntax than GNU sed. This detects the OS and uses:
# - gsed if available on macOS (install with: brew install gnu-sed)
# - native sed with appropriate -i syntax as fallback
# - GNU sed on Linux/Unix systems
UNAME_S := $(shell uname -s)
ifeq ($(UNAME_S),Darwin)
    # macOS - check if gsed is available, otherwise use sed with different syntax
    GSED_EXISTS := $(shell command -v gsed 2> /dev/null)
    ifdef GSED_EXISTS
        SED := gsed
    else
        SED := sed
        SED_INPLACE := -i ''
    endif
else
    # Linux and other Unix-like systems
    SED := sed
endif

# Set SED_INPLACE if not already set (for Linux/gsed compatibility)
ifndef SED_INPLACE
    SED_INPLACE := -i
endif

# Image URL to use all building/pushing image targets
IMG_REGISTRY ?= quay.io
IMG_ORG ?= opendatahub
IMG_REPO ?= model-registry-operator
IMG_VERSION ?= latest
IMG ?= ${IMG_REGISTRY}/${IMG_ORG}/${IMG_REPO}:${IMG_VERSION}
export IMG
# ENVTEST_K8S_VERSION refers to the version of kubebuilder assets to be downloaded by envtest binary.
ENVTEST_K8S_VERSION = 1.35

# Kustomize overlay to use for deploy/undeploy
OVERLAY ?= default
export OVERLAY

# Disable operator webhooks by default for local testing
ENABLE_WEBHOOKS ?= false

# Enable Auth resources by default for local testing
CREATE_AUTH_RESOURCES ?= true

# Get the currently used golang install path (in GOPATH/bin, unless GOBIN is set)
ifeq (,$(shell go env GOBIN))
GOBIN=$(shell go env GOPATH)/bin
else
GOBIN=$(shell go env GOBIN)
endif

# CONTAINER_TOOL defines the container tool to be used for building images.
# Be aware that the target commands are only tested with Docker which is
# scaffolded by default. However, you might want to replace it to use other
# tools. (i.e. podman)
CONTAINER_TOOL ?= docker

# Setting SHELL to bash allows bash commands to be executed by recipes.
# Options are set to exit when a recipe line exits non-zero or a piped command fails.
SHELL = /usr/bin/env bash -o pipefail
.SHELLFLAGS = -ec

.PHONY: all
all: build

##@ General

# The help target prints out all targets with their descriptions organized
# beneath their categories. The categories are represented by '##@' and the
# target descriptions by '##'. The awk command is responsible for reading the
# entire set of makefiles included in this invocation, looking for lines of the
# file as xyz: ## something, and then pretty-format the target and help. Then,
# if there's a line with ##@ something, that gets pretty-printed as a category.
# More info on the usage of ANSI control characters for terminal formatting:
# https://en.wikipedia.org/wiki/ANSI_escape_code#SGR_parameters
# More info on the awk command:
# http://linuxcommand.org/lc3_adv_awk.php

.PHONY: help
help: ## Display this help.
	@awk 'BEGIN {FS = ":.*##"; printf "\nUsage:\n  make \033[36m<target>\033[0m\n"} /^[a-zA-Z_0-9-]+:.*?##/ { printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2 } /^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } ' $(MAKEFILE_LIST)

##@ Development

IMAGES_REST_VERSION=$(lastword $(subst :, ,${IMAGES_REST_SERVICE}))
.PHONY: sync-images
sync-images:
	# sync model-registry image
	$(SED) "s|quay.io/opendatahub/model-registry:.*|${IMAGES_REST_SERVICE}|" $(SED_INPLACE) ./config/manager/manager.yaml
	$(SED) "s|\"quay.io/opendatahub/model-registry:.*\"|\"${IMAGES_REST_SERVICE}\"|" $(SED_INPLACE) ./internal/controller/config/defaults.go
	# sync component_metadata.yaml model registry versions by component name, not line number.
	# Skip when IMAGES_REST_SERVICE is the floating "latest" dev tag: component_metadata.yaml
	# must keep reflecting the last real upstream release version so it stays accurate as it
	# syncs downstream (main -> stable -> red-hat-data-services fork -> release branches).
	@if [ "$(IMAGES_REST_VERSION)" != "latest" ]; then \
		$(SED) $(SED_INPLACE) "/name: Kubeflow Model Registry/{n;s|version: .*|version: $(IMAGES_REST_VERSION)|;}" ./config/component_metadata.yaml; \
		$(SED) $(SED_INPLACE) "/name: Open Data Hub Model Registry Operator/{n;s|version: .*|version: $(IMAGES_REST_VERSION)|;}" ./config/component_metadata.yaml; \
	fi

.PHONY: manifests
manifests: controller-gen ## Generate WebhookConfiguration, ClusterRole and CustomResourceDefinition objects.
	$(CONTROLLER_GEN) crd webhook paths="./..." output:crd:artifacts:config=config/crd/bases
	# Generate the ModelRegistry operator's ClusterRole (config/rbac/role.yaml) from markers
	# scoped to just its own packages. Deliberately excludes api/catalog/... (see below) —
	# a plain paths="./..." rbac scan would merge the Catalog operator's rbac markers into
	# this role too, since controller-gen has no per-generator path exclusion.
	$(CONTROLLER_GEN) rbac:roleName=manager-role paths="./internal/..." paths="./cmd/..." paths="./api/v1alpha1/..." paths="./api/v1beta1/..." output:rbac:artifacts:config=config/rbac
	# Single-source the AIHub module CRD into the platform-facing overlay (config/overlays/aihub),
	# not config/crd/bases — the AIHub CRD ships only with the AIHub operator deployment.
	$(CONTROLLER_GEN) crd paths="./api/aihub/..." output:crd:artifacts:config=config/overlays/aihub
	rm -f config/crd/bases/components.platform.opendatahub.io_aihubs.yaml
	# Single-source the Catalog CRD into the standalone overlay (config/overlays/catalog),
	# not config/crd/bases — the Catalog CRD ships only with the Catalog operator deployment.
	$(CONTROLLER_GEN) crd paths="./api/catalog/..." output:crd:artifacts:config=config/overlays/catalog
	rm -f config/crd/bases/aihub.opendatahub.io_catalogs.yaml
	# The AIHub operator also ships the Catalog CRD; keep its copy in sync with the
	# generated one rather than hand-editing it.
	cp config/overlays/catalog/aihub.opendatahub.io_catalogs.yaml config/overlays/aihub/aihub.opendatahub.io_catalogs.yaml
	# Generate the standalone Catalog operator's ClusterRole from markers in
	# api/catalog/v1alpha1/rbac.go, scoped the same way as its CRD above.
	$(CONTROLLER_GEN) rbac:roleName=catalog-manager-role paths="./api/catalog/..." output:rbac:artifacts:config=config/overlays/catalog/rbac

.PHONY: generate
generate: controller-gen conversion-gen ## Generate code containing DeepCopy, DeepCopyInto, and DeepCopyObject method implementations.
	$(CONTROLLER_GEN) object:headerFile="hack/boilerplate.go.txt" paths="./..."
	$(CONVERSION_GEN) --go-header-file=hack/boilerplate.go.txt --output-file=zz_generated.conversion.go ./api/v1alpha1

.PHONY: fmt
fmt: ## Run go fmt against code.
	go fmt ./...

.PHONY: vet
vet: ## Run go vet against code.
	go vet ./...

.PHONY: lint
lint: golangci-lint ## Run golangci-lint against code.
	$(GOLANGCI_LINT) run ./...

.PHONY: test
test: manifests generate fmt vet govulncheck envtest ## Run tests.
	KUBEBUILDER_ASSETS="$(shell $(ENVTEST) use $(ENVTEST_K8S_VERSION) --bin-dir $(LOCALBIN) -p path)" go test ./... -coverprofile cover.out

.PHONY: test-chaos
test-chaos: envtest ## Run chaos resilience tests.
	KUBEBUILDER_ASSETS="$(shell $(ENVTEST) use $(ENVTEST_K8S_VERSION) --bin-dir $(LOCALBIN) -p path)" go test ./internal/controller/... -v -count=1 --ginkgo.focus="chaos"

.PHONY: chaos-validate
chaos-validate: operator-chaos ## Validate chaos knowledge model and experiments.
	$(OPERATOR_CHAOS) validate --knowledge chaos/knowledge/model-registry.yaml
	@status=0; \
	for f in chaos/experiments/*.yaml; do \
		echo "--- $$f ---"; \
		if ! $(OPERATOR_CHAOS) validate "$$f"; then \
			status=1; \
		fi; \
	done; \
	exit $$status

##@ Build

.PHONY: build
build: sync-images manifests generate fmt vet ## Build manager binary.
	go build -o bin/manager .

.PHONY: run
run: manifests generate fmt vet govulncheck ## Run a controller from your host.
	ENABLE_WEBHOOKS="$(ENABLE_WEBHOOKS)" CREATE_AUTH_RESOURCES="$(CREATE_AUTH_RESOURCES)" go run .

# If you wish to build the manager image targeting other platforms you can use the --platform flag.
# (i.e. docker build --platform linux/arm64). However, you must enable docker buildKit for it.
# More info: https://docs.docker.com/develop/develop-images/build_enhancements/
.PHONY: docker-build
docker-build: ## Build docker image with the manager.
	$(CONTAINER_TOOL) build -t ${IMG} .

.PHONY: docker-push
docker-push: ## Push docker image with the manager.
	$(CONTAINER_TOOL) push ${IMG}

.PHONY: docker-login
docker-login: ## Login to docker registry.
	$(CONTAINER_TOOL) login -u "${DOCKER_USER}" -p "${DOCKER_PWD}" "${IMG_REGISTRY}"

# PLATFORMS defines the target platforms for the manager image be built to provide support to multiple
# architectures. (i.e. make docker-buildx IMG=myregistry/mypoperator:0.0.1). To use this option you need to:
# - be able to use docker buildx. More info: https://docs.docker.com/build/buildx/
# - have enabled BuildKit. More info: https://docs.docker.com/develop/develop-images/build_enhancements/
# - be able to push the image to your registry (i.e. if you do not set a valid value via IMG=<myregistry/image:<tag>> then the export will fail)
# To adequately provide solutions that are compatible with multiple platforms, you should consider using this option.
PLATFORMS ?= linux/arm64,linux/amd64,linux/s390x,linux/ppc64le
.PHONY: docker-buildx
docker-buildx: ## Build and push docker image for the manager for cross-platform support
	# copy existing Dockerfile and insert --platform=${BUILDPLATFORM} into Dockerfile.cross, and preserve the original Dockerfile
	sed -e '1 s/\(^FROM\)/FROM --platform=\$$\{BUILDPLATFORM\}/; t' -e ' 1,// s//FROM --platform=\$$\{BUILDPLATFORM\}/' Dockerfile > Dockerfile.cross
	- $(CONTAINER_TOOL) buildx create --name project-v3-builder
	$(CONTAINER_TOOL) buildx use project-v3-builder
	- $(CONTAINER_TOOL) buildx build --push --platform=$(PLATFORMS) --tag ${IMG} -f Dockerfile.cross .
	- $(CONTAINER_TOOL) buildx rm project-v3-builder
	rm Dockerfile.cross

##@ Deployment

ifndef ignore-not-found
  ignore-not-found = false
endif

.PHONY: install
install: manifests kustomize ## Install CRDs into the K8s cluster specified in ~/.kube/config.
	$(KUSTOMIZE) build config/crd | $(KUBECTL) apply -f -

.PHONY: uninstall
uninstall: manifests kustomize ## Uninstall CRDs from the K8s cluster specified in ~/.kube/config. Call with ignore-not-found=true to ignore resource not found errors during deletion.
	@IGNORE_NOT_FOUND="$(ignore-not-found)"; \
	case "$$IGNORE_NOT_FOUND" in true|false) ;; *) echo "ignore-not-found must be true or false"; exit 1;; esac; \
	$(KUSTOMIZE) build config/crd | $(KUBECTL) delete --ignore-not-found="$$IGNORE_NOT_FOUND" -f -

.PHONY: deploy
deploy: manifests kustomize ## Deploy controller to the K8s cluster specified in ~/.kube/config. Pick an overlay with OVERLAY=... (e.g. overlays/catalog).
	@OVERLAY_DIR="config/$$OVERLAY"; \
	if [ -f "$$OVERLAY_DIR/params.env" ]; then \
		$(SED) $(SED_INPLACE) "s|^IMAGES_MODELREGISTRY_OPERATOR=.*|IMAGES_MODELREGISTRY_OPERATOR=$$IMG|" "$$OVERLAY_DIR/params.env"; \
	else \
		cd config/manager && $(KUSTOMIZE) edit set image controller="$$IMG"; \
	fi
	$(KUSTOMIZE) build "config/$$OVERLAY" | $(KUBECTL) apply -f -

.PHONY: undeploy
undeploy: ## Undeploy controller from the K8s cluster specified in ~/.kube/config. Pick an overlay with OVERLAY=... (e.g. overlays/catalog). Call with ignore-not-found=true to ignore resource not found errors during deletion.
	@IGNORE_NOT_FOUND="$(ignore-not-found)"; \
	case "$$IGNORE_NOT_FOUND" in true|false) ;; *) echo "ignore-not-found must be true or false"; exit 1;; esac; \
	$(KUSTOMIZE) build "config/$$OVERLAY" | $(KUBECTL) delete --ignore-not-found="$$IGNORE_NOT_FOUND" -f -

##@ Build Dependencies

## Location to install dependencies to
LOCALBIN ?= $(shell pwd)/bin
$(LOCALBIN):
	mkdir -p $(LOCALBIN)

## Tool Binaries
KUBECTL ?= kubectl
KUSTOMIZE ?= $(LOCALBIN)/kustomize
CONTROLLER_GEN ?= $(LOCALBIN)/controller-gen
CONVERSION_GEN ?= $(LOCALBIN)/conversion-gen
ENVTEST ?= $(LOCALBIN)/setup-envtest
ENVTEST_VERSION ?= release-0.23
GOVULNCHECK ?= $(LOCALBIN)/govulncheck
GOVULNCHECK_VERSION ?= v1.10.0
GOLANGCI_LINT ?= $(LOCALBIN)/golangci-lint
GOLANGCI_LINT_VERSION ?= v2.15.0
OPERATOR_CHAOS ?= $(LOCALBIN)/operator-chaos
OPERATOR_CHAOS_VERSION ?= v0.0.0-20260521100204-4dab974d613c

## Tool Versions
KUSTOMIZE_VERSION ?= v5.1.1
CONTROLLER_TOOLS_VERSION ?= v0.20.1
CONVERSION_GEN_VERSION ?= v0.35.3

.PHONY: kustomize
kustomize: $(KUSTOMIZE) ## Download kustomize locally if necessary. If wrong version is installed, it will be removed before downloading.
$(KUSTOMIZE): $(LOCALBIN)
	@if test -x $(LOCALBIN)/kustomize && ! $(LOCALBIN)/kustomize version | grep -q $(KUSTOMIZE_VERSION); then \
		echo "$(LOCALBIN)/kustomize version is not expected $(KUSTOMIZE_VERSION). Removing it before installing."; \
		rm -rf $(LOCALBIN)/kustomize; \
	fi
	test -s $(LOCALBIN)/kustomize || GOBIN=$(LOCALBIN) GO111MODULE=on go install sigs.k8s.io/kustomize/kustomize/v5@$(KUSTOMIZE_VERSION)

.PHONY: controller-gen
controller-gen: $(CONTROLLER_GEN) ## Download controller-gen locally if necessary. If wrong version is installed, it will be overwritten.
$(CONTROLLER_GEN): $(LOCALBIN)
	test -s $(LOCALBIN)/controller-gen && $(LOCALBIN)/controller-gen --version | grep -q $(CONTROLLER_TOOLS_VERSION) || \
	GOBIN=$(LOCALBIN) go install sigs.k8s.io/controller-tools/cmd/controller-gen@$(CONTROLLER_TOOLS_VERSION)

.PHONY: conversion-gen
conversion-gen: $(CONVERSION_GEN) ## Download conversion-gen locally if necessary. If wrong version is installed, it will be overwritten.
$(CONVERSION_GEN): $(LOCALBIN)
	test -s $(LOCALBIN)/conversion-gen && $(LOCALBIN)/conversion-gen --version | grep -q $(CONVERSION_GEN_VERSION) || \
	GOBIN=$(LOCALBIN) go install k8s.io/code-generator/cmd/conversion-gen@$(CONVERSION_GEN_VERSION)

.PHONY: envtest
envtest: $(ENVTEST) ## Download envtest-setup locally if necessary.
$(ENVTEST): $(LOCALBIN)
	test -s $(LOCALBIN)/setup-envtest || GOBIN=$(LOCALBIN) go install sigs.k8s.io/controller-runtime/tools/setup-envtest@$(ENVTEST_VERSION)

.PHONY: govulncheck
govulncheck: $(GOVULNCHECK) ## Download govulncheck locally if necessary. If wrong version is installed, it will be removed before downloading.
	@"$(GOVULNCHECK)" ./... || echo "⚠  Known vulnerabilities found in Go stdlib (requires Go 1.26.4+, limited by UBI go-toolset availability)"

$(GOVULNCHECK): $(LOCALBIN)
	@if test -x $(LOCALBIN)/govulncheck && ! $(LOCALBIN)/govulncheck -version | grep -q $(GOVULNCHECK_VERSION); then \
		echo "$(LOCALBIN)/govulncheck version is not expected $(GOVULNCHECK_VERSION). Removing it before installing."; \
		rm -rf $(LOCALBIN)/govulncheck; \
	fi
	test -s $(LOCALBIN)/govulncheck || GOBIN=$(LOCALBIN) GO111MODULE=on go install golang.org/x/vuln/cmd/govulncheck@$(GOVULNCHECK_VERSION)

.PHONY: golangci-lint
golangci-lint: $(GOLANGCI_LINT) ## Download golangci-lint locally if necessary. If wrong version is installed, it will be removed before downloading.
$(GOLANGCI_LINT): $(LOCALBIN)
	@if test -x $(LOCALBIN)/golangci-lint && ! $(LOCALBIN)/golangci-lint version --short 2>&1 | grep -q $(GOLANGCI_LINT_VERSION); then \
		echo "$(LOCALBIN)/golangci-lint version is not expected $(GOLANGCI_LINT_VERSION). Removing it before installing."; \
		rm -rf $(LOCALBIN)/golangci-lint; \
	fi
	test -s $(LOCALBIN)/golangci-lint || GOBIN=$(LOCALBIN) go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@$(GOLANGCI_LINT_VERSION)

.PHONY: operator-chaos
operator-chaos: $(OPERATOR_CHAOS) ## Download operator-chaos locally if necessary.
$(OPERATOR_CHAOS): $(LOCALBIN)
	test -s $(LOCALBIN)/operator-chaos || GOBIN=$(LOCALBIN) go install github.com/opendatahub-io/operator-chaos/cmd/operator-chaos@$(OPERATOR_CHAOS_VERSION)

.PHONY: certificates
certificates: certificates/clean
	# generate TLS certs
	scripts/generate_certs.sh $(or $(DOMAIN),$(shell oc get ingresses.config/cluster -o jsonpath='{.spec.domain}'))
	# create secrets from TLS certs
	$(KUBECTL) create secret generic model-registry-db-credential \
      --from-file=tls.key=certs/model-registry-db.key \
      --from-file=tls.crt=certs/model-registry-db.crt \
      --from-file=ca.crt=certs/domain.crt
    # create CA cert configmap
	$(KUBECTL) create configmap model-registry-db-credential \
      --from-file=ca.crt=certs/domain.crt

.PHONY: certificates/clean
certificates/clean:
	# delete cert files
	mkdir -p certs
	rm -f certs/*
	# delete k8s secrets
	$(KUBECTL) delete --ignore-not-found=true secrets model-registry-db-credential
	# delete k8s configmap
	$(KUBECTL) delete --ignore-not-found=true configmaps model-registry-db-credential

include hack/lint-manifests.mk
