#!/usr/bin/env bash
# Sourcé en tête de CHAQUE suite (et de run_all.sh). Refuse de tourner :
#   - hors du conteneur de test : les suites jouent les rôles en connection=local, donc
#     hors conteneur elles modifieraient le poste de dev ;
#   - avec un ansible-core autre que 2.14 : c'est la version du seed. Un vert obtenu sur une
#     autre version ne prouve rien pour lui (échappements Jinja, filtres, modules diffèrent).
# Ce n'est pas une variable de commodité : il n'existe AUCUN moyen de le désarmer, comme pour
# guard_simulate. Pour lancer les tests : `make test` (cf. tests/run_in_container.sh).

if [[ ! -f /run/.containerenv && ! -f /.dockerenv ]]; then
  echo "REFUS : suite lancée hors du conteneur de test (elle modifierait ce poste)." >&2
  echo "        Lance-la via : make test   (ou bash tests/run_in_container.sh <suite>)" >&2
  exit 3
fi

_ansible_core="$(ansible --version 2>/dev/null | head -1)"
if [[ "${_ansible_core}" != *"core 2.14."* ]]; then
  echo "REFUS : ansible-core attendu 2.14.x (version du seed), trouvé : ${_ansible_core:-absent}" >&2
  exit 3
fi
unset _ansible_core
