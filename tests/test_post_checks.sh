#!/usr/bin/env bash
# Test du rôle post_checks, hors ligne (satellite-maintain est stubé). L'API /api/status et
# les ports d'écoute exigent un Satellite réel → non couverts ici (cf. tests/README.md).
#   positif : health check + service status rc=0 -> succès
#   négatif : health check rc=1 -> arrêt ; service status rc=1 -> arrêt
# Un dernier rempart qui passe alors que le Satellite est cassé rendrait tout le dépôt vain,
# donc on prouve que chaque contrôle bloque réellement.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"

CONTAINER="tests/inventory/container.yml"
LOG="tests/stubs/satellite-maintain.log"
HEALTH_RC="tests/stubs/.smaint_health_rc"
SERVICE_RC="tests/stubs/.smaint_service_rc"

PROBE="$(mktemp /tmp/postchecks_probe.XXXXXX.yml)"
trap 'rm -f "${PROBE}" "${HEALTH_RC}" "${SERVICE_RC}"' EXIT
cat > "${PROBE}" <<'EOF'
- hosts: satellite_test
  gather_facts: false
  become: false
  roles:
    - post_checks
EOF

fails=0
rm -f "${LOG}" "${HEALTH_RC}" "${SERVICE_RC}"

# ---- cas positif ----
out="$(ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local 2>&1)"; rc=$?
if [[ ${rc} -eq 0 ]]; then
  echo "OK  (succès attendu) : health check + service status"
else
  echo "KO  : cas positif — rc=${rc}"; tail -n 6 <<<"${out}"; fails=$((fails + 1))
fi
for pat in "health check" "service status"; do
  if grep -qF -- "${pat}" "${LOG}" 2>/dev/null; then
    echo "OK  : satellite-maintain ${pat} appelé"
  else
    echo "KO  : satellite-maintain ${pat} non appelé"; fails=$((fails + 1))
  fi
done

# ---- négatif : health check échoue -> arrêt ----
echo 1 > "${HEALTH_RC}"
ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local >/dev/null 2>&1; rc=$?
rm -f "${HEALTH_RC}"
if [[ ${rc} -ne 0 ]]; then
  echo "OK  (échec attendu) : health check rc=1 arrête le rôle"
else
  echo "KO  : le rôle a continué malgré un health check en échec"; fails=$((fails + 1))
fi

# ---- négatif : service status échoue -> arrêt ----
echo 1 > "${SERVICE_RC}"
ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local >/dev/null 2>&1; rc=$?
rm -f "${SERVICE_RC}"
if [[ ${rc} -ne 0 ]]; then
  echo "OK  (échec attendu) : service status rc=1 arrête le rôle"
else
  echo "KO  : le rôle a continué malgré des services en échec"; fails=$((fails + 1))
fi

echo
if [[ ${fails} -eq 0 ]]; then echo "TOUS LES CAS OK"; else echo "${fails} cas en échec"; fi
exit $(( fails > 0 ))
