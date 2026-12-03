#!/usr/bin/env bash
# Génère la PKI de test JETABLE du harnais. Jamais commise (.gitignore) : un certificat
# jetable dans Git ressemble à un vrai et finit copié ailleurs. AUCUN vrai certificat, aucun
# vrai secret : tout est fabriqué ici par openssl, avec un mot de passe factice.
#
# PKI à trois niveaux comme en production : racine → intermédiaire → serveur.
# PFX (mot de passe factice TEST_PFX_PASSWORD, servi par le faux HPAM) :
#   test/server.pfx          FQDN + alias, chaîne intermédiaire + racine   → doit PASSER
#   test/server-legacy.pfx   idem, ancien format (-legacy, RC2/3DES/SHA1)   → PASSE, signalé
#   wrong/server.pfx         CN/SAN d'un autre environnement               → ÉCHEC SAN
#   noalias/server.pfx       FQDN seul, sans l'alias                       → ÉCHEC alias
#   noroot/server.pfx        chaîne sans la racine                         → ÉCHEC chaîne
#   mismatch/server.pfx      clé qui ne correspond pas au certificat       → ÉCHEC clé
#   garbage/server.pfx       pas un PKCS#12                                → ÉCHEC lecture
# Faux serveur HPAM : hpam/{ca.crt,server.crt,server.key} pour localhost.
#
# Tous les répertoires en 0700 et fichiers en 0600 : c'est ce qu'exige le preflight.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CERT_ROOT="${REPO_ROOT}/tests/certs"
# Mot de passe FACTICE. Doit rester identique à celui que sert tests/fixtures/fake_hpam.py.
TEST_PFX_PASSWORD="test-pfx-password"
FQDN="test-satellite.invalid"
ALIAS="alias-satellite.invalid"

umask 077
rm -rf "${CERT_ROOT}"
mkdir -p "${CERT_ROOT}"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# ── AC racine et intermédiaire ───────────────────────────────────────────────────────────
printf '%s\n' "basicConstraints=critical,CA:TRUE" "keyUsage=critical,keyCertSign,cRLSign" \
  "subjectKeyIdentifier=hash" > "${work}/root.ext"
printf '%s\n' "basicConstraints=critical,CA:TRUE,pathlen:0" "keyUsage=critical,keyCertSign,cRLSign" \
  "subjectKeyIdentifier=hash" "authorityKeyIdentifier=keyid" > "${work}/inter.ext"
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -keyout "${work}/root.key" \
  -out "${work}/root.crt" -subj "/CN=Test Root CA" -addext "basicConstraints=critical,CA:TRUE" \
  -addext "keyUsage=critical,keyCertSign,cRLSign" >/dev/null 2>&1
openssl req -newkey rsa:2048 -nodes -keyout "${work}/inter.key" -out "${work}/inter.csr" \
  -subj "/CN=Test Issuing CA" >/dev/null 2>&1
openssl x509 -req -in "${work}/inter.csr" -CA "${work}/root.crt" -CAkey "${work}/root.key" \
  -CAcreateserial -days 3650 -extfile "${work}/inter.ext" -out "${work}/inter.crt" >/dev/null 2>&1

# ── Certificat serveur signé par l'intermédiaire (exigences Satellite : SAN, keyEncipherment)
leaf() {  # nom  "DNS:a,DNS:b"  CN  [n° de série fixe]
  local n="$1" san="$2" cn="$3" serial="${4:-}"
  printf '%s\n' "basicConstraints=CA:FALSE" "keyUsage=digitalSignature,keyEncipherment" \
    "extendedKeyUsage=serverAuth,clientAuth" "subjectAltName=${san}" > "${work}/${n}.ext"
  openssl req -newkey rsa:2048 -nodes -keyout "${work}/${n}.key" -out "${work}/${n}.csr" \
    -subj "/CN=${cn}" >/dev/null 2>&1
  openssl x509 -req -in "${work}/${n}.csr" -CA "${work}/inter.crt" -CAkey "${work}/inter.key" \
    $([[ -n "${serial}" ]] && echo "-set_serial ${serial}" || echo "-CAcreateserial") \
    -days 825 -extfile "${work}/${n}.ext" -out "${work}/${n}.crt" >/dev/null 2>&1
}
pfx() {  # répertoire  feuille  fichier-chaîne  [options openssl]
  local d="${CERT_ROOT}/$1" n="$2" chain="$3"; shift 3
  mkdir -p "${d}"
  openssl pkcs12 -export "$@" -inkey "${work}/${n}.key" -in "${work}/${n}.crt" \
    -certfile "${chain}" -passout "pass:${TEST_PFX_PASSWORD}" -out "${d}/server.pfx"
}

