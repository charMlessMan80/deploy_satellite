#!/usr/bin/env bash
# Rôle certificates : extraction du PFX SUR LA CIBLE (ici le conteneur), mot de passe lu dans
# le faux HPAM et passé par stdin. Uniquement des PFX FACTICES (tests/gen_test_certs.sh).
#   positifs : fichiers 0600 root, répertoire 0700, clé ↔ certificat, chaîne intermédiaire
#              + racine ; second passage SANS changed (idempotence) ; droits dégradés
#              corrigés ; PFX à l'ancien format extrait et SIGNALÉ ; aucun secret en -vvv.
#   négatifs : mauvais mot de passe ; clé non appariée -> rien n'est écrit.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"
source tests/lib/fake_hpam.sh

CONTAINER="tests/inventory/container.yml"
DEST="/tmp/satellite-certs-test"   # = certs_dest_dir du double de test
CERTS="${REPO_ROOT}/tests/certs"
[[ -f "${CERTS}/test/server.pfx" ]] || { echo "Certs de test absents — make test-certs" >&2; exit 2; }

PROBE="$(mktemp /tmp/certificates_probe.XXXXXX.yml)"
trap 'stop_fake_hpam; rm -f "${PROBE}"; rm -rf "${DEST}"' EXIT
start_fake_hpam
cat > "${PROBE}" <<'YML'
- hosts: satellite_test
  gather_facts: false
  become: false
  roles:
    - certificates
YML

fails=0
ok()  { echo "OK  : $*"; }
ko()  { echo "KO  : $*"; fails=$((fails + 1)); }
play() { ansible-playbook "${PROBE}" -i "${CONTAINER}" -vvv "$@" 2>&1; }
changed_of() { sed -n 's/.*satellite-test *:.* changed=\([0-9]*\).*/\1/p' <<<"$1" | tail -1; }

rm -rf "${DEST}"

# ---- 1. premier passage : extraction ----
out="$(play)"; rc=$?
if [[ ${rc} -eq 0 && "$(changed_of "${out}")" -gt 0 ]]; then ok "premier passage : extraction faite (changed>0)"
else ko "premier passage — rc=${rc}"; grep -E 'fatal|msg' <<<"${out}" | tail -4; fi
for f in server.key server.crt ca-bundle.crt server.pfx; do
  [[ "$(stat -c '%a %U' "${DEST}/${f}" 2>/dev/null)" == "600 root" ]] || ko "${f} : droits $(stat -c '%a %U' "${DEST}/${f}" 2>/dev/null)"
done
[[ "$(stat -c '%a' "${DEST}")" == "700" ]] && ok "fichiers 0600 root, répertoire 0700" || ko "répertoire ${DEST} pas en 0700"
if [[ "$(openssl x509 -in "${DEST}/server.crt" -noout -pubkey)" == "$(openssl pkey -in "${DEST}/server.key" -pubout)" ]]; then
  ok "clé extraite ↔ certificat extrait"
else ko "clé et certificat extraits ne correspondent pas"; fi
head -1 "${DEST}/server.key" | grep -q '^-----BEGIN PRIVATE KEY-----$' && ok "clé non chiffrée (PKCS#8), exigence Satellite" || ko "format de clé inattendu"
mapfile -t subj < <(openssl crl2pkcs7 -nocrl -certfile "${DEST}/ca-bundle.crt" | openssl pkcs7 -print_certs -noout | sed -n 's/^subject=//p')
if [[ "${#subj[@]}" -eq 2 && "${subj[0]}" == *"Issuing CA"* && "${subj[1]}" == *"Root CA"* ]]; then
  ok "ca-bundle = intermédiaire puis racine"
else ko "ca-bundle inattendu : ${subj[*]}"; fi
if grep -qE 'test-pfx-password|BEGIN PRIVATE KEY' <<<"${out}"; then ko "secret ou clé privée dans la sortie -vvv"
else ok "ni mot de passe ni clé privée dans la sortie -vvv"; fi

# ---- 2. second passage : idempotence ----
out="$(play)"; rc=$?
[[ ${rc} -eq 0 && "$(changed_of "${out}")" == "0" ]] && ok "second passage : changed=0 (idempotent)" \
  || ko "second passage non idempotent — rc=${rc}, changed=$(changed_of "${out}")"

