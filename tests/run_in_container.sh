#!/usr/bin/env bash
# Lance le harnais DANS le conteneur AlmaLinux 9 / ansible-core 2.14 (Containerfile).
#   bash tests/run_in_container.sh                    -> toutes les suites (tests/run_all.sh)
#   bash tests/run_in_container.sh tests/test_x.sh    -> une suite (après génération des certs)
#
# Le dépôt est monté en /repo. `--security-opt label=disable` plutôt que `:Z` : `:Z`
# réétiquetterait SELinux le checkout du poste ; on préfère ne rien modifier côté hôte.
# Conteneur jetable (--rm) : ce que les rôles y modifient disparaît avec lui.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE="localhost/satellite-deploy-test:ansible-2.14"
ENGINE="${CONTAINER_ENGINE:-podman}"

command -v "${ENGINE}" >/dev/null 2>&1 || { echo "MANQUANT : ${ENGINE}" >&2; exit 2; }

# Build incrémental (cache) : rapide si le Containerfile n'a pas changé.
"${ENGINE}" build -q -t "${IMAGE}" -f "${REPO_ROOT}/Containerfile" "${REPO_ROOT}" >/dev/null

if [[ $# -eq 0 ]]; then
  cmd=(bash tests/run_all.sh)
else
  cmd=(bash -c 'bash tests/gen_test_certs.sh >/dev/null && for s in "$@"; do bash "$s" || exit 1; done' _ "$@")
fi

# Identité de la « VM » simulée : FQDN et alias de test résolus par la vraie libc
# (--hostname, --add-host ; l'ordre fixe le PTR de 10.99.0.10 sur le FQDN), un alias
# « ailleurs » pour le cas négatif, et une locale UTF-8 (prérequis de l'installer).
exec "${ENGINE}" run --rm --security-opt label=disable \
  --hostname test-satellite.invalid \
  --add-host test-satellite.invalid:10.99.0.10 \
  --add-host alias-satellite.invalid:10.99.0.10 \
  --add-host elsewhere-alias.invalid:10.99.0.99 \
  --env LANG=C.UTF-8 \
  -v "${REPO_ROOT}:/repo" -w /repo "${IMAGE}" "${cmd[@]}"
