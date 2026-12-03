#!/usr/bin/env bash
# playbooks/storage.yml (le VRAI playbook) + rôle storage, contre un disque FICTIF décrit par
# les stubs (tests/stubs/storage-stub, tests/fixtures/storage/*.json).
#
# NON COUVERT ICI, et pourquoi : aucun vrai périphérique. Le conteneur sans root n'a pas de
# /dev/loop-control (losetup impossible, même en --privileged sans root). Les commandes
# pvcreate/vgcreate/lvcreate/mkfs.xfs/mount/restorecon et la sortie réelle de lsblk/wipefs
# ne sont donc PAS exercées : seuls la décision (refus/plan/exécution), l'ORDRE et les
# ARGUMENTS des commandes, fstab par UUID et l'idempotence le sont. Le reste se vérifie sur
# la VM (docs/FIRST-DEPLOY.md).
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"

INV="tests/inventory/container.yml"
ST="tests/stubs"
FX="tests/fixtures/storage"
LOG="${ST}/storage.log"
TOKEN="satellite-test:/dev/vdtest"
WRITES='^(pvcreate|vgcreate|lvcreate|mkfs\.xfs|mount|restorecon|systemctl) '
CTL=(.lsblk_json .lsblk_after .wipefs_json .vgs_exists .rpm_satellite .storage_created)
INVCOPY="$(mktemp -d)"

reset() {  # fixture lsblk  -> état neuf : disque décrit par la fixture, fstab vide, dirs absents
  local f
  for f in "${CTL[@]}"; do rm -f "${ST:?}/${f}"; done
  rm -f "${LOG}"; rm -rf /var/lib/pulp /var/lib/pgsql
  : > /etc/fstab
  [[ -n "${1:-}" ]] && cp "${FX}/$1.json" "${ST}/.lsblk_json"
  cp "${FX}/ours.json" "${ST}/.lsblk_after"
}
cleanup() { reset; rm -f "${ST}/.lsblk_after"; rm -rf "${INVCOPY}"; }
trap cleanup EXIT

play() { ansible-playbook playbooks/storage.yml -i "${INV}" -e ansible_become=false "$@" 2>&1; }
writes() { grep -cE "${WRITES}" "${LOG}" 2>/dev/null || true; }
changed_of() { sed -n 's/.*satellite-test *:.* changed=\([0-9]*\).*/\1/p' <<<"$1" | tail -1; }

fails=0
ok() { echo "OK  : $*"; }
ko() { echo "KO  : $*"; fails=$((fails + 1)); }

# ---- 1. SIMULATION (défaut) sur disque vierge : plan affiché, RIEN d'écrit ----
reset blank
out="$(play)"; rc=$?
if [[ ${rc} -eq 0 ]] && grep -qF "SIMULATION — rien ne sera écrit" <<<"${out}" \
   && grep -qF "375809638400 octets" <<<"${out}" && [[ "$(writes)" -eq 0 && ! -s /etc/fstab \
   && ! -e /var/lib/pulp ]]; then
  ok "simulation : plan + taille en octets affichés, aucune commande d'écriture, fstab et répertoires intacts"
else ko "simulation — rc=${rc}, écritures=$(writes)"; grep -E 'fatal|msg' <<<"${out}" | tail -3; fi
grep -qF "storage_confirm=${TOKEN}" <<<"${out}" && ok "simulation : commande d'exécution affichée avec le jeton" \
  || ko "jeton de confirmation non affiché"

# Arguments EXACTS des lectures (un -o NAME,PATH,… découpé par YAML passerait inaperçu
# avec un stub qui ignore ses arguments — bogue réel trouvé par le lint).
# Le stub journalise en %q : « NAME\,PATH… » (virgules échappées) = UN seul argument.
if grep -qxF 'lsblk --json --bytes -o NAME\,PATH\,SIZE\,TYPE\,FSTYPE\,PTTYPE\,MOUNTPOINT /dev/vdtest' <(sed 's/ *$//' "${LOG}") \
   && grep -qxF "wipefs --json /dev/vdtest" <(sed 's/ *$//' "${LOG}"); then
  ok "lectures : lsblk -o en UN argument, wipefs sans -a (liste seulement)"
else ko "arguments de lsblk/wipefs inattendus"; grep -E '^(lsblk|wipefs)' "${LOG}"; fi

# ---- 2. Confirmation erronée -> refus ----
reset blank
out="$(play -e storage_confirm=satellite-test:/dev/sdz)"; rc=$?
[[ ${rc} -ne 0 && "$(writes)" -eq 0 ]] && grep -qF "Confirmation attendue" <<<"${out}" \
  && ok "(échec attendu) jeton erroné -> refus, rien d'écrit" || ko "jeton erroné accepté (rc=${rc})"

# ---- 3. Confirmation définie dans un FICHIER d'inventaire -> refus ----
reset blank
cp -r tests/inventory/. "${INVCOPY}/"; ln -s "${REPO_ROOT}/tests/stubs" "${INVCOPY}/../stubs" 2>/dev/null
mkdir -p "${INVCOPY}/host_vars"; echo "storage_confirm: ${TOKEN}" > "${INVCOPY}/host_vars/satellite-test.yml"
out="$(ansible-playbook playbooks/storage.yml -i "${INVCOPY}/container.yml" -e ansible_become=false \
       -e stubs_dir="${REPO_ROOT}/tests/stubs" 2>&1)"; rc=$?
