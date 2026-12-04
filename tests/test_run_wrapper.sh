#!/usr/bin/env bash
# run.sh, le lanceur du quotidien : il doit transmettre TOUTES les options à
# ansible-playbook, telles quelles (-K en premier lieu : sans sudo sans mot de passe sur la
# cible, c'est le seul moyen d'élévation), et lancer depuis la racine du dépôt quel que soit
# le répertoire d'appel. ansible-playbook est remplacé par un faux qui journalise ses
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

echo
if [[ ${fails} -eq 0 ]]; then echo "TOUS LES CAS OK"; else echo "${fails} cas en échec"; fi
exit $(( fails > 0 ))
