#!/usr/bin/env bash
# run.sh, le lanceur du quotidien : il doit transmettre TOUTES les options à
# ansible-playbook, telles quelles (-K en premier lieu : sans sudo sans mot de passe sur la
# cible, c'est le seul moyen d'élévation), et lancer depuis la racine du dépôt quel que soit
# le répertoire d'appel. Il refuse un lancement sans -i et un inventaire (ou un --limit) sans
# aucun hôte : ansible-playbook finirait « no hosts matched » en succès, play vide (constaté
# sur le seed après une modification manuelle de inventory/qual.yml). ansible-playbook est
# remplacé par un faux qui journalise ses
# arguments (%q) et son répertoire : aucun play ne tourne.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"

FAKE="$(mktemp -d /tmp/run_wrapper.XXXXXX)"
trap 'rm -rf "${FAKE}"' EXIT
LOG="${FAKE}/ansible-playbook.log"
cat > "${FAKE}/ansible-playbook" <<'SH'
#!/usr/bin/env bash
{ echo "CWD=$(pwd)"; printf 'ARGS='; printf '%q ' "$@"; echo; } > "${RUN_WRAPPER_LOG}"
SH
chmod +x "${FAKE}/ansible-playbook"
export RUN_WRAPPER_LOG="${LOG}"

fails=0
ok() { echo "OK  : $*"; }
ko() { echo "KO  : $*"; fails=$((fails + 1)); }

# 1. Options supplémentaires transmises à l'identique, y compris -K et une valeur à espaces,
#    depuis un autre répertoire que la racine.
rm -f "${LOG}"
( cd /tmp && PATH="${FAKE}:${PATH}" "${REPO_ROOT}/run.sh" playbooks/preflight.yml -i inventory/qual.yml \
    -K --check -e 'x=a b' -vv ) >/dev/null 2>&1; rc=$?
want="ARGS=$(printf '%q ' playbooks/preflight.yml -i inventory/qual.yml -K --check -e 'x=a b' -vv)"
if [[ ${rc} -eq 0 ]] && grep -qxF "${want}" "${LOG}" 2>/dev/null; then
  ok "options transmises telles quelles à ansible-playbook (-K, --check, -e à espaces, -vv)"
else
  ko "options non transmises à l'identique (rc=${rc})"; cat "${LOG}" 2>/dev/null
fi
if grep -qxF "CWD=${REPO_ROOT}" "${LOG}" 2>/dev/null; then
  ok "ansible-playbook lancé depuis la racine du dépôt (appel depuis /tmp)"
else
  ko "répertoire de lancement ≠ racine"; cat "${LOG}" 2>/dev/null
fi

# 2. Refus AVANT ansible-playbook (le faux n'est jamais appelé).
refused() {  # desc  motif  -- <args run.sh>
  local desc="$1" pat="$2"; shift 2
  rm -f "${LOG}"
  local out rc; out="$(PATH="${FAKE}:${PATH}" ./run.sh "$@" 2>&1)"; rc=$?
  if [[ ${rc} -ne 0 && ! -e "${LOG}" ]] && grep -qF -- "${pat}" <<<"${out}"; then
    ok "refus : ${desc}"
  else
    ko "${desc} — rc=${rc}, ansible-playbook $( [[ -e ${LOG} ]] && echo APPELÉ || echo 'non appelé'), motif « ${pat} » $(grep -qF -- "${pat}" <<<"${out}" && echo présent || echo absent)"
    sed 's/^/      /' <<<"${out}" | head -5
  fi
}
INV="${FAKE}/inv"
mkdir -p "${INV}"
cp -r inventory/. "${INV}/"
# L'accident constaté : contenu remplacé à la main, plus aucun hôte sous le groupe.
printf -- '---\nall:\n  children:\n    satellite_qual:\n      hosts:\n' > "${INV}/emptied.yml"
refused "sans -i" "inventaire non désigné" playbooks/preflight.yml -K
refused "inventaire sans aucun hôte (modifié à la main)" "aucun hôte dans l'inventaire" \
  playbooks/preflight.yml -i "${INV}/emptied.yml" -K
refused "inventaire inexistant" "aucun hôte dans l'inventaire" \
  playbooks/preflight.yml -i "${INV}/absent.yml"
refused "--limit qui ne désigne aucun hôte" "aucun hôte dans l'inventaire" \
  playbooks/preflight.yml -i inventory/qual.yml --limit satellite-prod

# 3. Formes d'options acceptées (-i=, -i collé, --inventory=, -l collé) : le faux est appelé.
for form in "--inventory=inventory/qual.yml" "-iinventory/qual.yml"; do
  rm -f "${LOG}"
  PATH="${FAKE}:${PATH}" ./run.sh playbooks/preflight.yml "${form}" -lsatellite-qual >/dev/null 2>&1; rc=$?
  [[ ${rc} -eq 0 && -e "${LOG}" ]] && ok "inventaire désigné par « ${form} » (+ -l collé) : accepté" \
    || ko "forme « ${form} » refusée à tort (rc=${rc})"
done

# 4. Le comptage ne lit pas les group_vars : un vault CHIFFRÉ, sans mot de passe fourni, ne
#    doit pas bloquer run.sh (sur le seed, vault.yml est chiffré ; le mot de passe n'est
#    demandé qu'à ansible-playbook).
echo 'vault_rhsm_activation_key: "factice"' > "${INV}/group_vars/satellite_qual/vault.yml"
echo "mot-de-passe-de-test" > "${FAKE}/vaultpw"
ansible-vault encrypt --vault-password-file "${FAKE}/vaultpw" "${INV}/group_vars/satellite_qual/vault.yml" >/dev/null 2>&1
rm -f "${LOG}"
grep -q '^\$ANSIBLE_VAULT' "${INV}/group_vars/satellite_qual/vault.yml" \
  && PATH="${FAKE}:${PATH}" ./run.sh playbooks/preflight.yml -i "${INV}/qual.yml" >/dev/null 2>&1; rc=$?
[[ ${rc} -eq 0 && -e "${LOG}" ]] && ok "vault chiffré sans mot de passe : comptage des hôtes sans déchiffrement" \
  || ko "vault chiffré : run.sh bloque avant ansible-playbook (rc=${rc})"

# 5. inventory/{prod,qual}.yml portent l'avertissement « ne pas modifier » en tête.
for env in prod qual; do
  sed -n 2p "inventory/${env}.yml" | grep -qF "NE PAS MODIFIER : les valeurs du site vont dans group_vars/satellite_${env}/99-site.yml" \
    && ok "inventory/${env}.yml : avertissement en tête" || ko "inventory/${env}.yml : avertissement absent en tête"
done

echo
if [[ ${fails} -eq 0 ]]; then echo "TOUS LES CAS OK"; else echo "${fails} cas en échec"; fi
exit $(( fails > 0 ))
