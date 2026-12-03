#!/usr/bin/env bash
# Génère des certificats de test JETABLES pour le harnais. Jamais commis (.gitignore) :
# un cert jetable dans Git ressemble à un vrai et finit copié ailleurs.
#
#   tests/certs/test/  : CN/SAN = test-satellite.invalid  → le preflight doit PASSER
#   tests/certs/wrong/ : CN/SAN = wrong-satellite.invalid → le preflight doit ÉCHOUER
#
# Le cas négatif prouve que le contrôle « CN/SAN == FQDN » fonctionne réellement — sans
# lui, le contrôle le plus utile du preflight ne serait jamais exercé.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CERT_ROOT="${REPO_ROOT}/tests/certs"

gen_one() {
  local dir="$1" fqdn="$2"
  mkdir -p "${dir}"

  # Mini-CA jetable ; son certificat tient lieu de ca-bundle.crt.
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "${dir}/ca.key" -out "${dir}/ca-bundle.crt" \
    -subj "/CN=Test CA ${fqdn}" >/dev/null 2>&1

  # Clé + CSR serveur avec SAN (Satellite exige un SAN, pas seulement un CN).
  openssl req -newkey rsa:2048 -nodes \
    -keyout "${dir}/server.key" -out "${dir}/server.csr" \
    -subj "/CN=${fqdn}" -addext "subjectAltName=DNS:${fqdn}" >/dev/null 2>&1

  # Signature par la CA en conservant les extensions (dont le SAN).
  # -copy_extensions copy : openssl 3.x (RHEL 9). # À VÉRIFIER si openssl 1.x sur le poste.
  openssl x509 -req -in "${dir}/server.csr" \
    -CA "${dir}/ca-bundle.crt" -CAkey "${dir}/ca.key" -CAcreateserial \
    -days 3650 -copy_extensions copy \
    -out "${dir}/server.crt" >/dev/null 2>&1

  rm -f "${dir}/server.csr" "${dir}/ca.key" "${dir}/ca-bundle.srl"
  chmod 600 "${dir}/server.key"
  echo "Généré : ${dir} (CN/SAN=${fqdn})"
}

# Faux serveur HPAM : AC dédiée (ca.crt) + certificat serveur pour localhost/127.0.0.1.
gen_hpam() {
  local dir="${CERT_ROOT}/hpam"
  mkdir -p "${dir}"
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "${dir}/ca.key" -out "${dir}/ca.crt" -subj "/CN=Test HPAM CA" >/dev/null 2>&1
  openssl req -newkey rsa:2048 -nodes -keyout "${dir}/server.key" -out "${dir}/server.csr" \
    -subj "/CN=localhost" -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" >/dev/null 2>&1
  openssl x509 -req -in "${dir}/server.csr" -CA "${dir}/ca.crt" -CAkey "${dir}/ca.key" \
    -CAcreateserial -days 3650 -copy_extensions copy -out "${dir}/server.crt" >/dev/null 2>&1
  rm -f "${dir}/server.csr" "${dir}/ca.key" "${dir}/ca.srl"
  chmod 600 "${dir}/server.key"
  echo "Généré : ${dir} (faux HPAM, localhost)"
}

gen_one "${CERT_ROOT}/test"  "test-satellite.invalid"
gen_one "${CERT_ROOT}/wrong" "wrong-satellite.invalid"
gen_hpam
