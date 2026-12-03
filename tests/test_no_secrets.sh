#!/usr/bin/env bash
# Scan best-effort de secrets ACCIDENTELLEMENT collés en clair dans un fichier suivi.
#
# CE QUE ÇA PROUVE  : pas de bloc de clé privée PEM, pas de mot de passe / clé / token en
#                     clair dans la config réelle du dépôt (inventory/, roles/, playbooks/, racine).
# CE QUE ÇA NE PROUVE PAS : rien sur l'historique Git, ni sur un fichier hors scope. La vraie
#                     protection reste le .gitignore (vault.yml, tests/certs/) + la discipline
#                     du vault. Ce test attrape le débutant, pas l'attaquant.
#
# tests/ est EXCLU : il contient des fausses valeurs PAR CONCEPTION (double de test, stubs,
# certs jetables). Les valeurs <<placeholder>> et {{ jinja }} ne sont pas des secrets.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"

# Fichiers scannés : tout sauf tests/, collections/, .git/, les vault.yml réels (gitignorés)
# et les journaux.
mapfile -t FILES < <(find . -type f \
  -not -path './tests/*' \
  -not -path './collections/*' \
  -not -path './.git/*' \
  -not -name 'vault.yml' \
  -not -name '99-site.yml' \
  -not -name 'forbidden_patterns.local' \
  -not -name '*.log')

if [[ ${#FILES[@]} -eq 0 ]]; then
  echo "Aucun fichier à scanner (anormal)"; exit 1
fi

hits=0

# 1) Blocs de clé privée PEM — jamais dans le dépôt (les clés vivent hors dépôt, sur le seed).
if grep -HnE -- '-----BEGIN [A-Z ]*PRIVATE KEY-----' "${FILES[@]}"; then
  echo ">>> SECRET : bloc de clé privée PEM (ci-dessus)"; hits=1
fi

# 2) Clés d'accès AWS.
if grep -HnE -- 'AKIA[0-9A-Z]{16}' "${FILES[@]}"; then
  echo ">>> SECRET : clé d'accès AWS (ci-dessus)"; hits=1
fi

# 3) mot de passe / secret / clé / token = <valeur en clair>, en excluant :
#      - les placeholders <<...>>            (valeurs de site non remplies, légitimes)
#      - les références jinja {{ ... }}      (indirection vault, légitime)
#      - les valeurs vides / null
susp="$(grep -HnIE -- '(pass(word|wd)|secret|api[_-]?key|activation[_-]?key|token)[[:space:]]*[:=][[:space:]]*[^[:space:]].*' "${FILES[@]}" 2>/dev/null \
  | grep -vE '<<[^>]*>>' \
  | grep -vE '\{\{.*\}\}' \
  | grep -vE '[:=][[:space:]]*["'\'']{0,1}(null|~|)["'\'']{0,1}[[:space:]]*$' || true)"
if [[ -n "${susp}" ]]; then
  echo "${susp}"
  echo ">>> SECRET possible (valeur en clair, ci-dessus) : à déplacer dans le vault."
  hits=1
fi

echo
if [[ ${hits} -eq 0 ]]; then
  echo "OK : aucun secret en clair détecté (scope : config réelle ; hors tests/ et historique Git)."
else
  echo "ÉCHEC : secret(s) potentiel(s) en clair — voir ci-dessus."
fi
exit "${hits}"
