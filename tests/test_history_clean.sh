#!/usr/bin/env bash
# Aucune valeur réelle du site (noms de serveurs, domaine, zone DNS, IP, coffres HPAM,
# empreinte du PFX, compte de service…) ni dans l'arbre suivi, ni dans TOUT l'historique
# (`git log -p --all` : contenus ET messages de commit, toutes branches et tags).
#
# La liste des motifs vit dans tests/forbidden_patterns.local, IGNORÉ par git : publier la
# liste publierait les valeurs. Un motif par ligne, chaîne fixe, insensible à la casse ;
# lignes vides et « # … » ignorées. Le test n'affiche JAMAIS une valeur cherchée : seulement
# des comptes, des noms de fichiers et des identifiants de commits.
#
# Sans ce fichier (clone neuf, CI), le test ne peut rien contrôler : il le dit clairement
# (AVERTISSEMENT) et ne prétend pas avoir vérifié quoi que ce soit.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"

LIST="tests/forbidden_patterns.local"
if [[ ! -s "${LIST}" ]]; then
  echo "AVERTISSEMENT : ${LIST} absent ou vide — AUCUN contrôle de l'historique n'a été fait."
  echo "               Crée ce fichier (un motif par ligne, jamais commis) pour activer le test."
  exit 0
fi
if git ls-files --error-unmatch "${LIST}" >/dev/null 2>&1; then
  echo "ÉCHEC : ${LIST} est SUIVI par git — la liste des valeurs réelles serait publiée."
  exit 1
fi

patterns="$(mktemp)"; trap 'rm -f "${patterns}"' EXIT
grep -vE '^[[:space:]]*(#|$)' "${LIST}" > "${patterns}"
n="$(wc -l < "${patterns}")"

fails=0
# 0) Auto-contrôle : le même pipeline DOIT trouver un motif dont on sait qu'il est présent
#    (le nom du rôle preflight). Sinon la recherche est cassée et un « OK » ne prouverait rien.
probe="$(mktemp)"; echo "roles/preflight" > "${probe}"
if [[ -z "$(git grep -ilF -f "${probe}")" || "$(git log -p --all | grep -ciF -f "${probe}")" -eq 0 ]]; then
  echo "ÉCHEC (auto-contrôle) : la recherche ne trouve pas un motif présent — test inopérant."
  rm -f "${probe}"; exit 1
fi
rm -f "${probe}"

# 1) Arbre suivi (fichiers seulement, jamais les lignes).
files="$(git grep -ilF -f "${patterns}" || true)"
if [[ -n "${files}" ]]; then
  echo "ÉCHEC : valeur(s) réelle(s) dans des fichiers suivis :"; printf '  - %s\n' ${files}
  fails=1
else
  echo "OK : arbre suivi sans valeur réelle (${n} motifs)"
fi

# 2) Tout l'historique : contenus et messages, toutes les références.
hits="$(git log -p --all | grep -ciF -f "${patterns}" || true)"
if [[ "${hits}" -ne 0 ]]; then
  echo "ÉCHEC : ${hits} ligne(s) de l'historique contiennent une valeur réelle. Commits :"
  git log --all --format='%h' | while read -r c; do
    # grep -c (pas -q) : -q fermerait le tube et, avec pipefail, le SIGPIPE de git show
    # rendrait la condition fausse — la liste des commits serait vide.
    if [[ "$(git show --format='%B' "${c}" | grep -ciF -f "${patterns}")" -gt 0 ]]; then echo "  - ${c}"; fi
  done
  fails=1
else
  echo "OK : historique complet (git log -p --all) sans valeur réelle"
fi
exit "${fails}"
