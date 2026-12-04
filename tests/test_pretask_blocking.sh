#!/usr/bin/env bash
# Prouve que preflight en pre_tasks (via import_role) + any_errors_fatal BLOQUE réellement
# la section roles:. --list-tasks montre l'ordre, pas la propagation de l'échec — ici on
# l'exécute. C'est un garde-fou de sécurité : si preflight échoue mais qu'un rôle mute la
# machine, on touche une cible qui n'aurait pas dû l'être.
#
# Structure IDENTIQUE à deploy_satellite.yml (import_role preflight en pre_tasks +
# any_errors_fatal), mais les vrais rôles sont remplacés par un marqueur inoffensif : on
# prouve le MÉCANISME sans risquer de muter le poste (os_prep ne tourne jamais ici).
#
# Prouve aussi que l'élévation (check_become) est vérifiée en tête des TROIS vrais playbooks,
# avant la collecte des faits : sans -K, échec immédiat et explicite (stubs sudo-*).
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

# 3) Élévation (check_become) en TÊTE des trois VRAIS playbooks, avant la collecte des faits :
#    sudo qui exige un mot de passe (stub, lancement sans -K) -> échec clair qui dit -K, et
#    ni collecte des faits ni aucune autre tâche.
#    ansible_become_user=daemon : en connexion locale, Ansible SAUTE become quand l'utilisateur
#    courant est déjà l'utilisateur cible (root dans le conteneur) ; sans cela, le stub ne
#    serait jamais appelé et le test passerait pour une mauvaise raison.
BECOME=(-e ansible_become_user=daemon)
for pb in preflight storage deploy_satellite; do
  out="$(ansible-playbook "playbooks/${pb}.yml" -e "${VM_FACTS}" -i "${CONTAINER}" -e ansible_connection=local \
    "${BECOME[@]}" -e ansible_become_exe="${REPO_ROOT}/tests/stubs/sudo-password-required" 2>&1)"; rc=$?
  if [[ ${rc} -ne 0 ]] && grep -qF "Élévation de privilèges impossible sur satellite-test" <<<"${out}" \
     && grep -qF "sudo: a password is required" <<<"${out}" \
     && grep -qF "relance avec -K (--ask-become-pass)" <<<"${out}" \
     && ! grep -qF "TASK [Collecte des faits]" <<<"${out}" \
     && [[ "$(grep -c '^TASK \[' <<<"${out}")" -eq 2 ]]; then
    echo "OK  : playbooks/${pb}.yml sans élévation -> échec en tête, message -K, aucune autre tâche"
  else
    echo "KO  : playbooks/${pb}.yml sans élévation (rc=${rc})"; grep -E '^TASK|msg' <<<"${out}" | head -6
    fails=$((fails + 1))
  fi
done
# 3-bis) Contrôle positif : élévation accordée -> check_become passe, les faits sont collectés.
out="$(ansible-playbook playbooks/preflight.yml -v -e "${VM_FACTS}" -i "${CONTAINER}" -e ansible_connection=local \
  "${BECOME[@]}" -e ansible_become_exe="${REPO_ROOT}/tests/stubs/sudo-ok" 2>&1)"
if grep -qF "Élévation de privilèges : OK (root)." <<<"${out}" && grep -qF "TASK [Collecte des faits]" <<<"${out}"; then
  echo "OK  : élévation accordée -> contrôle passé, collecte des faits ensuite (le test est significatif)"
else
  echo "KO  : élévation accordée mais contrôle non passé"; grep -E '^TASK|msg' <<<"${out}" | head -6
  fails=$((fails + 1))
fi

echo
if [[ ${fails} -eq 0 ]]; then echo "BLOCAGE pre_tasks PROUVÉ"; else echo "${fails} cas en échec"; fi
exit $(( fails > 0 ))
