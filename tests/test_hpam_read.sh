#!/usr/bin/env bash
# Rôle hpam_read contre un FAUX serveur HPAM (HTTPS local, secrets factices).
#   positifs : réponse en liste, réponse en objet seul ; secret jamais affiché (-vvv) ;
#              déconnexion toujours appelée ; dossier avec antislash correctement encodé.
#   négatifs : titre ambigu (2), préfixe seulement (0), aucun (0), mot de passe vide,
#              AC non fournie (vérification TLS active), paramètres manquants, 401 à la
#              connexion (mauvaise instance : piste hpam_environment_code).
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"

CONTAINER="tests/inventory/container.yml"
source tests/lib/fake_hpam.sh
PROBE="$(mktemp /tmp/hpam_probe.XXXXXX.yml)"
trap 'stop_fake_hpam; rm -f "${PROBE}"' EXIT
start_fake_hpam
LOG="${FAKE_HPAM_LOG}"

cat > "${PROBE}" <<'YML'
- hosts: satellite_test
  gather_facts: false
  become: false
  tasks:
    - name: Lecture HPAM
      ansible.builtin.include_role:
        name: hpam_read
      vars:
        hpam_read_secret_title: "{{ t }}"
        hpam_read_folder_path: "{{ f | default('Test\\Folder') }}"
        hpam_read_purpose: "test"
    - name: Le secret lu est le bon (assertion sans affichage)
      ansible.builtin.assert:
        that: hpam_read_result.password == expected
        quiet: true
YML

fails=0
run() { ansible-playbook "${PROBE}" -i "${CONTAINER}" -vvv "$@" 2>&1; }

assert_pass() {  # desc  titre  attendu  [args]
  local desc="$1" t="$2" exp="$3"; shift 3
  : > "${LOG}"
  local out rc; out="$(run -e "t=${t}" -e "expected=${exp}" "$@")"; rc=$?
  if [[ ${rc} -ne 0 ]]; then
    echo "KO  : ${desc} — rc=${rc}"; grep -E 'fatal|msg' <<<"${out}" | tail -3; fails=$((fails + 1)); return
  fi
  if grep -qE "${exp}|fake-api-key|fake-session" <<<"${out}"; then
    echo "KO  : ${desc} — secret, clé d'API ou cookie dans la sortie -vvv"; fails=$((fails + 1)); return
  fi
  grep -q '^POST /api/public/v3/Auth/Signout' "${LOG}" \
    || { echo "KO  : ${desc} — pas de déconnexion"; fails=$((fails + 1)); return; }
  echo "OK  (succès attendu) : ${desc} (ni secret, ni clé d’API, ni cookie dans la sortie -vvv ; déconnexion faite)"
}

assert_fail() {  # desc  motif  [args]
  local desc="$1" pat="$2"; shift 2
  : > "${LOG}"
  local out rc; out="$(run -e expected=none "$@")"; rc=$?
  if [[ ${rc} -ne 0 ]] && grep -qF -- "${pat}" <<<"${out}"; then
    if grep -qF "FAKE-HPAM-SECRET" <<<"${out}"; then
      echo "KO  : ${desc} — un secret apparaît dans la sortie"; fails=$((fails + 1)); return
    fi
    echo "OK  (échec attendu) : ${desc}"
  else
    echo "KO  : ${desc} — rc=${rc}, motif « ${pat} » absent"; grep -E 'fatal|msg' <<<"${out}" | tail -3
    fails=$((fails + 1))
  fi
}

assert_pass "secret unique (réponse en liste)" satellite-test-secret FAKE-HPAM-SECRET-101
if grep -qF 'Path=Test%5CFolder' "${LOG}"; then
  echo "OK  : dossier avec antislash transmis encodé (Test%5CFolder) — pas de piège d'échappement 2.14"
else
  echo "KO  : dossier mal encodé"; grep Secrets "${LOG}"; fails=$((fails + 1))
fi
assert_pass "secret unique (réponse en objet seul)" single-object FAKE-HPAM-SECRET-102

assert_fail "titre ambigu (2 secrets) -> échec" "2 secret(s) de titre exactement égal" -e t=dup-title
grep -q '^POST /api/public/v3/Auth/Signout' "${LOG}" \
  && echo "OK  : déconnexion faite même après l'échec" \
  || { echo "KO  : pas de déconnexion après échec"; fails=$((fails + 1)); }
assert_fail "titre seulement préfixe -> 0 correspondance exacte" "0 secret(s) de titre exactement égal" -e t=prefix
assert_fail "titre inconnu -> 0 correspondance" "0 secret(s) de titre exactement égal" -e t=nothing-here
assert_fail "0 résultat -> pistes : préfixe de domaine, titre incomplet, coffre inaccessible" \
  "Pistes : dossier sans préfixe de domaine (forme attendue 'domaine\\\\NomDuCoffre', reçu « Test\\\\Folder ») ; titre incomplet" \
  -e t=nothing-here
assert_fail "0 résultat, dossier sans antislash -> signalé" \
  "reçu « CoffreSeul », sans aucun antislash" -e t=nothing-here -e f=CoffreSeul
assert_fail "mot de passe vide -> échec" "mot de passe vide ou illisible" -e t=empty-pass
assert_fail "AC non fournie -> la vérification TLS refuse le faux serveur" "CERTIFICATE_VERIFY_FAILED" \
  -e t=satellite-test-secret -e hpam_ca_path=''
assert_fail "401 à l'ouverture de session -> piste hpam_environment_code" \
  "la clé d'API a été obtenue mais l'instance la refuse : vérifie hpam_environment_code (instance HPAM, indépendante de l'environnement cible)" \
  -e t=satellite-test-secret -e hpam_base_url_qa=https://localhost:18443/refuse/api/public/v3
# Variables HPAM à null (clé YAML sans valeur) : optionnelles traitées comme "", obligatoires
# refusées en nommant la variable (avant : TypeError sous no_log, « censored » seul).
assert_pass "hpam_run_as_password à null -> traité comme vide" satellite-test-secret FAKE-HPAM-SECRET-101 \
  -e '{"hpam_run_as_password": null}'
assert_fail "hpam_ca_path à null -> traité comme vide (vérification TLS par le magasin système)" \
  "CERTIFICATE_VERIFY_FAILED" -e t=satellite-test-secret -e '{"hpam_ca_path": null}'
assert_fail "hpam_run_as_domain à null -> échec qui nomme la variable" \
  "« hpam_run_as_domain » est définie à null" -e t=satellite-test-secret -e '{"hpam_run_as_domain": null}'
assert_fail "titre vide -> paramètre manquant" "paramètre manquant" -e t=''
assert_fail "code d'environnement inconnu -> paramètre manquant" "paramètre manquant" \
  -e t=satellite-test-secret -e hpam_environment_code=X

echo
if [[ ${fails} -eq 0 ]]; then echo "TOUS LES CAS OK"; else echo "${fails} cas en échec"; fi
exit $(( fails > 0 ))
