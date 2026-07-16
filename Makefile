# Harnais de test hors-ligne de satellite-deploy.
# `make help` liste les cibles ; `make lint` (gate statique) + `make test` (suites hors ligne).

.DEFAULT_GOAL := help

.PHONY: help
help: ## Liste les cibles disponibles
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
	  | awk 'BEGIN {FS = ":.*?## "} {printf "  %-14s %s\n", $$1, $$2}'

.PHONY: test-certs
test-certs: ## Génère les certificats de test jetables (non commis)
	@bash tests/gen_test_certs.sh

.PHONY: test-vars
test-vars: ## Vérifie la symétrie des variables (env ⊆ double de test)
	@bash tests/test_vars_symmetry.sh

.PHONY: test-preflight
test-preflight: test-certs ## Cas négatifs + happy path du rôle preflight
	@bash tests/test_preflight_negatives.sh

.PHONY: test-certificates
test-certificates: test-certs ## Cas positif + négatif du rôle certificates
	@bash tests/test_certificates.sh

.PHONY: test-subscription
test-subscription: ## Cas positif (4 repos exacts) + négatif du rôle subscription
	@bash tests/test_subscription.sh

.PHONY: test-installer
test-installer: ## Ligne satellite-installer (prod+qual), idempotence, échec bloquant
	@bash tests/test_installer_args.sh

.PHONY: test-post-checks
test-post-checks: ## Santé/services bloquants du rôle post_checks
	@bash tests/test_post_checks.sh

.PHONY: test-blocking
test-blocking: ## Preuve que preflight en pre_tasks bloque la section roles:
	@bash tests/test_pretask_blocking.sh

.PHONY: lint
lint: ## Gate statique : yamllint + ansible-lint + syntax-check
	@./lint.sh

.PHONY: test
test: ## Lance TOUTES les suites obligatoires (ROUGE si une suite manque)
	@bash tests/run_all.sh

.PHONY: preflight-qual
preflight-qual: ## Pré-vol qualification (via run.sh, depuis la racine)
	@./run.sh playbooks/preflight.yml -i inventory/qual.yml

.PHONY: preflight-prod
preflight-prod: ## Pré-vol production (via run.sh, depuis la racine)
	@./run.sh playbooks/preflight.yml -i inventory/prod.yml

.PHONY: deploy-qual
deploy-qual: ## Déploiement qualification (greenfield, via run.sh)
	@./run.sh playbooks/deploy_satellite.yml -i inventory/qual.yml

.PHONY: deploy-prod
deploy-prod: ## Déploiement production (greenfield, via run.sh)
	@./run.sh playbooks/deploy_satellite.yml -i inventory/prod.yml