# ---- 3. droits dégradés -> corrigés ----
chmod 0644 "${DEST}/server.key"
out="$(play)"; rc=$?
[[ ${rc} -eq 0 && "$(stat -c '%a' "${DEST}/server.key")" == "600" ]] && ok "droits dégradés (0644) remis en 0600" \
  || ko "droits dégradés non corrigés"

# ---- 3-bis. fichiers pré-existants d'un AUTRE propriétaire, droits ouverts -> root 0600 ----
#      (ce que l'ancien verrou certs_owner/certs_group protégeait : une clé non-root sur la cible)
chown nobody:nobody "${DEST}/server.key" "${DEST}/ca-bundle.crt"; chmod 0644 "${DEST}/server.key"
chown nobody "${DEST}"; chmod 0755 "${DEST}"
out="$(play)"; rc=$?
if [[ ${rc} -eq 0 && "$(stat -c '%U:%G %a' "${DEST}/server.key")" == "root:root 600" \
      && "$(stat -c '%U:%G %a' "${DEST}/ca-bundle.crt")" == "root:root 600" \
      && "$(stat -c '%U %a' "${DEST}")" == "root 700" ]]; then
  ok "clé/chaîne d'un autre propriétaire + répertoire ouvert -> remis root 0600 / 0700"
else ko "propriétaire étranger non corrigé — rc=${rc}"; fi
grep -qF "Clé, certificat, chaîne et PFX en 0600 root" <<<"${out}" \
  && ok "contrôle bloquant de l'état final exécuté" || ko "contrôle de l'état final absent"

# ---- 3-quater. le contrôle de l'état final ÉCHOUE réellement sur des droits faux ----
VPROBE="$(mktemp /tmp/verify_probe.XXXXXX.yml)"
printf '%s\n' '- hosts: satellite_test' '  gather_facts: false' '  become: false' '  tasks:' \
  '    - ansible.builtin.include_role:' '        name: certificates' '        tasks_from: verify_perms' > "${VPROBE}"
chown nobody "${DEST}/server.key"
out="$(ansible-playbook "${VPROBE}" -i "${CONTAINER}" 2>&1)"; rc=$?
chown root "${DEST}/server.key"; rm -f "${VPROBE}"
if [[ ${rc} -ne 0 ]] && grep -qF "server.key (nobody:root 0600, attendu root:root 0600)" <<<"${out}"; then
  ok "(échec attendu) clé appartenant à nobody -> contrôle final bloquant, cause nommée"
else ko "contrôle final non bloquant sur une clé non-root — rc=${rc}"; fi

# ---- 3-ter. garde statique : aucun owner/group paramétrable ne réapparaît dans le rôle ----
if grep -nE '^\s*(owner|group):\s*["'"'"']?\{\{' roles/certificates/tasks/*.yml; then
  ko "owner/group paramétrable dans roles/certificates : surface de surcharge réintroduite"
else ok "owner/group écrits en dur (root) dans roles/certificates"; fi

# ---- 4. PFX à l'ancien format : extrait, signalé ----
out="$(play -e satellite_pfx_path="${CERTS}/test/server-legacy.pfx")"; rc=$?
if [[ ${rc} -eq 0 ]] && grep -qF "ANCIEN format" <<<"${out}"; then ok "PFX ancien format extrait et signalé (-legacy)"
else ko "PFX ancien format — rc=${rc}"; fi

# ---- 5. mauvais mot de passe (autre secret HPAM) -> échec explicite ----
rm -rf "${DEST}"
out="$(play -e satellite_pfx_password_hpam_title=satellite-test-secret)"; rc=$?
if [[ ${rc} -ne 0 ]] && grep -qF "mot de passe refusé" <<<"${out}"; then ok "(échec attendu) mauvais mot de passe -> message explicite"
else ko "mauvais mot de passe — rc=${rc}"; fi

# ---- 6. clé non appariée -> échec, AUCUN fichier clé/cert écrit ----
rm -rf "${DEST}"
out="$(play -e satellite_pfx_path="${CERTS}/mismatch/server.pfx")"; rc=$?
if [[ ${rc} -ne 0 && ! -e "${DEST}/server.key" ]] && grep -qF "ne correspond pas" <<<"${out}"; then
  ok "(échec attendu) clé non appariée -> rien n'est écrit"
else ko "clé non appariée — rc=${rc}"; fi

echo
if [[ ${fails} -eq 0 ]]; then echo "TOUS LES CAS OK"; else echo "${fails} cas en échec"; fi
exit $(( fails > 0 ))
