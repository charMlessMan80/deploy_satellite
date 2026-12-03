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
KLOG="tests/stubs/katello-certs-check.log"
KRC_FILE="tests/stubs/.katello_rc"
DEST="/tmp/satellite-certs-test"   # = certs_dest_dir du double de test
SCEN="/tmp/satellite-scenarios-test"   # = installer_scenarios_dir du double de test

REQUIRED=(
  "--scenario satellite"
  # %q du stub : l'espace échappé prouve que la valeur arrive en un seul argument.
  '--foreman-initial-organization Test\ Org'
  '--foreman-initial-location Test\ Location'
  "--enable-foreman-plugin-discovery"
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
trap 'rm -f "${PROBE}" "${RC_FILE}" "${KRC_FILE}"; rm -rf "${SCEN}"' EXIT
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
  rm -f "${LOG}" "${KLOG}"; rm -rf "${SCEN}"; mkdir -p "${SCEN}"
  ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local -e "env_name=${env}" \
    >/dev/null 2>&1
  # katello-certs-check : appelé (après le paquet), avec -c/-k/-b
  if grep -qF -- "-c ${DEST}/server.crt -k ${DEST}/server.key -b ${DEST}/ca-bundle.crt" "${KLOG}" 2>/dev/null; then
    echo "OK  [${env}] : katello-certs-check appelé avec -c/-k/-b attendus"
  else
    echo "KO  [${env}] : katello-certs-check absent ou ligne inattendue"; fails=$((fails + 1))
  fi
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

# ---- idempotence : .installed présent -> installer NON relancé, rôle vert ----
rm -f "${LOG}"; rm -rf "${SCEN}"; mkdir -p "${SCEN}"
: > "${SCEN}/.installed"; ln -s satellite.yaml "${SCEN}/last_scenario.yaml"   # run réussi simulé
ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local >/dev/null 2>&1; rc=$?
if [[ ${rc} -eq 0 && ! -s "${LOG}" ]]; then
  echo "OK  : idempotence — installer non relancé quand .installed existe"
else
  echo "KO  : installer relancé (ou rôle en échec rc=${rc}) malgré .installed"; cat "${LOG}" 2>/dev/null; fails=$((fails + 1))
fi

# ---- run réel interrompu : last_scenario.yaml sans .installed -> refus explicite ----
rm -f "${LOG}"; rm -rf "${SCEN}"; mkdir -p "${SCEN}"
ln -s satellite.yaml "${SCEN}/last_scenario.yaml"
out="$(ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local 2>&1)"; rc=$?
if [[ ${rc} -ne 0 && ! -s "${LOG}" ]] && grep -qF "a commencé puis échoué" <<<"${out}"; then
  echo "OK  (échec attendu) : run réel interrompu -> refus, installer non relancé"
else
  echo "KO  : run interrompu non détecté (rc=${rc})"; fails=$((fails + 1))
fi

# ---- satellite-answers.yaml SEUL (livré par le RPM) -> l'installer TOURNE ----
rm -f "${LOG}"; rm -rf "${SCEN}"; mkdir -p "${SCEN}"
: > "${SCEN}/satellite-answers.yaml"
ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local >/dev/null 2>&1; rc=$?
if [[ ${rc} -eq 0 ]] && [[ "$(grep -c "satellite-installer " "${LOG}" 2>/dev/null)" -eq 2 ]]; then
  echo "OK  : satellite-answers.yaml seul ne fait PAS sauter l'installer"
else
  echo "KO  : installer sauté (ou en échec rc=${rc}) avec satellite-answers.yaml seul"; fails=$((fails + 1))
fi

# ---- échec bloquant : satellite-installer rc=1 -> le rôle s'arrête ----
rm -f "${LOG}"; rm -rf "${SCEN}"; mkdir -p "${SCEN}"
echo 1 > "${RC_FILE}"
ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local >/dev/null 2>&1; rc=$?
rm -f "${RC_FILE}"
if [[ ${rc} -ne 0 ]]; then
  echo "OK  (échec attendu) : satellite-installer rc=1 arrête le rôle"
else
  echo "KO  : le rôle a continué malgré satellite-installer en échec"; fails=$((fails + 1))
fi

# ---- katello-certs-check rc=1 -> arrêt AVANT tout appel à satellite-installer ----
rm -f "${LOG}" "${KLOG}"; rm -rf "${SCEN}"; mkdir -p "${SCEN}"
echo 1 > "${KRC_FILE}"
ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local >/dev/null 2>&1; rc=$?
rm -f "${KRC_FILE}"
if [[ ${rc} -ne 0 && ! -s "${LOG}" ]]; then
  echo "OK  (échec attendu) : katello-certs-check rc=1 -> installer jamais appelé (ni --noop)"
else
  echo "KO  : installer appelé malgré katello-certs-check en échec (rc=${rc})"; fails=$((fails + 1))
fi

# ---- discovery derrière une variable : false -> option absente ----
rm -f "${LOG}"; rm -rf "${SCEN}"; mkdir -p "${SCEN}"
ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local \
  -e satellite_enable_discovery_plugin=false >/dev/null 2>&1
if [[ -s "${LOG}" ]] && ! grep -qF -- "--enable-foreman-plugin-discovery" "${LOG}"; then
  echo "OK  : satellite_enable_discovery_plugin=false -> option absente"
else
  echo "KO  : option discovery présente malgré la variable à false"; fails=$((fails + 1))
fi

# ---- verrou : satellite_package_install=false refusé hors du harnais ----
PROBE_ALL="$(mktemp /tmp/installer_probe_all.XXXXXX.yml)"
sed 's/^- hosts: satellite_test$/- hosts: all/' "${PROBE}" > "${PROBE_ALL}"
out="$(ansible-playbook "${PROBE_ALL}" -i inventory/qual.yml -e ansible_connection=local \
  -e satellite_package_install=false 2>&1)"; rc=$?
rm -f "${PROBE_ALL}"
if [[ ${rc} -ne 0 ]] && grep -qF "satellite_package_install=false sur un hôte réel" <<<"${out}"; then
  echo "OK  (échec attendu) : satellite_package_install=false refusé sur l'inventaire qual"
else
  echo "KO  : verrou satellite_package_install inopérant (rc=${rc})"; fails=$((fails + 1))
fi

echo
if [[ ${fails} -eq 0 ]]; then echo "TOUS LES CAS OK"; else echo "${fails} cas en échec"; fi
exit $(( fails > 0 ))
