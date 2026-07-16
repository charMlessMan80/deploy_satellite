# Contribuer à satellite-deploy

Index impératif. Il ne réécrit pas la doctrine — il pointe vers elle et pose les règles d'or.
Les sources de vérité restent [CLAUDE.md](CLAUDE.md), [PATTERNS.md](PATTERNS.md),
[tests/README.md](tests/README.md), [docs/FIRST-DEPLOY.md](docs/FIRST-DEPLOY.md).

## La règle d'or

**Tout changement passe `make lint && make test` AVANT commit.** Non négociable. Un rouge n'est
jamais « à corriger plus tard » : c'est la condition d'entrée.

## Les six règles

1. **`make lint && make test` verts** avant chaque commit. `make lint` = yamllint +
   ansible-lint (profil `production`) + syntax-check ; `make test` = les suites obligatoires,
   qui **rougissent** si l'une manque, perd son `+x`, ou n'est pas déclarée dans
   `tests/run_all.sh` (garde-fou bidirectionnel).

2. **Toute variable de commodité de test suit le motif de [PATTERNS.md §1](PATTERNS.md).**
   Verrou qui échoue hors du groupe `satellite_test` **+** une ligne au tableau des instances,
   dans le **même commit**. Un défaut sûr n'est pas une garantie.

3. **Tout nouveau contrôle bloquant a son cas négatif dans le harnais.** Un contrôle dont on
   n'a jamais vu l'échec est un contrôle dont on ne sait pas s'il bloque. Voir les
   `tests/test_*.sh` existants pour le motif (stub + code retour piloté).

4. **Toute option `satellite-installer` ou nom de repo incertain → `# À VÉRIFIER :`, jamais
   inventé.** Ils changent d'une mineure à l'autre. Une option plausible mais périmée passe
   lint, `--check` et le stub — pour échouer sur la VM de prod. Un TODO honnête vaut mieux.

5. **Les assertions de verrou sont les premières tâches d'un rôle** (avant tout `set_fact`,
   dérivation `vars:`, lecture). Voir [PATTERNS.md §5](PATTERNS.md) — un rôle vérifie qu'il a
   le droit de tourner avant de faire quoi que ce soit.

6. **Le playbook complet n'est pas idempotent par conception.** `deploy_satellite.yml` est
   greenfield/one-shot ; un second run échoue volontairement à `preflight/check_pristine`. Ne
   désarme jamais ce contrôle — voir le README (« greenfield one-shot »).

## Périmètre

Ce dépôt **installe** deux Satellite (prod + qual), il ne les **configure** pas (orgs, content
views, activation keys, host groups → autre dépôt / AAP). Une demande hors périmètre se refuse,
elle ne s'implémente pas. Détails dans [CLAUDE.md](CLAUDE.md).

## Avant une vraie VM

Le harnais valide tout **hors ligne**. Ce qu'il ne peut prouver qu'en `simulate` est listé,
ordonné, dans [docs/FIRST-DEPLOY.md](docs/FIRST-DEPLOY.md) — à vérifier à la main sur la
première cible, en **qualif d'abord**.
