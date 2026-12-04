#!/usr/bin/env bash
# Cas NÉGATIFS du preflight. « Un contrôle bloquant dont on n'a jamais vu l'échec est un
# contrôle dont on ne sait pas s'il bloque. » On force chaque condition d'échec couvrable
# hors machine cible et on vérifie que le playbook échoue AVEC le bon message actionnable.
#
# Couverts ici : guard_simulate, check_pristine (3 cas), check_placeholders, check_certificate
# (PFX : contenu, mot de passe HPAM, droits, format ancien, absence de fuite), organisation.
# check_mounts (volume absent, ext4, sous-dimensionné, même périphérique que /) sur faits
# injectés ; check_disk_throughput (stub dd). Non couverts (seed, selinux/crypto) : cf.
# tests/README.md, ils nécessitent une VM/AD non représentable dans le conteneur de test.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"

CONTAINER="tests/inventory/container.yml"
PROD="inventory/prod.yml"
CERTS="${REPO_ROOT}/tests/certs"

if [[ ! -f "${CERTS}/test/server.pfx" ]]; then
  echo "Certs de test absents — lance d'abord : make test-certs" >&2
  exit 2
fi

# Le preflight lit le mot de passe du PFX dans HPAM : faux serveur requis.
source tests/lib/fake_hpam.sh
source tests/lib/vm.sh
trust_test_root >/dev/null
PROBE="$(mktemp /tmp/preflight_probe.XXXXXX.yml)"
FAKE_SCEN="$(mktemp -d /tmp/satellite-scenarios.XXXXXX)"
PERM="$(mktemp -d /tmp/pfx-perm.XXXXXX)"   # copies du PFX aux droits volontairement faux
STUBCTL=(.hostname_short .hostname_fqdn .locale_charmap .getent_sss .chrony .chrony_rc .dd .dd_rc)
clear_stubs() { local f; for f in "${STUBCTL[@]}"; do rm -f "tests/stubs/${f}"; done; }
trap 'stop_fake_hpam; clear_stubs; rm -f "${PROBE}"; rm -rf "${FAKE_SCEN}" "${PERM}"' EXIT
start_fake_hpam

# Probe minimal : exécute le rôle sans become ni facts (les contrôles couvrables n'en
# ont pas besoin ; les autres sont sautés sous simulate).
cat > "${PROBE}" <<'EOF'
- hosts: all
  gather_facts: false
  become: false
  roles:
    - preflight
EOF

fails=0

assert_fail() {  # desc  motif  -- <args ansible-playbook>
  local desc="$1" pat="$2"; shift 2
  local out rc
  out="$(ansible-playbook "${PROBE}" -e "${VM_FACTS}" "$@" 2>&1)"; rc=$?
  if [[ ${rc} -ne 0 ]] && grep -qF "${pat}" <<<"${out}"; then
    echo "OK  (échec attendu) : ${desc}"
  else
    echo "KO  : ${desc} — rc=${rc}, motif « ${pat} » absent" >&2
    fails=$((fails + 1))
  fi
}

assert_pass() {  # desc  -- <args ansible-playbook>
  local desc="$1"; shift 1
  local out rc
  out="$(ansible-playbook "${PROBE}" -e "${VM_FACTS}" "$@" 2>&1)"; rc=$?
  if [[ ${rc} -eq 0 ]]; then
    echo "OK  (succès attendu) : ${desc}"
  else
    echo "KO  : ${desc} — rc=${rc}" >&2
    tail -n 5 <<<"${out}" >&2
    fails=$((fails + 1))
  fi
}

# a) guard_simulate : simulate=true sur un inventaire réel -> refus absolu
assert_fail "guard_simulate refuse simulate=true sur prod" \
  "simulate=true sur un inventaire réel" \
  -i "${PROD}" -e simulate=true -e ansible_connection=local