cat "${work}/inter.crt" "${work}/root.crt" > "${work}/chain.pem"
# Racine publique, à installer dans le magasin de confiance du conteneur (VM « conforme »).
mkdir -p "${CERT_ROOT}/pki"; cp "${work}/root.crt" "${CERT_ROOT}/pki/root.crt"

leaf good "DNS:${FQDN},DNS:${ALIAS}" "${ALIAS}"
pfx test good "${work}/chain.pem"
openssl pkcs12 -export -legacy -inkey "${work}/good.key" -in "${work}/good.crt" \
  -certfile "${work}/chain.pem" -passout "pass:${TEST_PFX_PASSWORD}" -out "${CERT_ROOT}/test/server-legacy.pfx"

leaf wrong "DNS:wrong-satellite.invalid,DNS:${ALIAS}" "wrong-satellite.invalid"
pfx wrong wrong "${work}/chain.pem"

leaf noalias "DNS:${FQDN}" "${FQDN}"
pfx noalias noalias "${work}/chain.pem"

pfx noroot good "${work}/inter.crt"

# Clé non appariée. openssl et python3-cryptography refusent d'EXPORTER une clé qui ne
# correspond pas au certificat ; on fabrique donc le cas : PFX sans chiffrement ni MAC
# (test uniquement), puis remplacement, octet pour octet, du certificat par un « jumeau » de
# même longueur (même sujet, même SAN, même n° de série) signé pour une AUTRE clé. Le lien
# localKeyID reste en place : le PFX associe la clé A au certificat B.
leaf twinA "DNS:${FQDN},DNS:${ALIAS}" "${ALIAS}" 4242
leaf twinB "DNS:${FQDN},DNS:${ALIAS}" "${ALIAS}" 4242
mkdir -p "${CERT_ROOT}/mismatch"
openssl pkcs12 -export -keypbe NONE -certpbe NONE -nomac -inkey "${work}/twinA.key" \
  -in "${work}/twinA.crt" -certfile "${work}/chain.pem" -passout "pass:${TEST_PFX_PASSWORD}" \
  -out "${work}/twin.pfx"
openssl x509 -in "${work}/twinA.crt" -outform DER -out "${work}/twinA.der"
openssl x509 -in "${work}/twinB.crt" -outform DER -out "${work}/twinB.der"
python3 -c '
import sys
pfx, a, b = (open(p, "rb").read() for p in sys.argv[1:4])
assert len(a) == len(b), "jumeaux de longueurs différentes"
assert pfx.count(a) == 1, "certificat introuvable (ou en double) dans le PFX non chiffré"
open(sys.argv[4], "wb").write(pfx.replace(a, b))
' "${work}/twin.pfx" "${work}/twinA.der" "${work}/twinB.der" "${CERT_ROOT}/mismatch/server.pfx"

mkdir -p "${CERT_ROOT}/garbage"
echo "ceci n'est pas un PKCS#12" > "${CERT_ROOT}/garbage/server.pfx"

# ── Faux Foreman (API du Satellite) : certificat pour localhost signé par l'intermédiaire
# de test → vérifié par la racine de test installée dans le magasin du conteneur.
leaf foreman "DNS:localhost,IP:127.0.0.1" "localhost"
mkdir -p "${CERT_ROOT}/foreman"
cat "${work}/foreman.crt" "${work}/inter.crt" > "${CERT_ROOT}/foreman/chain.crt"
cp "${work}/foreman.key" "${CERT_ROOT}/foreman/server.key"

# ── Faux serveur HPAM ────────────────────────────────────────────────────────────────────
d="${CERT_ROOT}/hpam"; mkdir -p "${d}"
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -keyout "${work}/hca.key" \
  -out "${d}/ca.crt" -subj "/CN=Test HPAM CA" >/dev/null 2>&1
openssl req -newkey rsa:2048 -nodes -keyout "${d}/server.key" -out "${work}/h.csr" \
  -subj "/CN=localhost" -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" >/dev/null 2>&1
openssl x509 -req -in "${work}/h.csr" -CA "${d}/ca.crt" -CAkey "${work}/hca.key" \
  -CAcreateserial -days 3650 -copy_extensions copy -out "${d}/server.crt" >/dev/null 2>&1
rm -f "${d}/ca.srl"

chmod -R go-rwx "${CERT_ROOT}"
echo "PKI de test générée sous ${CERT_ROOT} (factice, jamais commise)"
