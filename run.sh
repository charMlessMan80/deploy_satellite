#!/usr/bin/env bash
# Wrapper d'exécution. Garantit que ansible-playbook tourne DEPUIS LA RACINE du dépôt
# (là où vit ansible.cfg). Ansible ne lit ansible.cfg que dans le CWD ; lancé ailleurs,
# les rôles et chemins relatifs cassent. C'est l'outil que l'on utilise au quotidien.
#
# Usage : ./run.sh playbooks/preflight.yml -i inventory/qual.yml
#         ./run.sh playbooks/deploy_satellite.yml -i inventory/prod.yml
#
# On force -i explicitement : aucun inventaire par défaut, pour ne jamais toucher la prod
# par accident.
set -euo pipefail
cd "$(dirname "$0")"   # racine du dépôt = emplacement de ce script
exec ansible-playbook "$@"
