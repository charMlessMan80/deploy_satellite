#!/usr/bin/env bash
# Gardien de symétrie des variables de test.
#
# Le groupe satellite_test est isolé des group_vars d'environnement pour ne pas
# hériter des placeholders <<...>>. Contrepartie : si un rôle lit une variable
# définie seulement dans group_vars/satellite_prod/, le double de test ne l'aura
# pas et le harnais validerait un playbook incomplet sans s'en apercevoir.
#
# Règle : l'ensemble des clés de CHAQUE group_vars d'environnement doit être INCLUS
# dans celui du double de test. Le double peut être un sur-ensemble (valeurs en plus
# tolérées), jamais un sous-ensemble.
#
# Sortie : 0 si symétrie OK, 1 sinon.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
TEST_VARS="${REPO_ROOT}/tests/inventory/group_vars/satellite_test/main.yml"
# Le conteneur (satellite_test) ne charge PAS inventory/group_vars/ (adjacence : ces
# group_vars sont voisins de prod.yml/qual.yml, pas de container.yml). Donc TOUTE clé de
# all/ ou d'un env que le harnais doit voir doit exister dans le double de test, sinon un
# rôle lit une var indéfinie (bug rencontré deux fois). On vérifie les trois.
ENV_VARS=(
  "${REPO_ROOT}/inventory/group_vars/all/00-main.yml"
  "${REPO_ROOT}/inventory/group_vars/satellite_prod/00-main.yml"
  "${REPO_ROOT}/inventory/group_vars/satellite_qual/00-main.yml"
)

if [[ ! -f "${TEST_VARS}" ]]; then
  echo "ÉCHEC : double de test introuvable : ${TEST_VARS}" >&2
  exit 1
fi

# Aplatit un mapping YAML en chemins de clés pointés (a, a.b, a.b.c…).
# Ne compare que la structure des clés, jamais les valeurs.
flatten_keys() {
  python3 - "$1" <<'PY'
import sys, yaml
def walk(node, prefix=""):
    if isinstance(node, dict):
        for k, v in node.items():
            path = f"{prefix}.{k}" if prefix else str(k)
            yield path
            yield from walk(v, path)
with open(sys.argv[1]) as fh:
    data = yaml.safe_load(fh) or {}
for key in walk(data):
    print(key)
PY
}

test_keys="$(flatten_keys "${TEST_VARS}" | sort -u)"

status=0
for env_file in "${ENV_VARS[@]}"; do
  if [[ ! -f "${env_file}" ]]; then
    # En construction incrémentale, un group_vars d'env peut ne pas encore exister.
    echo "IGNORÉ (absent, pas encore créé) : ${env_file}" >&2
    continue
  fi
  env_keys="$(flatten_keys "${env_file}" | sort -u)"
  missing="$(comm -23 <(printf '%s\n' "${env_keys}") <(printf '%s\n' "${test_keys}"))"
  if [[ -n "${missing}" ]]; then
    echo "ÉCHEC : clés présentes dans ${env_file} mais absentes du double de test :" >&2
    printf '  - %s\n' ${missing} >&2
    status=1
  else
    echo "OK : $(basename "$(dirname "${env_file}")") ⊆ satellite_test"
  fi
done

exit "${status}"