[[ ${rc} -ne 0 && "$(writes)" -eq 0 ]] && grep -qF "UNIQUEMENT en ligne de commande" <<<"${out}" \
  && ok "(échec attendu) storage_confirm dans host_vars -> refus, rien d'écrit" \
  || ko "confirmation lue dans un fichier acceptée (rc=${rc})"

# ---- 4. EXÉCUTION confirmée sur disque vierge : ordre et arguments exacts ----
reset blank
out="$(play -e storage_confirm="${TOKEN}")"; rc=$?
expected="pvcreate /dev/vdtest
vgcreate vg_satellite /dev/vdtest
lvcreate -y -n pgsql -L 50G vg_satellite
lvcreate -y -n pulp -l 100%FREE vg_satellite
mkfs.xfs /dev/vg_satellite/pgsql
mkfs.xfs /dev/vg_satellite/pulp
systemctl daemon-reload
mount /var/lib/pgsql
mount /var/lib/pulp
restorecon -R /var/lib/pgsql
restorecon -R /var/lib/pulp"
got="$(grep -E "${WRITES}" "${LOG}" | sed 's/ *$//')"
if [[ ${rc} -eq 0 && "${got}" == "${expected}" ]]; then
  ok "exécution : PV disque entier, VG, LV pgsql 50G puis pulp 100%FREE, XFS, montage, restorecon — dans cet ordre"
else ko "exécution — rc=${rc}"; diff <(echo "${expected}") <(echo "${got}") | head; grep -E 'fatal|msg' <<<"${out}" | tail -3; fi
if grep -qx "UUID=11111111-2222-3333-4444-555555555555 /var/lib/pgsql xfs defaults 0 0" /etc/fstab \
   && grep -qx "UUID=66666666-7777-8888-9999-000000000000 /var/lib/pulp xfs defaults 0 0" /etc/fstab \
   && [[ "$(wc -l < /etc/fstab)" -eq 2 ]]; then
  ok "fstab : deux montages par UUID, XFS"
else ko "fstab inattendu"; cat /etc/fstab; fi
grep -qF "Stockage créé" <<<"${out}" && ok "layout relu et vérifié après création" || ko "vérification finale absente"

# ---- 5. Idempotence : disque déjà conforme -> aucune modification ----
reset ours; cp "${FX}/wipefs-lvm.json" "${ST}/.wipefs_json"; touch "${ST}/.vgs_exists"; touch "${ST}/.rpm_satellite"
out="$(play -e storage_confirm="${TOKEN}")"; rc=$?
[[ ${rc} -eq 0 && "$(writes)" -eq 0 && "$(changed_of "${out}")" == "0" ]] && grep -qF "aucune modification" <<<"${out}" \
  && ok "second passage (disque déjà préparé, paquet déjà installé) : changed=0, aucune écriture" \
  || ko "idempotence — rc=${rc}, changed=$(changed_of "${out}"), écritures=$(writes)"

# ---- 6. Refus (en mode CONFIRMÉ : même confirmé, rien n'est écrit) ----
refuse() {  # desc  motif  fixture  [préparation]
  local desc="$1" pat="$2" fx="$3" prep="${4:-}"
  reset "${fx}"; [[ -n "${prep}" ]] && eval "${prep}"
  local out rc; out="$(play -e storage_confirm="${TOKEN}" ${EXTRA:-})"; rc=$?
  if [[ ${rc} -ne 0 && "$(writes)" -eq 0 ]] && grep -qF -- "${pat}" <<<"${out}"; then
    ok "(échec attendu) ${desc} -> refus, rien d'écrit"
  else ko "${desc} — rc=${rc}, écritures=$(writes), motif « ${pat} » absent"; grep -E 'fatal|msg' <<<"${out}" | tail -2; fi
}
refuse "table de partitions + partition" "n'est PAS vierge" parted
refuse "système de fichiers monté sur le disque" "n'est PAS vierge" mounted
refuse "PV LVM d'un autre usage" "n'est PAS vierge" pv-other
refuse "signature détectée par wipefs seulement" "n'est PAS vierge" blank "cp ${FX}/wipefs-lvm.json ${ST}/.wipefs_json"
refuse "disque trop petit (300 Gio < 349)" "disque trop petit" small
refuse "VG vg_satellite déjà présent" "existe déjà" blank "touch ${ST}/.vgs_exists"
refuse "paquet satellite déjà installé" "paquet satellite déjà installé" blank "touch ${ST}/.rpm_satellite"
refuse "données dans /var/lib/pulp" "données présentes dans /var/lib/pulp" blank \
  "mkdir -p /var/lib/pulp && touch /var/lib/pulp/contenu"
refuse "entrée fstab existante" "fstab a déjà une entrée" blank \
  "echo '/dev/sdq1 /var/lib/pgsql xfs defaults 0 0' > /etc/fstab"
refuse "périphérique introuvable" "introuvable" ""
EXTRA="-e storage_pgsql_size_gib=80 -e pulp_min_size_gb=280" \
  refuse "LV pulp prévu sous le minimum (pgsql 80 Gio sur 350)" "LV pulp prévu" blank
EXTRA="-e storage_device=sdb" refuse "storage_device sans /dev/" "doit être le chemin /dev/" blank
EXTRA="-e storage_device=''" refuse "storage_device vide" "doit être le chemin /dev/" blank

echo
if [[ ${fails} -eq 0 ]]; then echo "TOUS LES CAS OK"; else echo "${fails} cas en échec"; fi
exit $(( fails > 0 ))
