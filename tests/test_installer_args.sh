#!/usr/bin/env bash
# LE test qui compte le plus du dépôt : la ligne satellite-installer construite est-elle
# exactement la bonne, pour prod ET qual ? On teste ce qui doit être PRÉSENT (9 options
# d'archi + tuning) ET ce qui doit être ABSENT (DHCP/DNS gérés, Puppet activé) — une option
# de trop est aussi grave qu'une manquante. Plus l'idempotence et l'échec bloquant, et le
# mot de passe admin : JETABLE pour l'installer, puis le VRAI (faux HPAM) posé par l'API
# (faux Foreman HTTPS, tests/fixtures/fake_foreman.py), jamais affiché.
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
PASSFILE="tests/stubs/.foreman_admin_password"   # mot de passe courant du faux Foreman
REAL_PW="Fake-Real-Admin-108"                    # secret admin du faux HPAM
API=(-e "_satellite_api=https://localhost:18444")

source tests/lib/fake_hpam.sh
source tests/lib/vm.sh
trust_test_root >/dev/null   # le faux Foreman présente un certificat de la PKI de test
FLOG="$(mktemp /tmp/fake_foreman.XXXXXX.log)"
python3 tests/fixtures/fake_foreman.py 18444 tests/certs/foreman/chain.crt tests/certs/foreman/server.key \
  "${PASSFILE}" "${FLOG}" &
FOREMAN_PID=$!
start_fake_hpam
for _ in $(seq 50); do (exec 3<>/dev/tcp/127.0.0.1/18444) 2>/dev/null && break; sleep 0.1; done

# Répertoire de scénarios neuf, avec le satellite-answers.yaml que le RPM livre (0600 root).
fresh_scen() {
  rm -rf "${SCEN}"; mkdir -p "${SCEN}"
  : > "${SCEN}/satellite-answers.yaml"; chmod 0600 "${SCEN}/satellite-answers.yaml"
  rm -f "${PASSFILE}"; : > "${FLOG}"
}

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
trap 'kill "${FOREMAN_PID}" 2>/dev/null; stop_fake_hpam; rm -f "${PROBE}" "${RC_FILE}" "${KRC_FILE}" "${PASSFILE}" "${FLOG}"; rm -rf "${SCEN}"' EXIT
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
  rm -f "${LOG}" "${KLOG}"; fresh_scen
  ansible-playbook "${PROBE}" -i "${CONTAINER}" "${API[@]}" -e ansible_connection=local -e "env_name=${env}" \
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

# ---- idempotence : .installed présent, vrai mot de passe déjà en place -> rien ----
rm -f "${LOG}"; fresh_scen; printf '%s' "${REAL_PW}" > "${PASSFILE}"
: > "${SCEN}/.installed"; ln -s satellite.yaml "${SCEN}/last_scenario.yaml"   # run réussi simulé
ansible-playbook "${PROBE}" -i "${CONTAINER}" "${API[@]}" -e ansible_connection=local >/dev/null 2>&1; rc=$?
if [[ ${rc} -eq 0 && ! -s "${LOG}" ]]; then
  echo "OK  : idempotence — installer non relancé quand .installed existe"
else
  echo "KO  : installer relancé (ou rôle en échec rc=${rc}) malgré .installed"; cat "${LOG}" 2>/dev/null; fails=$((fails + 1))
fi

# ---- run réel interrompu : last_scenario.yaml sans .installed -> refus explicite ----
rm -f "${LOG}"; fresh_scen
ln -s satellite.yaml "${SCEN}/last_scenario.yaml"
out="$(ansible-playbook "${PROBE}" -i "${CONTAINER}" "${API[@]}" -e ansible_connection=local 2>&1)"; rc=$?
if [[ ${rc} -ne 0 && ! -s "${LOG}" ]] && grep -qF "a commencé puis échoué" <<<"${out}"; then
  echo "OK  (échec attendu) : run réel interrompu -> refus, installer non relancé"
else
  echo "KO  : run interrompu non détecté (rc=${rc})"; fails=$((fails + 1))
fi

# ---- satellite-answers.yaml SEUL (livré par le RPM) -> l'installer TOURNE ----
rm -f "${LOG}"; fresh_scen
: > "${SCEN}/satellite-answers.yaml"
ansible-playbook "${PROBE}" -i "${CONTAINER}" "${API[@]}" -e ansible_connection=local >/dev/null 2>&1; rc=$?
if [[ ${rc} -eq 0 ]] && [[ "$(grep -c "satellite-installer " "${LOG}" 2>/dev/null)" -eq 2 ]]; then
  echo "OK  : satellite-answers.yaml seul ne fait PAS sauter l'installer"
else
  echo "KO  : installer sauté (ou en échec rc=${rc}) avec satellite-answers.yaml seul"; fails=$((fails + 1))
fi

# ---- échec bloquant : satellite-installer rc=1 -> le rôle s'arrête ----
rm -f "${LOG}"; fresh_scen
echo 1 > "${RC_FILE}"
ansible-playbook "${PROBE}" -i "${CONTAINER}" "${API[@]}" -e ansible_connection=local >/dev/null 2>&1; rc=$?
rm -f "${RC_FILE}"
if [[ ${rc} -ne 0 ]]; then
  echo "OK  (échec attendu) : satellite-installer rc=1 arrête le rôle"
