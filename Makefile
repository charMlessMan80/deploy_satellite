# Harnais de test hors-ligne de satellite-deploy.
# `make help` liste les cibles ; `make lint` (gate statique) + `make test` (suites hors ligne).

.DEFAULT_GOAL := help

.PHONY: help
help: ## Liste les cibles disponibles
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
	  | awk 'BEGIN {FS = ":.*?## "} {printf "  %-14s %s\n", $$1, $$2}'

# Toutes les suites tournent DANS le conteneur AlmaLinux 9 / ansible-core 2.14 (version du
# seed) : elles refusent de tourner ailleurs (tests/lib/require_container.sh).
RUN_IN_CONTAINER := bash tests/run_in_container.sh

.PHONY: test-certs
test-certs: ## Génère les certificats de test jetables (non commis)
	@bash tests/gen_test_certs.sh

.PHONY: test-vars
test-vars: ## Vérifie la symétrie des variables (env ⊆ double de test)
	@$(RUN_IN_CONTAINER) tests/test_vars_symmetry.sh

.PHONY: test-preflight
test-preflight: ## Cas négatifs + happy path du rôle preflight
	@$(RUN_IN_CONTAINER) tests/test_preflight_negatives.sh

.PHONY: test-certificates
test-certificates: ## Cas positif + négatif du rôle certificates
	@$(RUN_IN_CONTAINER) tests/test_certificates.sh

.PHONY: test-subscription
test-subscription: ## Cas positif (4 repos exacts) + négatif du rôle subscription
	@$(RUN_IN_CONTAINER) tests/test_subscription.sh

.PHONY: test-installer
test-installer: ## Ligne satellite-installer (prod+qual), idempotence, échec bloquant
	@$(RUN_IN_CONTAINER) tests/test_installer_args.sh

.PHONY: test-post-checks
test-post-checks: ## Santé/services bloquants du rôle post_checks
	@$(RUN_IN_CONTAINER) tests/test_post_checks.sh

.PHONY: test-hpam
test-hpam: ## Rôle hpam_read contre un faux serveur HPAM (HTTPS local)
	@$(RUN_IN_CONTAINER) tests/test_hpam_read.sh

.PHONY: test-storage
test-storage: ## Rôle storage / playbooks/storage.yml (disque fictif, stubs)
	@$(RUN_IN_CONTAINER) tests/test_storage.sh

.PHONY: test-site-vars
test-site-vars: ## Variables du site : 99-site.yml ignoré, prod et qual sans divergence
	@$(RUN_IN_CONTAINER) tests/test_site_vars.sh

.PHONY: test-history
test-history: ## Aucune valeur réelle dans l'arbre ni l'historique (liste locale)
	@$(RUN_IN_CONTAINER) tests/test_history_clean.sh

.PHONY: test-run-wrapper
test-run-wrapper: ## run.sh transmet toutes les options (dont -K) depuis la racine
	@$(RUN_IN_CONTAINER) tests/test_run_wrapper.sh

.PHONY: test-blocking
test-blocking: ## Preuve que preflight en pre_tasks bloque la section roles:
	@$(RUN_IN_CONTAINER) tests/test_pretask_blocking.sh

.PHONY: lint
lint: ## Gate statique : yamllint + ansible-lint + syntax-check
	@./lint.sh

.PHONY: test
test: ## Lance TOUTES les suites obligatoires (ROUGE si une suite manque)
	@$(RUN_IN_CONTAINER)

# Options supplémentaires transmises à ansible-playbook : `make preflight-qual ARGS=-K` (compte
# sans sudo sans mot de passe sur la cible).
.PHONY: preflight-qual
preflight-qual: ## Pré-vol qualification (via run.sh, depuis la racine)
	@./run.sh playbooks/preflight.yml -i inventory/qual.yml $(ARGS)

.PHONY: preflight-prod
preflight-prod: ## Pré-vol production (via run.sh, depuis la racine)
	@./run.sh playbooks/preflight.yml -i inventory/prod.yml $(ARGS)

.PHONY: storage-qual
storage-qual: ## Stockage qualification : SIMULATION (exécution : voir docs/FIRST-DEPLOY.md)
	@./run.sh playbooks/storage.yml -i inventory/qual.yml $(ARGS)

.PHONY: deploy-qual
deploy-qual: ## Déploiement qualification (greenfield, via run.sh)
	@./run.sh playbooks/deploy_satellite.yml -i inventory/qual.yml $(ARGS)

.PHONY: deploy-prod
deploy-prod: ## Déploiement production (greenfield, via run.sh)
	@./run.sh playbooks/deploy_satellite.yml -i inventory/prod.yml $(ARGS)
