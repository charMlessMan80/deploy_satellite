#!/usr/bin/env bash
# Test du rôle certificates, entièrement hors ligne.
#   positif : pose des certs en 0600 ; katello-certs-check N'EST PLUS appelé ici (il est
#             livré par le paquet satellite et tourne dans satellite_installer)
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"

CONTAINER="tests/inventory/container.yml"
STUB_LOG="tests/stubs/katello-certs-check.log"
DEST="/tmp/satellite-certs-test"

if [[ ! -d "${REPO_ROOT}/tests/certs/test" ]]; then
  echo "Certs de test absents — lance d'abord : make test-certs" >&2
  exit 2
fi

PROBE="$(mktemp /tmp/certificates_probe.XXXXXX.yml)"
trap 'rm -f "${PROBE}"; rm -rf "${DEST}"' EXIT
cat > "${PROBE}" <<'EOF'
- hosts: satellite_test
  gather_facts: false
  become: false
  roles:
    - certificates
EOF

fails=0
rm -f "${STUB_LOG}"; rm -rf "${DEST}"

# ---- cas positif ----
out="$(ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local \
  -e certs_owner="$(id -un)" -e certs_group="$(id -gn)" 2>&1)"; rc=$?
if [[ ${rc} -eq 0 ]]; then
  echo "OK  (succès attendu) : pose des certificats"
else
  echo "KO  : cas positif — rc=${rc}"; tail -n 6 <<<"${out}"; fails=$((fails + 1))
fi
# katello-certs-check ne doit PAS être appelé ici (il n'existe pas avant le paquet)
if [[ ! -s "${STUB_LOG}" ]]; then
  echo "OK  : katello-certs-check non appelé par certificates (il vit après le paquet)"
else
  echo "KO  : certificates appelle encore katello-certs-check"; fails=$((fails + 1))
fi
# les fichiers ont-ils été posés en 0600 ?
if [[ -f "${DEST}/server.key" ]] && [[ "$(stat -c '%a' "${DEST}/server.key")" == "600" ]]; then
  echo "OK  : server.key posé en 0600"
else
  echo "KO  : server.key absent ou mauvais mode"; fails=$((fails + 1))
fi

echo
if [[ ${fails} -eq 0 ]]; then echo "TOUS LES CAS OK"; else echo "${fails} cas en échec"; fi
exit $(( fails > 0 ))
