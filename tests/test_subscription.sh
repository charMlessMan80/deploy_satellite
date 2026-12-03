#!/usr/bin/env bash
# Test du rôle subscription, hors ligne (subscription-manager est stubé).
#   positif : register + activation des 4 repos EXACTS + statut OK -> succès
#   négatif : subscription-manager status en échec (rc=1) -> le rôle DOIT s'arrêter
# Le register réel, le dnf update et le reboot ne sont PAS couverts (gardés par simulate).
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"

CONTAINER="tests/inventory/container.yml"
LOG="tests/stubs/subscription-manager.log"
STATUS_RC="tests/stubs/.sm_status_rc"

# Les 4 repos attendus, lus depuis les defaults du rôle (source de vérité unique).
REPOS=(
  rhel-9-for-x86_64-baseos-rpms
  rhel-9-for-x86_64-appstream-rpms
  satellite-6.19-for-rhel-9-x86_64-rpms
  satellite-maintenance-6.19-for-rhel-9-x86_64-rpms
)

PROBE="$(mktemp /tmp/subscription_probe.XXXXXX.yml)"
trap 'rm -f "${PROBE}" "${STATUS_RC}" tests/stubs/.sm_identity_rc tests/stubs/.sm_enabled' EXIT
cat > "${PROBE}" <<'EOF'
- hosts: satellite_test
  gather_facts: false
  become: false
  roles:
    - subscription
EOF

fails=0
rm -f "${LOG}" "${STATUS_RC}"

# ---- cas positif ----
out="$(ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local 2>&1)"; rc=$?
if [[ ${rc} -eq 0 ]]; then
  echo "OK  (succès attendu) : register + repos + statut"
else
  echo "KO  : cas positif — rc=${rc}"; tail -n 8 <<<"${out}"; fails=$((fails + 1))
fi

# register construit avec --org et --activationkey
if grep -qE 'register .*--org .* --activationkey ' "${LOG}" 2>/dev/null; then
  echo "OK  : register appelé avec --org/--activationkey"
else
  echo "KO  : ligne register inattendue"; fails=$((fails + 1))
fi

# les 4 repos EXACTS activés (c'est le contrôle qui compte)
for r in "${REPOS[@]}"; do
  if grep -qF -- "--enable ${r}" "${LOG}" 2>/dev/null; then
    echo "OK  : repo activé ${r}"
  else
    echo "KO  : repo manquant dans la ligne repos : ${r}"; fails=$((fails + 1))
  fi
done

# aucun repo INATTENDU activé (exactement les 4)
enabled_count="$(grep -oE -- '--enable [a-z0-9._-]+' "${LOG}" 2>/dev/null | sort -u | wc -l)"
if [[ "${enabled_count}" -eq "${#REPOS[@]}" ]]; then
  echo "OK  : exactement ${#REPOS[@]} repos activés, aucun de plus"
else
  echo "KO  : ${enabled_count} repos activés au lieu de ${#REPOS[@]}"; fails=$((fails + 1))
fi

# ---- idempotence : cible déjà enregistrée, 4 repos déjà actifs -> changed=0 ----
#      (état réel après la préparation du serveur ; secrets RHSM non fournis : inutiles)
echo 0 > tests/stubs/.sm_identity_rc; printf '%s\n' "${REPOS[@]}" > tests/stubs/.sm_enabled
rm -f "${LOG}"
out="$(ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local \
  -e "rhsm_activation_key=''" -e "rhsm_org_id=''" 2>&1)"; rc=$?
chg="$(sed -n 's/.*satellite-test *:.* changed=\([0-9]*\).*/\1/p' <<<"${out}" | tail -1)"
if [[ ${rc} -eq 0 && "${chg}" == "0" ]] && ! grep -qE ' (register|repos --disable)' "${LOG}"; then
  echo "OK  : re-application isolée sur cible enregistrée : changed=0, ni register ni repos"
else
  echo "KO  : subscription non idempotent (rc=${rc}, changed=${chg})"; fails=$((fails + 1))
fi
rm -f tests/stubs/.sm_identity_rc tests/stubs/.sm_enabled

# ---- cible NON enregistrée sans clé d'activation -> refus explicite avant register ----
rm -f "${LOG}"
out="$(ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local -e "rhsm_activation_key=''" 2>&1)"; rc=$?
if [[ ${rc} -ne 0 ]] && grep -qF "obligatoires pour l'enregistrer" <<<"${out}" && ! grep -q ' register' "${LOG}"; then
  echo "OK  (échec attendu) : cible non enregistrée sans clé -> refus, aucun register"
else
  echo "KO  : register tenté sans clé (rc=${rc})"; fails=$((fails + 1))
fi

# ---- cas négatif : statut non conforme -> arrêt ----
echo 1 > "${STATUS_RC}"
out="$(ansible-playbook "${PROBE}" -i "${CONTAINER}" -e ansible_connection=local 2>&1)"; rc=$?
rm -f "${STATUS_RC}"
if [[ ${rc} -ne 0 ]]; then
  echo "OK  (échec attendu) : subscription-manager status rc=1 arrête le rôle"
else
  echo "KO  : le rôle a continué malgré un statut non conforme"; fails=$((fails + 1))
fi

echo
if [[ ${fails} -eq 0 ]]; then echo "TOUS LES CAS OK"; else echo "${fails} cas en échec"; fi
exit $(( fails > 0 ))
