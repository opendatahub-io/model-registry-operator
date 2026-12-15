# Keep alternative deployments isolated. OpenShift and core render inside odh.
override LINT_PROFILES := default overlays/aihub overlays/catalog overlays/odh
ifeq ($(strip $(LINT_PROFILES)),)
$(error No manifest lint profiles registered)
endif
lint_targets := $(addprefix lint-manifests/,$(LINT_PROFILES))
.PHONY: lint-manifests $(lint_targets)

$(lint_targets): lint-manifests/%:
	@bash hack/lint-manifests.sh $* config/$*/kustomization.yaml \
	  sigs.k8s.io/kustomize/kustomize/v5@v5.1.1 build --enable-helm config/$*

lint-manifests: ## Verify custom checks and lint all deployment profiles
	@bash hack/lint-manifests.sh positive hack/testdata/kube-linter/positive.yaml
	@bash hack/lint-manifests.sh negative hack/testdata/kube-linter/negative.yaml
	@failed=0; for profile in $(LINT_PROFILES); do \
	  $(MAKE) --no-print-directory lint-manifests/$$profile || failed=1; \
	done; exit $$failed
