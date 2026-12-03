#!/usr/bin/env bash
# Garde-fou anti « chemin de dev figé » — 3e occurrence de la famille « le chemin n'a pas
# suivi le déplacement » (ici : renommage claude_satellite -> deploy_satellite laissé dans
# certs_src_dir / stubs_dir du double de test). Voir PATTERNS.md.
#
# CE QU'IL PROUVE : aucune variable committée (group_vars réels + double de test) ne porte un
# chemin ABSOLU, SAUF les emplacements de la MACHINE CIBLE explicitement allowlistés ci-dessous.
# Un chemin absolu est par nature lié à une machine ; s'il n'est pas une dest-cible connue,
# c'est presque toujours un checkout de dev gelé sur un disque — il ne survit ni au clone ni au
# renommage du dépôt. Le contenu DU DÉPÔT (fixtures, stubs) doit être DÉRIVÉ (inventory_dir),
# jamais écrit en absolu.
#
# Il attrape la FAMILLE, pas l'instance : il ne cherche AUCUN nom de dossier de dev précis
# (pas de grep « claude_satellite »). La seule comparaison de chaînes est l'allowlist des
# destinations-cible ci-dessous ; tout le reste est structurel : « absolu ∧ non-allowlisté =
# ROUGE ». Bannir un nom précis corrigerait la dernière guerre et laisserait passer la forme
# suivante.
#
# Les valeurs dérivées {{ inventory_dir }}/... sont légitimes (ignorées) : elles ne gèlent
# aucun emplacement de disque.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"

# Fichiers de variables scannés : group_vars d'environnement + double de test. Le vrai
# vault.yml est gitignoré (absent) ; on scanne les .example, qui sont committés.
# (Périmètre volontairement limité aux group_vars, comme la règle. Étendre aux role defaults
#  serait un élargissement conscient, pas un oubli.)
mapfile -t FILES < <(find inventory/group_vars tests/inventory/group_vars \
  -type f \( -name '*.yml' -o -name '*.yaml' \) -not -name 'vault.yml' -not -name '99-site.yml' | sort)

# ── ALLOWLIST ────────────────────────────────────────────────────────────────────────────
# Chemins absolus LÉGITIMES = emplacements de la MACHINE CIBLE (seed / RHEL 9 / tmp du
# harnais), pas des checkouts de dépôt. Toute addition ici est un ACTE DÉLIBÉRÉ, comme la
# liste REQUIRED_SUITES de run_all.sh : on affirme « ceci est une dest-cible, pas un dev path ».
# Ajouter une ligne au hasard pour faire taire ce test, c'est réarmer précisément le bug.
ALLOWLIST=(
  /root/certs                                                    # dest certs sur le seed (all)
  /etc/foreman-installer/scenarios.d                             # répertoire fixe de l'installer (all)
  /tmp/satellite-certs-test                                      # dest éphémère du harnais
  /tmp/satellite-scenarios-test                                  # scénarios éphémères du harnais
  /dev/vdtest                                                    # disque FICTIF du harnais (stubs)
)

# ── AUTO-CONTRÔLE DE L'ALLOWLIST ─────────────────────────────────────────────────────────
# L'allowlist est le maillon faible : y glisser /home/<dev>/... « parce que ça ressemble à une
# dest » réarmerait exactement le bug. On vérifie donc l'allowlist ELLE-MÊME — aucune entrée ne
# peut être enracinée dans un répertoire personnel (/home, /Users), là où vivent les checkouts.
# Ce n'est PAS une protection absolue (une dest sous /root ou /data resterait acceptée ; c'est
# structurellement indécidable) : le dernier rempart reste la revue du diff, où ajouter un
# chemin de dev à cette liste saute aux yeux. Le méta-contrôle rend le contournement BRUYANT,
# pas impossible — il faut désormais aussi désarmer ce bloc, ce qui se voit.
for a in "${ALLOWLIST[@]}"; do
  if [[ "${a}" == /home/* || "${a}" == /Users/* ]]; then
    echo "ÉCHEC (auto-contrôle) : l'allowlist contient un chemin en répertoire personnel → ${a}"
    echo "        Une destination de machine cible n'est jamais sous /home ou /Users. Un checkout"
    echo "        de dev glissé dans l'allowlist réarme précisément le bug que ce test attrape."
    exit 1
  fi
done

is_allowed() {
  local p="$1" a
  for a in "${ALLOWLIST[@]}"; do
    [[ "${p}" == "${a}" ]] && return 0
  done
  return 1
}

violations=0
for f in "${FILES[@]}"; do
  n=0
  while IFS= read -r raw; do
    n=$((n + 1))
    line="${raw}"

    # Ligne de commentaire pleine : ignorer.
    [[ "${line}" =~ ^[[:space:]]*# ]] && continue
    # Commentaire en fin de ligne (« <espace># … ») : retirer.
    line="${line%%[[:space:]]#*}"

    # Extraire la VALEUR : « clé: valeur » ou élément de liste « - valeur ».
    if [[ "${line}" =~ ^[[:space:]]*[A-Za-z0-9_]+[[:space:]]*:[[:space:]]*(.*)$ ]]; then
      value="${BASH_REMATCH[1]}"
    elif [[ "${line}" =~ ^[[:space:]]*-[[:space:]]+(.*)$ ]]; then
      value="${BASH_REMATCH[1]}"
    else
      continue
    fi

    # Rogner espaces puis quotes entourantes.
    while [[ "${value}" == *[[:space:]] ]]; do value="${value%[[:space:]]}"; done
    value="${value#[\"\']}"; value="${value%[\"\']}"

    # Valeur dérivée (jinja) : légitime, aucun disque gelé.
    [[ "${value}" == *'{{'* ]] && continue
    # On ne juge que les chemins ABSOLUS.
    [[ "${value}" == /* ]] || continue
    # Allowlisté (dest-cible) : OK.
    is_allowed "${value}" && continue

    echo "  ${f}:${n}: chemin absolu non-allowlisté (checkout de dev gelé ?) → ${value}"
    violations=$((violations + 1))
  done < "${f}"
done

echo
if [[ ${violations} -eq 0 ]]; then
  echo "OK : aucun chemin absolu non-allowlisté dans les group_vars (réels + test)."
  exit 0
fi
echo "ÉCHEC : ${violations} chemin(s) absolu(s) non-allowlisté(s) — voir ci-dessus."
echo "        → Dérive-le de inventory_dir s'il pointe du contenu du dépôt, ou allowliste-le"
echo "          SCIEMMENT dans ce test si c'est une vraie dest de la machine cible."
exit 1