else
  echo "KO  : le rôle a continué malgré satellite-installer en échec"; fails=$((fails + 1))
fi

# ---- katello-certs-check rc=1 -> arrêt AVANT tout appel à satellite-installer ----
rm -f "${LOG}" "${KLOG}"; fresh_scen
echo 1 > "${KRC_FILE}"
ansible-playbook "${PROBE}" -i "${CONTAINER}" "${API[@]}" -e ansible_connection=local >/dev/null 2>&1; rc=$?
rm -f "${KRC_FILE}"
if [[ ${rc} -ne 0 && ! -s "${LOG}" ]]; then
  echo "OK  (échec attendu) : katello-certs-check rc=1 -> installer jamais appelé (ni --noop)"
else
  echo "KO  : installer appelé malgré katello-certs-check en échec (rc=${rc})"; fails=$((fails + 1))
fi

# ---- discovery derrière une variable : false -> option absente ----
rm -f "${LOG}"; fresh_scen
ansible-playbook "${PROBE}" -i "${CONTAINER}" "${API[@]}" -e ansible_connection=local \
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

# ---- mot de passe admin : jetable pour l'installer, réel posé par l'API ----
rm -f "${LOG}"; fresh_scen
out="$(ansible-playbook "${PROBE}" -i "${CONTAINER}" "${API[@]}" -vvv 2>&1)"; rc=$?
throwaway="$(sed -n 's/.* --foreman-initial-admin-password \([A-Za-z0-9]*\) .*/\1/p' "${LOG}" | tail -1)"
if [[ ${rc} -eq 0 && ${#throwaway} -eq 40 && "${throwaway}" != "${REAL_PW}" ]]; then
  echo "OK  : installer appelé avec un mot de passe JETABLE aléatoire (40 car.), pas le vrai"
else echo "KO  : mot de passe passé à l'installer inattendu (rc=${rc}, longueur ${#throwaway})"; fails=$((fails + 1)); fi
if [[ "$(cat "${PASSFILE}" 2>/dev/null)" == "${REAL_PW}" ]] && grep -q '^PUT /api/users/4 200$' "${FLOG}"; then
  echo "OK  : vrai mot de passe (HPAM) posé par PUT /api/users/4 (corps HTTPS)"
else echo "KO  : vrai mot de passe non posé"; cat "${FLOG}"; fails=$((fails + 1)); fi
grep -qF "mot de passe HPAM actif, mot de passe jetable invalide" <<<"${out}" \
  && echo "OK  : vérifié par connexion : réel accepté, jetable refusé" \
  || { echo "KO  : vérification de connexion absente"; fails=$((fails + 1)); }
if grep -qF -e "${REAL_PW}" -e "${throwaway:-@@aucun@@}" <<<"${out}"; then
  echo "KO  : mot de passe réel ou jetable dans la sortie -vvv"; fails=$((fails + 1))
else echo "OK  : ni le mot de passe réel ni le jetable dans la sortie -vvv"; fi

# ---- .installed présent mais mot de passe admin inconnu -> échec explicite, rien modifié ----
rm -f "${LOG}"; fresh_scen; printf 'autre-mot-de-passe' > "${PASSFILE}"
: > "${SCEN}/.installed"; ln -s satellite.yaml "${SCEN}/last_scenario.yaml"
out="$(ansible-playbook "${PROBE}" -i "${CONTAINER}" "${API[@]}" 2>&1)"; rc=$?
if [[ ${rc} -ne 0 ]] && grep -qF "Réinitialise à la main" <<<"${out}" && ! grep -q '^PUT' "${FLOG}"; then
  echo "OK  (échec attendu) : mot de passe admin inconnu -> message de réinitialisation, aucun PUT"
else echo "KO  : mot de passe admin inconnu mal géré (rc=${rc})"; fails=$((fails + 1)); fi

# ---- fichier de réponses : 0644 puis absent -> refus ----
rm -f "${LOG}"; fresh_scen; chmod 0644 "${SCEN}/satellite-answers.yaml"
out="$(ansible-playbook "${PROBE}" -i "${CONTAINER}" "${API[@]}" 2>&1)"; rc=$?
[[ ${rc} -ne 0 ]] && grep -qF "root 0644, attendu root 0600" <<<"${out}" \
  && echo "OK  (échec attendu) : satellite-answers.yaml en 0644 refusé" \
  || { echo "KO  : satellite-answers.yaml en 0644 accepté (rc=${rc})"; fails=$((fails + 1)); }
rm -f "${LOG}"; fresh_scen; rm -f "${SCEN}/satellite-answers.yaml"
out="$(ansible-playbook "${PROBE}" -i "${CONTAINER}" "${API[@]}" 2>&1)"; rc=$?
[[ ${rc} -ne 0 ]] && grep -qF "satellite-answers.yaml : absent" <<<"${out}" \
  && echo "OK  (échec attendu) : satellite-answers.yaml absent refusé" \
  || { echo "KO  : satellite-answers.yaml absent accepté (rc=${rc})"; fails=$((fails + 1)); }

echo
if [[ ${fails} -eq 0 ]]; then echo "TOUS LES CAS OK"; else echo "${fails} cas en échec"; fi
exit $(( fails > 0 ))