# b) check_pristine : marqueurs d'un run réel -> cible non vierge.
#    b1) .installed (run réussi)
rm -rf "${FAKE_SCEN:?}"/* "${FAKE_SCEN}"/.installed
: > "${FAKE_SCEN}/.installed"
assert_fail "check_pristine refuse une cible déjà installée (.installed)" \
  "satellite-installer a déjà tourné" \
  -i "${CONTAINER}" -e ansible_connection=local -e installer_scenarios_dir="${FAKE_SCEN}"
#    b2) last_scenario.yaml seul, lien pendant (run réel commencé puis échoué)
rm -f "${FAKE_SCEN}/.installed"
ln -s "${FAKE_SCEN}/absent.yaml" "${FAKE_SCEN}/last_scenario.yaml"
assert_fail "check_pristine refuse un run réel interrompu (last_scenario.yaml, lien pendant)" \
  "last_scenario.yaml existe" \
  -i "${CONTAINER}" -e ansible_connection=local -e installer_scenarios_dir="${FAKE_SCEN}"
#    b3) satellite-answers.yaml SEUL (livré par le RPM) -> NE bloque PAS
rm -f "${FAKE_SCEN}/last_scenario.yaml"
: > "${FAKE_SCEN}/satellite-answers.yaml"
assert_pass "check_pristine accepte satellite-answers.yaml seul (livré par le RPM)" \
  -i "${CONTAINER}" -e ansible_connection=local -e installer_scenarios_dir="${FAKE_SCEN}"
rm -f "${FAKE_SCEN}/satellite-answers.yaml"

# c) check_placeholders : un <<...>> injecté -> refus
assert_fail "check_placeholders refuse un placeholder non résolu" \
  "placeholder non résolu" \
  -i "${CONTAINER}" -e ansible_connection=local -e "satellite_initial_organization=<<X>>"

# c-bis) check_placeholders couvre AUSSI les secrets du vault (RHSM, cible non enregistrée)
#        sans afficher leur valeur. (Le mot de passe admin ne vient plus du vault : HPAM.)
assert_fail "check_placeholders refuse un secret vault non résolu" \
  "Secret « rhsm_activation_key » contient un placeholder" \
  -i "${CONTAINER}" -e ansible_connection=local -e "rhsm_activation_key=<<X>>"

# d) check_certificate : PFX (PKI factice de tests/gen_test_certs.sh)
pfx_case() {  # desc  motif  répertoire-de-tests/certs  [args]
  local desc="$1" pat="$2" d="$3"; shift 3
  assert_fail "check_certificate : ${desc}" "${pat}" \
    -i "${CONTAINER}" -e ansible_connection=local -e satellite_pfx_path="${CERTS}/${d}/server.pfx" "$@"
}
pfx_case "SAN d'un autre environnement (FQDN absent)" "FQDN absent du SAN" wrong
pfx_case "alias absent du SAN" "alias alias-satellite.invalid absent du SAN" noalias
pfx_case "chaîne sans racine" "chaîne incomplète" noroot
pfx_case "clé non appariée" "clé et certificat ne correspondent pas" mismatch
pfx_case "fichier qui n'est pas un PKCS#12" "PFX illisible" garbage
pfx_case "mauvais mot de passe (autre secret HPAM)" "ne déchiffre pas le PFX" test \
  -e satellite_pfx_password_hpam_title=satellite-test-secret
pfx_case "secret HPAM introuvable" "0 secret(s) de titre exactement égal" test \
  -e satellite_pfx_password_hpam_title=nothing-here
pfx_case "alias égal au FQDN" "l'alias doit différer du FQDN" test \
  -e satellite_alias=test-satellite.invalid
assert_fail "check_site_vars : alias non renseigné" "« satellite_alias » est vide" \
  -i "${CONTAINER}" -e ansible_connection=local -e "satellite_alias=''"

# d-bis) droits du PFX et de son répertoire (compte courant, 0600, répertoire 0700)
perm_case() {  # desc  mode-fichier  mode-répertoire  [propriétaire]
  local desc="$1" fm="$2" dm="$3" owner="${4:-}"
  rm -rf "${PERM:?}/d"; mkdir -p "${PERM}/d"
  cp "${CERTS}/test/server.pfx" "${PERM}/d/server.pfx"
  chmod "${fm}" "${PERM}/d/server.pfx"; chmod "${dm}" "${PERM}/d"
  [[ -n "${owner}" ]] && chown "${owner}" "${PERM}/d/server.pfx"
  assert_fail "check_certificate : ${desc}" "attendu fichier régulier de" \
    -i "${CONTAINER}" -e ansible_connection=local -e satellite_pfx_path="${PERM}/d/server.pfx"
}
perm_case "PFX en 0644" 0644 0700
perm_case "répertoire du PFX en 0755" 0600 0755
perm_case "PFX appartenant à un autre compte" 0600 0700 nobody
assert_fail "check_certificate : PFX absent" "attendu fichier régulier de" \
  -i "${CONTAINER}" -e ansible_connection=local -e satellite_pfx_path="${PERM}/absent/server.pfx"

# d-ter) PFX à l'ancien format : accepté, mais SIGNALÉ
out="$(ansible-playbook "${PROBE}" -e "${VM_FACTS}" -i "${CONTAINER}" -e ansible_connection=local \
  -e satellite_pfx_path="${CERTS}/test/server-legacy.pfx" 2>&1)"; rc=$?
if [[ ${rc} -eq 0 ]] && grep -qF "ANCIEN format" <<<"${out}"; then
  echo "OK  (succès attendu) : PFX ancien format accepté et signalé (-legacy)"
else
  echo "KO  : PFX ancien format — rc=${rc}" >&2; fails=$((fails + 1))
fi

# d-quater) aucun secret dans la sortie, même en -vvv
out="$(ansible-playbook "${PROBE}" -e "${VM_FACTS}" -i "${CONTAINER}" -e ansible_connection=local -vvv 2>&1)"
if grep -qE 'test-pfx-password|BEGIN PRIVATE KEY' <<<"${out}"; then
  echo "KO  : mot de passe du PFX ou clé privée dans la sortie -vvv" >&2; fails=$((fails + 1))
else
  echo "OK  : ni mot de passe du PFX ni clé privée dans la sortie -vvv"
fi

# e) organisation / emplacement initiaux vides -> refus
assert_fail "check_site_vars refuse une organisation vide" \
  "« satellite_initial_organization » est vide" \
  -i "${CONTAINER}" -e ansible_connection=local -e "satellite_initial_organization=''"
assert_fail "check_site_vars refuse un emplacement vide (espaces seuls)" \
  "« satellite_initial_location » est vide" \
  -i "${CONTAINER}" -e ansible_connection=local -e '{"satellite_initial_location": "   "}'

# f) libellé définitif affiché, dérivé comme Katello (suites hors [A-Za-z0-9_-] -> « _ »)
out="$(ansible-playbook "${PROBE}" -e "${VM_FACTS}" -i "${CONTAINER}" -e ansible_connection=local \
  -e '{"satellite_initial_organization": "AB C/D--e"}' 2>&1)"
if grep -qF "Libellé dérivé : « AB_C_D--e »" <<<"${out}"; then
  echo "OK  : libellé dérivé affiché (AB C/D--e -> AB_C_D--e)"
else
  echo "KO  : libellé dérivé absent ou faux" >&2; grep -F "Libellé" <<<"${out}" >&2; fails=$((fails + 1))
fi
out="$(ansible-playbook "${PROBE}" -e "${VM_FACTS}" -i "${CONTAINER}" -e ansible_connection=local \
  -e '{"satellite_initial_organization": "Société"}' 2>&1)"
if grep -qF "UUID aléatoire" <<<"${out}"; then
  echo "OK  : nom non ASCII -> libellé annoncé comme UUID aléatoire"
else
  echo "KO  : nom non ASCII non signalé" >&2; fails=$((fails + 1))
fi

# g) check_site_vars : URL HPAM de l'environnement (choisie par le code Q/P) vide -> refus
assert_fail "check_site_vars refuse l'URL HPAM vide de l'environnement" \
  "« hpam_base_url_qa » est vide" \
  -i "${CONTAINER}" -e ansible_connection=local -e "hpam_base_url_qa=''"
assert_fail "check_site_vars refuse un code d'instance HPAM vide (aucun défaut versionné)" \
  "« hpam_environment_code » est vide" \
  -i "${CONTAINER}" -e ansible_connection=local -e "hpam_environment_code=''"
assert_fail "check_site_vars refuse un code d'instance HPAM hors P/Q" \
  "hpam_environment_code = « q » : valeurs admises P ou Q" \
  -i "${CONTAINER}" -e ansible_connection=local -e hpam_environment_code=q
# TLS vérifié vers HPAM dès le début du preflight, adresse en échec nommée.
assert_fail "check_hpam_tls : AC non fournie -> instance HPAM nommée" \
  "Connexion TLS vérifiée impossible vers https://localhost:18443/api/public/v3 (instance HPAM « Q »)" \
  -i "${CONTAINER}" -e ansible_connection=local -e "hpam_ca_path=''"
assert_fail "check_hpam_tls : service de clé d'API injoignable -> adresse nommée" \
  "Connexion TLS vérifiée impossible vers https://localhost:18444/apikey (service de clé d'API)" \
  -i "${CONTAINER}" -e ansible_connection=local -e hpam_api_key_service_url=https://localhost:18444/apikey

# Dossiers HPAM sans antislash (nom du coffre seul) : refus bloquant, forme rappelée.
for v in satellite_pfx_password_hpam_folder satellite_admin_password_hpam_folder; do
  assert_fail "check_site_vars refuse ${v} sans antislash" \
    "« ${v} » = « CoffreSeul » ne contient pas d'antislash : forme attendue 'domaine\\\\NomDuCoffre'" \
    -i "${CONTAINER}" -e ansible_connection=local -e "${v}=CoffreSeul"
done

# Variables HPAM à null : refus explicite qui nomme la variable (optionnelle ou obligatoire).
assert_fail "check_site_vars refuse hpam_run_as_password à null" \
  "« hpam_run_as_password » est définie à null" \
  -i "${CONTAINER}" -e ansible_connection=local -e '{"hpam_run_as_password": null}'
assert_fail "check_site_vars refuse hpam_api_key_service_url à null" \
  "« hpam_api_key_service_url » est définie à null" \
  -i "${CONTAINER}" -e ansible_connection=local -e '{"hpam_api_key_service_url": null}'
assert_fail "check_site_vars refuse une variable obligatoire à null (pas « None »)" \
  "« satellite_alias » est vide" \
  -i "${CONTAINER}" -e ansible_connection=local -e '{"satellite_alias": null}'
assert_fail "check_site_vars refuse un seed attendu vide" \
  "« expected_seed » est vide" \
  -i "${CONTAINER}" -e ansible_connection=local -e "expected_seed=''"

# h) Prérequis système (check_system) — faits d'une VM conforme surchargés un par un.
sys_case() {  # desc  motif  [args]
  local desc="$1" pat="$2"; shift 2
  assert_fail "check_system : ${desc}" "${pat}" -i "${CONTAINER}" -e ansible_connection=local "$@"
}
sys_case "RAM sous 90 % de 20 Gio (18 000 Mio)" "RAM 18000 Mio < 18432 Mio" -e ansible_memtotal_mb=18000
sys_case "2 CPU" "CPU 2 < 4" -e ansible_processor_vcpus=2
sys_case "swap 2 Gio" "swap 2048 Mio < 4 Gio" -e ansible_swaptotal_mb=2048
sys_case "RHEL 8" "RHEL 8 (attendu 9)" -e ansible_distribution_major_version=8
sys_case "aarch64" "architecture aarch64" -e ansible_architecture=aarch64
G=1073741824
mounts() {  # dispo_racine_gio  dispo_var_gio  options_tmp
  python3 -c "import json,sys; G=${G}; print(json.dumps({'ansible_mounts': [
    {'mount': '/', 'options': 'rw', 'size_total': 60*G, 'size_available': float(sys.argv[1])*G},
    {'mount': '/var', 'options': 'rw', 'size_total': 20*G, 'size_available': float(sys.argv[2])*G},
    {'mount': '/tmp', 'options': sys.argv[3], 'size_total': 5*G, 'size_available': 4*G}]}))" "$@"
}
sys_case "/var/log : 5 Gio libres sur /var" "/var : 5.0 Gio libres < 10 Gio requis (/var/log)" -e "$(mounts 40 5 rw)"
sys_case "cumul sur / : /usr + /opt/puppetlabs (10,5) > 10,2 Gio" "/ : 10.2 Gio libres < 10.5 Gio requis (/usr + /opt/puppetlabs)" \
  -e "$(mounts 10.2 15 rw)"
sys_case "/tmp en noexec" "/tmp monté en noexec" -e "$(mounts 40 15 rw,nosuid,nodev,noexec)"
sys_case "aucun montage connu" "aucun point de montage trouvé pour /usr" -e '{"ansible_mounts": []}'
echo "test-satellite" > tests/stubs/.hostname_short
sys_case "hostname court ≠ hostname -f" "hostname = « test-satellite », hostname -f = « test-satellite.invalid »"
echo "TEST-SATELLITE.invalid" > tests/stubs/.hostname_short; echo "TEST-SATELLITE.invalid" > tests/stubs/.hostname_fqdn
sys_case "nom d'hôte en majuscules" "en minuscules" -e satellite_fqdn=TEST-SATELLITE.invalid
clear_stubs
echo "ANSI_X3.4-1968" > tests/stubs/.locale_charmap
sys_case "locale non UTF-8" "Encodage « ANSI_X3.4-1968 »"
clear_stubs
printf 'postgres\nfoo\n' > tests/stubs/.getent_sss
sys_case "compte postgres fourni par SSSD" "Comptes fournis par SSSD/AD : passwd/postgres, group/postgres"
clear_stubs

# h-bis) Horloge (chrony géré par rhel_post_install, vérifié ici)
echo unsynced > tests/stubs/.chrony
sys_case "horloge non synchronisée" "Leap status « Not synchronised »"
echo offset > tests/stubs/.chrony
sys_case "décalage de 2,5 s" "décalage 2.500000000 s"
clear_stubs; echo 1 > tests/stubs/.chrony_rc
sys_case "chronyd injoignable" "chronyc indisponible"
clear_stubs

# i) DNS (réel : --hostname/--add-host du conteneur)
assert_fail "check_dns : alias qui ne résout pas" "ne résout pas" \
  -i "${CONTAINER}" -e ansible_connection=local -e satellite_alias=nowhere-alias.invalid
assert_fail "check_dns : alias vers une autre adresse" "→ « 10.99.0.99 », attendu 10.99.0.10" \
  -i "${CONTAINER}" -e ansible_connection=local -e satellite_alias=elsewhere-alias.invalid
echo "alias-satellite.invalid" > tests/stubs/.hostname_short; echo "alias-satellite.invalid" > tests/stubs/.hostname_fqdn
assert_fail "check_dns : PTR qui ne revient pas sur le FQDN" "attendu « alias-satellite.invalid »" \
  -i "${CONTAINER}" -e ansible_connection=local -e satellite_fqdn=alias-satellite.invalid \
  -e satellite_alias=test-satellite.invalid
clear_stubs

# j) Racine du PFX absente du magasin de confiance de la cible
untrust_test_root >/dev/null
assert_fail "check_certificate : racine absente du magasin de la cible" "n'est pas une ancre active" \
  -i "${CONTAINER}" -e ansible_connection=local
trust_test_root >/dev/null

# k) Secrets (check_secrets) : admin lu dans HPAM dès le preflight ; RHSM conditionnel.
assert_fail "check_secrets : secret admin introuvable dans HPAM" "0 secret(s) de titre exactement égal" \
  -i "${CONTAINER}" -e ansible_connection=local -e satellite_admin_password_hpam_title=nothing-here
assert_fail "check_secrets : cible NON enregistrée sans clé d'activation" "La cible n'est PAS enregistrée" \
  -i "${CONTAINER}" -e ansible_connection=local -e "rhsm_activation_key=''"
echo 0 > tests/stubs/.sm_identity_rc   # cible déjà enregistrée (préparation du serveur)
out="$(ansible-playbook "${PROBE}" -e "${VM_FACTS}" -i "${CONTAINER}" -e ansible_connection=local \
  -e "rhsm_activation_key=''" -e "rhsm_org_id=''" 2>&1)"; rc=$?
rm -f tests/stubs/.sm_identity_rc
if [[ ${rc} -eq 0 ]] && grep -qF "aucune clé d'activation requise" <<<"${out}"; then
  echo "OK  (succès attendu) : cible déjà enregistrée -> ni org ID ni clé d'activation exigés"
else
  echo "KO  : cible enregistrée mais secrets RHSM exigés (rc=${rc})" >&2; fails=$((fails + 1))
fi

# l) Montages dédiés (check_mounts) : faits de la VM conforme modifiés volume par volume.
#    Avant ce cas, check_mounts était sauté sous simulate : un volume absent faisait planter
#    success_msg (templaté avant `that`) sur la VM, sans que le harnais l'ait jamais exercé.
vm_mounts() {  # opérations : drop:<point> | set:<point>:<clé>=<valeur> -> -e JSON
  python3 - "${VM_FACTS}" "$@" <<'PY'
import json, sys
G = 1073741824
mounts = json.loads(sys.argv[1])["ansible_mounts"]
for op in sys.argv[2:]:
    kind, rest = op.split(":", 1)
    if kind == "drop":
        mounts = [m for m in mounts if m["mount"] != rest]
    else:
        point, kv = rest.split(":", 1)
        k, v = kv.split("=", 1)
        for m in mounts:
            if m["mount"] == point:
                m[k] = int(float(v) * G) if k == "size_total" else v
print(json.dumps({"ansible_mounts": mounts}))
PY
}
mnt_case() {  # desc  motif  [opérations vm_mounts]
  local desc="$1" pat="$2"; shift 2
  assert_fail "check_mounts : ${desc}" "${pat}" \
    -i "${CONTAINER}" -e ansible_connection=local -e "$(vm_mounts "$@")"
}
mnt_case "/var/lib/pulp absent" \
  "/var/lib/pulp : n’est pas un point de montage dédié : lance d’abord playbooks/storage.yml" \
  drop:/var/lib/pulp
mnt_case "/var/lib/pgsql absent" \
  "/var/lib/pgsql : n’est pas un point de montage dédié : lance d’abord playbooks/storage.yml" \
  drop:/var/lib/pgsql
# Les deux absents : un message PAR volume, et jamais l'erreur Jinja constatée sur la VM.
out="$(ansible-playbook "${PROBE}" -e "${VM_FACTS}" -i "${CONTAINER}" -e ansible_connection=local \
  -e "$(vm_mounts drop:/var/lib/pulp drop:/var/lib/pgsql)" 2>&1)"; rc=$?
if [[ ${rc} -ne 0 ]] \
   && grep -qF "/var/lib/pulp : n’est pas un point de montage dédié" <<<"${out}" \
   && grep -qF "/var/lib/pgsql : n’est pas un point de montage dédié" <<<"${out}" \
   && ! grep -qF "has no element" <<<"${out}"; then
  echo "OK  (échec attendu) : check_mounts : deux volumes absents, un message clair par volume"
else
  echo "KO  : check_mounts : deux volumes absents — rc=${rc}" >&2
  grep -E "msg|element" <<<"${out}" | head -5 >&2; fails=$((fails + 1))
fi
mnt_case "/var/lib/pulp en ext4" "/var/lib/pulp : système de fichiers « ext4 », XFS obligatoire" \
  set:/var/lib/pulp:fstype=ext4
mnt_case "/var/lib/pgsql sous le minimum" "/var/lib/pgsql : 0.5 Gio < 1 Gio minimum" \
  set:/var/lib/pgsql:size_total=0.5
mnt_case "/var/lib/pulp sur le périphérique de /" \
  "/var/lib/pulp : même périphérique que / (/dev/mapper/rhel-root)" \
  set:/var/lib/pulp:device=/dev/mapper/rhel-root

# m) Débit disque (check_disk_throughput) : stub dd qui rejoue des sorties réelles. dd change
#    d'unité selon le débit ; l'ancien contrôle ne lisait que « MB/s » et affichait 0 sinon
#    (constaté : « 0 Mo/s » sur la VM pour 4,6 GB/s). Débit attendu = octets / durée / 10^6.
dd_case() {  # desc  fixture  motif-attendu  [motif-interdit]
  local desc="$1" fx="$2" pat="$3" bad="${4:-}"
  clear_stubs; echo "${fx}" > tests/stubs/.dd
  local out rc; out="$(ansible-playbook "${PROBE}" -e "${VM_FACTS}" -i "${CONTAINER}" -e ansible_connection=local 2>&1)"; rc=$?
  if [[ ${rc} -eq 0 ]] && grep -qF -- "${pat}" <<<"${out}" && { [[ -z "${bad}" ]] || ! grep -qF -- "${bad}" <<<"${out}"; }; then
    echo "OK  (succès attendu) : check_disk_throughput : ${desc}"
  else
    echo "KO  : check_disk_throughput : ${desc} — rc=${rc}" >&2; grep -F "bit" <<<"${out}" | tail -3 >&2
    fails=$((fails + 1))
  fi
}
dd_case "sortie en GB/s (4,6 GB/s) -> 4599.9 Mo/s, conforme" gbs \
  "Débit 4599.9 Mo/s sur /var/lib/pulp (seuil 80 Mo/s) : conforme." "AVERTISSEMENT : débit"
dd_case "sortie en MB/s (250 MB/s) -> conforme" mbs \
  "Débit 250.0 Mo/s sur /var/lib/pulp (seuil 80 Mo/s) : conforme." "AVERTISSEMENT : débit"
dd_case "sortie en MB/s sous le seuil (50 MB/s) -> avertissement, pas d'échec" mbs-slow \
  "AVERTISSEMENT : débit 50.0 Mo/s sur /var/lib/pulp, sous le seuil de 80 Mo/s"
dd_case "sortie en kB/s (67,1 kB/s) -> avertissement à 0.1 Mo/s" kbs \
  "AVERTISSEMENT : débit 0.1 Mo/s sur /var/lib/pulp, sous le seuil de 80 Mo/s"
dd_case "« 1 byte » et durée en notation scientifique -> lue" sci \
  "AVERTISSEMENT : débit 0.1 Mo/s"
clear_stubs; echo garbage > tests/stubs/.dd
assert_fail "check_disk_throughput : sortie illisible -> échec, jamais « 0 Mo/s »" \
  "Mesure du débit illisible sur /var/lib/pulp (dd rc=0)" -i "${CONTAINER}" -e ansible_connection=local
clear_stubs; echo nospace > tests/stubs/.dd; echo 1 > tests/stubs/.dd_rc
assert_fail "check_disk_throughput : dd en échec -> échec, cause affichée" \
  "No space left on device" -i "${CONTAINER}" -e ansible_connection=local
clear_stubs
rm -f tests/stubs/dd.log
assert_pass "check_disk_throughput : mesure par défaut" -i "${CONTAINER}" -e ansible_connection=local
if grep -qxF 'if=/dev/zero of=/var/lib/pulp/.preflight_iotest bs=1M count=256 oflag=direct conv=fdatasync ' tests/stubs/dd.log 2>/dev/null; then
  echo "OK  : dd appelé avec oflag=direct conv=fdatasync (256 Mio sur /var/lib/pulp)"
else
  echo "KO  : arguments de dd inattendus" >&2; cat tests/stubs/dd.log >&2; fails=$((fails + 1))
fi

# Référence : en simulate, tout ce qui est couvrable passe
assert_pass "preflight passe en simulate (happy path)" \
  -i "${CONTAINER}" -e ansible_connection=local

echo
if [[ ${fails} -eq 0 ]]; then
  echo "TOUS LES CAS OK"
else
  echo "${fails} cas en échec"
fi
exit $(( fails > 0 ))
