#!/usr/bin/env bash
# Test du rôle certificates, entièrement hors ligne (katello-certs-check est stubé).
#   positif : pose des certs + katello-certs-check OK -> succès, chemins exposés
#   négatif : katello-certs-check en échec (rc=1) -> le rôle DOIT s'arrêter
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"

CONTAINER="tests/inventory/container.yml"
STUB_LOG="tests/stubs/katello-certs-check.log"
RC_FILE="tests/stubs/.katello_rc"
DEST="/tmp/satellite-certs-test"

if [[ ! -d "${REPO_ROOT}/tests/certs/test" ]]; then
  echo "Certs de test absents — lance d'abord : make test-certs" >&2
  exit 2
fi

PROBE="$(mktemp /tmp/certificates_probe.XXXXXX.yml)"
trap 'rm -f "${PROBE}" "${RC_FILE}"; rm -rf "${DEST}"' EXIT
cat > "${PROBE}" <<'EOF'
- hosts: satellite_test
  gather_facts: false
  become: false
  roles:
    - certificates
EOF

fails=0
rm -f "${STUB_LOG}" "${RC_FILE}"; rm -rf "${DEST}"

# ---- cas positif ----
out="$(ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local \
  -e certs_owner="$(id -un)" -e certs_group="$(id -gn)" 2>&1)"; rc=$?
if [[ ${rc} -eq 0 ]]; then
  echo "OK  (succès attendu) : pose + katello-certs-check OK"
else
  echo "KO  : cas positif — rc=${rc}"; tail -n 6 <<<"${out}"; fails=$((fails + 1))
fi
# la bonne ligne a-t-elle été construite ?
if grep -qF -- "-c ${DEST}/server.crt -k ${DEST}/server.key -b ${DEST}/ca-bundle.crt" "${STUB_LOG}" 2>/dev/null; then
  echo "OK  : katello-certs-check appelé avec -c/-k/-b attendus"
else
  echo "KO  : ligne katello-certs-check inattendue"; cat "${STUB_LOG}" 2>/dev/null; fails=$((fails + 1))
fi
# les fichiers ont-ils été posés en 0600 ?
if [[ -f "${DEST}/server.key" ]] && [[ "$(stat -c '%a' "${DEST}/server.key")" == "600" ]]; then
  echo "OK  : server.key posé en 0600"
else
  echo "KO  : server.key absent ou mauvais mode"; fails=$((fails + 1))
fi

# ---- cas négatif : katello-certs-check échoue -> le rôle s'arrête ----
echo 1 > "${RC_FILE}"
out="$(ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local \
  -e certs_owner="$(id -un)" -e certs_group="$(id -gn)" 2>&1)"; rc=$?
rm -f "${RC_FILE}"
if [[ ${rc} -ne 0 ]]; then
  echo "OK  (échec attendu) : katello-certs-check rc=1 arrête le rôle"
else
  echo "KO  : le rôle a continué malgré katello-certs-check en échec"; fails=$((fails + 1))
fi

echo
if [[ ${fails} -eq 0 ]]; then echo "TOUS LES CAS OK"; else echo "${fails} cas en échec"; fi
exit $(( fails > 0 ))
