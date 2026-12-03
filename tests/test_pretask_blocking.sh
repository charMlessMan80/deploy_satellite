#!/usr/bin/env bash
# Prouve que preflight en pre_tasks (via import_role) + any_errors_fatal BLOQUE réellement
# la section roles:. --list-tasks montre l'ordre, pas la propagation de l'échec — ici on
# l'exécute. C'est un garde-fou de sécurité : si preflight échoue mais qu'un rôle mute la
# machine, on touche une cible qui n'aurait pas dû l'être.
#
# Structure IDENTIQUE à deploy_satellite.yml (import_role preflight en pre_tasks +
# any_errors_fatal), mais les vrais rôles sont remplacés par un marqueur inoffensif : on
# prouve le MÉCANISME sans risquer de muter le poste (os_prep ne tourne jamais ici).
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"
# preflight (roles/) + deploy_marker (tests/roles/) doivent être trouvables.
export ANSIBLE_ROLES_PATH="${REPO_ROOT}/roles:${REPO_ROOT}/tests/roles"

CONTAINER="tests/inventory/container.yml"
SENTINEL="/tmp/deploy_marker_ran"

# Le preflight lit le mot de passe du PFX dans HPAM : faux serveur requis.
source tests/lib/fake_hpam.sh
source tests/lib/vm.sh
trust_test_root >/dev/null
PROBE="$(mktemp /tmp/blocking_probe.XXXXXX.yml)"
trap 'stop_fake_hpam; rm -f "${PROBE}" "${SENTINEL}"' EXIT
start_fake_hpam
cat > "${PROBE}" <<'EOF'
- hosts: satellite_test
  gather_facts: false
  become: false
  any_errors_fatal: true
  pre_tasks:
    - name: "Pré-vol bloquant (import_role, comme deploy_satellite.yml)"
      ansible.builtin.import_role:
        name: preflight
  roles:
    - deploy_marker
EOF

fails=0

# 1) preflight ÉCHOUE (placeholder <<X>> injecté) -> le marqueur NE DOIT PAS tourner
rm -f "${SENTINEL}"
ansible-playbook "${PROBE}" -e "${VM_FACTS}" -i "${CONTAINER}" -e ansible_connection=local \
  -e "satellite_initial_organization=<<X>>" >/dev/null 2>&1
rc=$?
if [[ ${rc} -ne 0 && ! -e "${SENTINEL}" ]]; then
  echo "OK  : preflight en échec -> AUCUN rôle ne tourne (sentinelle absente)"
else
  echo "KO  : preflight a échoué (rc=${rc}) mais un rôle a tourné (sentinelle $( [[ -e ${SENTINEL} ]] && echo PRÉSENTE || echo absente ))"
  fails=$((fails + 1))
fi

# 2) contrôle positif : preflight PASSE -> le marqueur tourne (sinon le test ne prouve rien)
rm -f "${SENTINEL}"
ansible-playbook "${PROBE}" -e "${VM_FACTS}" -i "${CONTAINER}" -e ansible_connection=local >/dev/null 2>&1
rc=$?
if [[ ${rc} -eq 0 && -e "${SENTINEL}" ]]; then
  echo "OK  : preflight OK -> le marqueur tourne (le test est significatif)"
else
  echo "KO  : preflight OK (rc=${rc}) mais le marqueur n'a pas tourné"
  fails=$((fails + 1))
fi

echo
if [[ ${fails} -eq 0 ]]; then echo "BLOCAGE pre_tasks PROUVÉ"; else echo "${fails} cas en échec"; fi
exit $(( fails > 0 ))
