#!/usr/bin/env bash
# Cas NÉGATIFS du preflight. « Un contrôle bloquant dont on n'a jamais vu l'échec est un
# contrôle dont on ne sait pas s'il bloque. » On force chaque condition d'échec couvrable
# hors machine cible et on vérifie que le playbook échoue AVEC le bon message actionnable.
#
# Couverts ici : guard_simulate, check_pristine (3 cas), check_placeholders, check_certificate.
# Non couverts (seed, dns, mounts, selinux/crypto, débit) : cf. tests/README.md, ils
# nécessitent une VM/AD non représentable dans le conteneur de test.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"

CONTAINER="tests/inventory/container.yml"
PROD="inventory/prod.yml"
CERTS_WRONG="${REPO_ROOT}/tests/certs/wrong"

if [[ ! -d "${REPO_ROOT}/tests/certs/test" || ! -d "${CERTS_WRONG}" ]]; then
  echo "Certs de test absents — lance d'abord : make test-certs" >&2
  exit 2
fi

PROBE="$(mktemp /tmp/preflight_probe.XXXXXX.yml)"
FAKE_SCEN="$(mktemp -d /tmp/satellite-scenarios.XXXXXX)"
trap 'rm -f "${PROBE}"; rm -rf "${FAKE_SCEN}"' EXIT

# Probe minimal : exécute le rôle sans become ni facts (les contrôles couvrables n'en
# ont pas besoin ; les autres sont sautés sous simulate).
cat > "${PROBE}" <<'EOF'
- hosts: all
  gather_facts: false
  become: false
  roles:
    - preflight
EOF

fails=0

assert_fail() {  # desc  motif  -- <args ansible-playbook>
  local desc="$1" pat="$2"; shift 2
  local out rc
  out="$(ansible-playbook "${PROBE}" "$@" 2>&1)"; rc=$?
  if [[ ${rc} -ne 0 ]] && grep -qF "${pat}" <<<"${out}"; then
    echo "OK  (échec attendu) : ${desc}"
  else
    echo "KO  : ${desc} — rc=${rc}, motif « ${pat} » absent" >&2
    fails=$((fails + 1))
  fi
}

assert_pass() {  # desc  -- <args ansible-playbook>
  local desc="$1"; shift 1
  local out rc
  out="$(ansible-playbook "${PROBE}" "$@" 2>&1)"; rc=$?
  if [[ ${rc} -eq 0 ]]; then
    echo "OK  (succès attendu) : ${desc}"
  else
    echo "KO  : ${desc} — rc=${rc}" >&2
    tail -n 5 <<<"${out}" >&2
    fails=$((fails + 1))
  fi
}

# a) guard_simulate : simulate=true sur un inventaire réel -> refus absolu
assert_fail "guard_simulate refuse simulate=true sur prod" \
  "simulate=true sur un inventaire réel" \
  -i "${PROD}" -e simulate=true -e ansible_connection=local

# b) check_pristine : marqueurs d'un run réel -> cible non vierge.
#    b1) .installed (run réussi)
rm -rf "${FAKE_SCEN:?}"/* "${FAKE_SCEN}"/.installed
: > "${FAKE_SCEN}/.installed"
assert_fail "check_pristine refuse une cible déjà installée (.installed)" \
  "satellite-installer a déjà tourné" \
  -i "${CONTAINER}" -e ansible_connection=local -e installer_scenarios_dir="${FAKE_SCEN}"
#    b2) last_scenario.yaml seul, lien pendant (run réel commencé puis échoué)
rm -f "${FAKE_SCEN}/.installed"
ln -s "${FAKE_SCEN}/absent.yaml" "${FAKE_SCEN}/last_scenario.yaml"
assert_fail "check_pristine refuse un run réel interrompu (last_scenario.yaml, lien pendant)" \
  "last_scenario.yaml existe" \
  -i "${CONTAINER}" -e ansible_connection=local -e installer_scenarios_dir="${FAKE_SCEN}"
#    b3) satellite-answers.yaml SEUL (livré par le RPM) -> NE bloque PAS
rm -f "${FAKE_SCEN}/last_scenario.yaml"
: > "${FAKE_SCEN}/satellite-answers.yaml"
assert_pass "check_pristine accepte satellite-answers.yaml seul (livré par le RPM)" \
  -i "${CONTAINER}" -e ansible_connection=local -e installer_scenarios_dir="${FAKE_SCEN}"
rm -f "${FAKE_SCEN}/satellite-answers.yaml"

# c) check_placeholders : un <<...>> injecté -> refus
assert_fail "check_placeholders refuse un placeholder non résolu" \
  "placeholder non résolu" \
  -i "${CONTAINER}" -e ansible_connection=local -e "satellite_initial_organization=<<X>>"

# c-bis) check_placeholders couvre AUSSI les secrets du vault (satellite_admin_password)
assert_fail "check_placeholders refuse un secret vault non résolu" \
  "Secret « satellite_admin_password » contient un placeholder" \
  -i "${CONTAINER}" -e ansible_connection=local -e "satellite_admin_password=<<X>>"

# d) check_certificate : mauvais CN/SAN -> refus
assert_fail "check_certificate refuse un cert au mauvais CN/SAN" \
  "ne mentionne pas test-satellite.invalid" \
  -i "${CONTAINER}" -e ansible_connection=local -e certs_src_dir="${CERTS_WRONG}"

# e) organisation / emplacement initiaux vides -> refus
assert_fail "check_installer_inputs refuse une organisation vide" \
  "satellite_initial_organization et satellite_initial_location sont obligatoires" \
  -i "${CONTAINER}" -e ansible_connection=local -e "satellite_initial_organization=''"
assert_fail "check_installer_inputs refuse un emplacement vide (espaces seuls)" \
  "satellite_initial_organization et satellite_initial_location sont obligatoires" \
  -i "${CONTAINER}" -e ansible_connection=local -e '{"satellite_initial_location": "   "}'

# f) libellé définitif affiché, dérivé comme Katello (suites hors [A-Za-z0-9_-] -> « _ »)
out="$(ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local \
  -e '{"satellite_initial_organization": "AB C/D--e"}' 2>&1)"
if grep -qF "Libellé dérivé : « AB_C_D--e »" <<<"${out}"; then
  echo "OK  : libellé dérivé affiché (AB C/D--e -> AB_C_D--e)"
else
  echo "KO  : libellé dérivé absent ou faux" >&2; grep -F "Libellé" <<<"${out}" >&2; fails=$((fails + 1))
fi
out="$(ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local \
  -e '{"satellite_initial_organization": "Société"}' 2>&1)"
if grep -qF "UUID aléatoire" <<<"${out}"; then
  echo "OK  : nom non ASCII -> libellé annoncé comme UUID aléatoire"
else
  echo "KO  : nom non ASCII non signalé" >&2; fails=$((fails + 1))
fi

# Référence : en simulate, tout ce qui est couvrable passe
assert_pass "preflight passe en simulate (happy path)" \
  -i "${CONTAINER}" -e ansible_connection=local

echo
if [[ ${fails} -eq 0 ]]; then
  echo "TOUS LES CAS OK"
else
  echo "${fails} cas en échec"
fi
exit $(( fails > 0 ))
