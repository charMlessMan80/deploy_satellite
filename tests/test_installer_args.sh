#!/usr/bin/env bash
# LE test qui compte le plus du dépôt : la ligne satellite-installer construite est-elle
# exactement la bonne, pour prod ET qual ? On teste ce qui doit être PRÉSENT (9 options
# d'archi + tuning) ET ce qui doit être ABSENT (DHCP/DNS gérés, Puppet activé) — une option
# de trop est aussi grave qu'une manquante. Plus l'idempotence et l'échec bloquant.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"

CONTAINER="tests/inventory/container.yml"
LOG="tests/stubs/satellite-installer.log"
RC_FILE="tests/stubs/.si_rc"
ANSWERS="/tmp/satellite-answers-test.yaml"

REQUIRED=(
  "--foreman-proxy-dns false"
  "--foreman-proxy-dhcp false"
  "--foreman-proxy-tftp true"
  "--foreman-proxy-httpboot true"
  "--foreman-proxy-puppet false"
  "--foreman-proxy-puppetca false"
  "--foreman-proxy-plugin-remote-execution-script-mode pull-mqtt"
  "--enable-foreman-plugin-discovery"
  "--foreman-proxy-bmc true"
  "--tuning default"
)
# Ce qui ne doit JAMAIS apparaître : proxy DHCP/DNS activés, Puppet activé.
FORBIDDEN=(
  "--foreman-proxy-dhcp true"
  "--foreman-proxy-dns true"
  "--foreman-proxy-puppet true"
  "--foreman-proxy-puppetca true"
  "--enable-foreman-plugin-puppet"
)

PROBE="$(mktemp /tmp/installer_probe.XXXXXX.yml)"
trap 'rm -f "${PROBE}" "${RC_FILE}" "${ANSWERS}"' EXIT
cat > "${PROBE}" <<'EOF'
- hosts: satellite_test
  gather_facts: false
  become: false
  roles:
    - satellite_installer
EOF

fails=0

check_env() {  # env_name
  local env="$1"
  rm -f "${LOG}" "${ANSWERS}"
  ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local -e "env_name=${env}" \
    >/dev/null 2>&1
  # --noop systématique
  if grep -qF -- "--noop" "${LOG}" 2>/dev/null; then
    echo "OK  [${env}] : dry-run --noop exécuté"
  else
    echo "KO  [${env}] : pas de --noop"; fails=$((fails + 1))
  fi
  # présences
  local p
  for p in "${REQUIRED[@]}"; do
    if grep -qF -- "${p}" "${LOG}" 2>/dev/null; then :; else
      echo "KO  [${env}] : option requise absente → ${p}"; fails=$((fails + 1))
    fi
  done
  # absences
  for p in "${FORBIDDEN[@]}"; do
    if grep -qF -- "${p}" "${LOG}" 2>/dev/null; then
      echo "KO  [${env}] : option INTERDITE présente → ${p}"; fails=$((fails + 1))
    fi
  done
  # noop et run réel construits pareil : deux lignes, mêmes options d'archi
  local noop_lines run_lines
  noop_lines="$(grep -c -- "--noop" "${LOG}" 2>/dev/null || echo 0)"
  run_lines="$(grep -c "satellite-installer " "${LOG}" 2>/dev/null || echo 0)"
  if [[ "${noop_lines}" -eq 1 && "${run_lines}" -eq 2 ]]; then
    echo "OK  [${env}] : 1 dry-run + 1 run réel (ligne unique partagée)"
  else
    echo "KO  [${env}] : ${run_lines} invocations / ${noop_lines} noop (attendu 2 / 1)"; fails=$((fails + 1))
  fi
  [[ ${fails} -eq 0 ]] && echo "OK  [${env}] : toutes les options conformes"
}

check_env prod
check_env qual

# ---- idempotence : answers présent -> installer NON relancé ----
rm -f "${LOG}"
: > "${ANSWERS}"   # simule une install déjà faite
ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local >/dev/null 2>&1
if [[ ! -s "${LOG}" ]]; then
  echo "OK  : idempotence — installer non relancé quand answers existe"
else
  echo "KO  : installer relancé malgré answers présent"; cat "${LOG}"; fails=$((fails + 1))
fi
rm -f "${ANSWERS}"

# ---- échec bloquant : satellite-installer rc=1 -> le rôle s'arrête ----
rm -f "${LOG}" "${ANSWERS}"
echo 1 > "${RC_FILE}"
ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local >/dev/null 2>&1; rc=$?
rm -f "${RC_FILE}"
if [[ ${rc} -ne 0 ]]; then
  echo "OK  (échec attendu) : satellite-installer rc=1 arrête le rôle"
else
  echo "KO  : le rôle a continué malgré satellite-installer en échec"; fails=$((fails + 1))
fi

echo
if [[ ${fails} -eq 0 ]]; then echo "TOUS LES CAS OK"; else echo "${fails} cas en échec"; fi
exit $(( fails > 0 ))
