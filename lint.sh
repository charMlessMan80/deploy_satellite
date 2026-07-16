#!/usr/bin/env bash
# Gate statique du dépôt : yamllint + ansible-lint + syntax-check, dans cet ordre.
# À lancer DEPUIS LA RACINE (comme tout le reste — cf. ansible.cfg / README).
set -euo pipefail
cd "$(dirname "$0")"

# yamllint et ansible-lint peuvent être installés en espace utilisateur.
export PATH="${HOME}/.local/bin:${PATH}"

missing=0
for tool in yamllint ansible-lint ansible-playbook; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    echo "MANQUANT : ${tool}" >&2
    missing=1
  fi
done
if [[ ${missing} -ne 0 ]]; then
  echo "Installe les outils manquants : python3 -m pip install --user yamllint ansible-lint" >&2
  exit 2
fi

echo "== yamllint =="
yamllint .

echo "== ansible-lint =="
ansible-lint

echo "== syntax-check (deploy + preflight, prod + qual) =="
for inv in inventory/prod.yml inventory/qual.yml; do
  ansible-playbook playbooks/deploy_satellite.yml -i "${inv}" --syntax-check
  ansible-playbook playbooks/preflight.yml -i "${inv}" --syntax-check
done

echo
echo "lint OK"
