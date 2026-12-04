#!/usr/bin/env bash
# Wrapper d'exécution. Garantit que ansible-playbook tourne DEPUIS LA RACINE du dépôt
# (là où vit ansible.cfg). Ansible ne lit ansible.cfg que dans le CWD ; lancé ailleurs,
# les rôles et chemins relatifs cassent. C'est l'outil que l'on utilise au quotidien.
#
# Usage : ./run.sh playbooks/preflight.yml -i inventory/qual.yml
#         ./run.sh playbooks/deploy_satellite.yml -i inventory/prod.yml
#
# Toute option supplémentaire est transmise TELLE QUELLE à ansible-playbook, en particulier
# -K (--ask-become-pass) quand le compte n'a pas sudo sans mot de passe sur la cible :
#   ./run.sh playbooks/preflight.yml -i inventory/qual.yml -K
#
# On force -i explicitement : aucun inventaire par défaut, pour ne jamais toucher la prod
# par accident. Et on refuse un inventaire (ou un --limit) qui ne désigne AUCUN hôte :
# ansible-playbook termine alors « no hosts matched » en SUCCÈS, sans avoir rien vérifié
# (constaté : inventory/qual.yml modifié à la main, play vide, rc 0).
set -euo pipefail
cd "$(dirname "$0")"   # racine du dépôt = emplacement de ce script

# Inventaires et --limit tels que ansible-playbook les lira (formes séparée, collée, =).
inv=()
lim=()
args=("$@")
for ((n = 0; n < ${#args[@]}; n++)); do
  a="${args[n]}"
  case "${a}" in
    -i | --inventory | --inventory-file) inv+=(-i "${args[n + 1]:-}"); n=$((n + 1)) ;;
    --inventory=* | --inventory-file=*) inv+=(-i "${a#*=}") ;;
    -i?*) inv+=(-i "${a#-i}") ;;
    -l | --limit) lim+=(--limit "${args[n + 1]:-}"); n=$((n + 1)) ;;
    --limit=*) lim+=(--limit "${a#*=}") ;;
    -l?*) lim+=(--limit "${a#-l}") ;;
  esac
done

if [[ ${#inv[@]} -eq 0 ]]; then
  echo "REFUS : inventaire non désigné. Passe -i inventory/qual.yml ou -i inventory/prod.yml" >&2
  echo "        (aucun inventaire par défaut, pour ne jamais toucher la prod par accident)." >&2
  exit 2
fi

# `ansible --list-hosts` ne lit que la STRUCTURE de l'inventaire : pas de group_vars, donc
# pas de vault à déchiffrer (prouvé par tests/test_run_wrapper.sh avec un vault chiffré).
# Un --limit sans correspondance fait sortir ansible en erreur (« no hosts to target ») au
# lieu d'afficher « hosts (0) » : même verdict, aucun hôte.
rc=0
listing="$(ansible all "${inv[@]}" "${lim[@]}" --list-hosts 2>&1)" || rc=$?
count="$(sed -n 's/^ *hosts (\([0-9][0-9]*\)):.*$/\1/p' <<<"${listing}" | head -n 1)"
if [[ ${rc} -ne 0 ]] && grep -qF "no hosts to target" <<<"${listing}"; then
  count=0
elif [[ ${rc} -ne 0 || -z "${count}" ]]; then
  echo "REFUS : inventaire illisible (${inv[*]}${lim[*]:+ ${lim[*]}}) :" >&2
  printf '%s\n' "${listing}" >&2
  exit 2
fi
if [[ "${count}" -eq 0 ]]; then
  echo "REFUS : aucun hôte dans l'inventaire (${inv[*]}${lim[*]:+ ${lim[*]}})." >&2
  echo "        Le play serait vide et se terminerait en succès sans rien faire." >&2
  echo "        inventory/prod.yml et inventory/qual.yml ne se modifient pas : les valeurs du" >&2
  echo "        site vont dans inventory/group_vars/<groupe>/99-site.yml. Vérifie" >&2
  echo "        « git diff inventory/ » (et le --limit éventuel)." >&2
  exit 2
fi

exec ansible-playbook "$@"
