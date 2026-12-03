#!/usr/bin/env bash
# Outil PFX (PKCS#12) du dépôt. UNE source pour la lecture du PFX, utilisée à deux endroits :
#   probe   PFX          nœud de contrôle (preflight) : contrôles, AUCUN fichier secret écrit
#   extract PFX DESTDIR  cible (rôle certificates)    : server.key / server.crt / ca-bundle.crt
#   root    PFX          nœud de contrôle (preflight) : certificat RACINE de la chaîne (public)
#
# MOT DE PASSE : première ligne de stdin, jamais en argument ni en variable d'environnement
# (visibles dans `ps` et /proc/<pid>/environ). Il est transmis à chaque openssl par un
# descripteur (-passin fd:3) alimenté par printf (builtin : pas de processus, pas d'argv).
# La clé privée ne transite que par des tubes et n'est écrite qu'en 0600 (umask 077), dans
# DESTDIR, en mode extract uniquement.
#
# Format ancien (chiffrement Windows historique, RC2/3DES + MAC SHA1) : openssl 3 le refuse
# sans -legacy (« unsupported … RC2-40-CBC »). On essaie d'abord sans, puis avec -legacy,
# EXPLICITEMENT, et on le signale (FORMAT=legacy) : jamais de repli silencieux.
#
# Sortie : lignes CLÉ=valeur sur stdout, sans secret. Codes retour :
#   0 OK | 2 usage | 10 mot de passe refusé | 11 fichier absent/illisible/pas un PKCS#12
#   12 format ancien illisible même avec -legacy | 13 contenu non conforme (extract) | 14 erreur openssl
set -uo pipefail
umask 077

usage() { echo "usage: $0 probe PFX | root PFX | extract PFX DESTDIR  (mot de passe sur stdin)" >&2; exit 2; }
[[ $# -ge 2 ]] || usage
MODE="$1" PFX="$2" DEST="${3:-}"
[[ "${MODE}" == probe || "${MODE}" == root || ( "${MODE}" == extract && -n "${DEST}" ) ]] || usage

IFS= read -r PW || true
[[ -r "${PFX}" && -f "${PFX}" ]] || { echo "ERREUR=PFX absent ou illisible : ${PFX}" >&2; exit 11; }

LEGACY=()
p12() {  # openssl pkcs12 sur le PFX, mot de passe par fd 3
  openssl pkcs12 "${LEGACY[@]}" -in "${PFX}" -passin fd:3 "$@" 3< <(printf '%s\n' "${PW}")
}

# ── Détection du format et du mot de passe ───────────────────────────────────────────────
err="$(p12 -noout 2>&1 >/dev/null)"; rc=$?
if [[ ${rc} -eq 0 ]]; then
  FORMAT=modern
elif [[ "${err}" == *"invalid password"* ]]; then
  echo "ERREUR=mot de passe refusé par le PFX (Mac verify error)" >&2; exit 10
elif [[ "${err}" == *"unsupported"* ]]; then
  LEGACY=(-legacy)
  err="$(p12 -noout 2>&1 >/dev/null)"; rc=$?
  if [[ ${rc} -eq 0 ]]; then
    FORMAT=legacy
  elif [[ "${err}" == *"invalid password"* ]]; then
    echo "ERREUR=mot de passe refusé par le PFX (Mac verify error)" >&2; exit 10
  else
    echo "ERREUR=PFX au format ancien illisible même avec -legacy : $(head -1 <<<"${err}")" >&2; exit 12
  fi
else
  echo "ERREUR=fichier illisible ou non PKCS#12 : $(head -1 <<<"${err}")" >&2; exit 11
fi
[[ "${MODE}" == root ]] || echo "FORMAT=${FORMAT}"

work="$(mktemp -d "${TMPDIR:-/tmp}/pfx_tool.XXXXXX")" || exit 14
trap 'rm -rf "${work}"' EXIT

# Certificat feuille et chaîne : publics, écrits en temporaire pour les contrôles.
p12 -clcerts -nokeys 2>/dev/null | openssl x509 -out "${work}/server.crt" 2>/dev/null \
  || { echo "ERREUR=aucun certificat serveur dans le PFX" >&2; exit 13; }
p12 -cacerts -nokeys 2>/dev/null | sed -n '/-----BEGIN CERTIFICATE-----/,/-----END CERTIFICATE-----/p' \
  > "${work}/chain.raw"

# Chaîne réordonnée : intermédiaire(s) d'abord, racine (auto-signée) en dernier.
awk -v d="${work}" '/-----BEGIN CERTIFICATE-----/{n++} {print > (d "/ca-" n ".pem")}' "${work}/chain.raw"
inter=() roots=()
for f in "${work}"/ca-*.pem; do
  [[ -e "${f}" ]] || continue
  mapfile -t h < <(openssl x509 -in "${f}" -noout -subject_hash -issuer_hash)
  if [[ "${h[0]}" == "${h[1]}" ]]; then roots+=("${f}"); else inter+=("${f}"); fi
done
cat "${inter[@]}" "${roots[@]}" > "${work}/ca-bundle.crt" 2>/dev/null
if [[ "${MODE}" == root ]]; then
  [[ ${#roots[@]} -eq 1 ]] || { echo "ERREUR=${#roots[@]} racine(s) dans le PFX (1 attendue)" >&2; exit 13; }
  cat "${roots[0]}"; exit 0
fi
echo "CHAIN_INTERMEDIATES=${#inter[@]}"
[[ ${#roots[@]} -ge 1 ]] && echo "ROOT_CN=$(openssl x509 -in "${roots[0]}" -noout -subject -nameopt RFC2253 \
  | sed -n 's/^subject=//p' | tr ',' '\n' | sed -n 's/^CN=//p')"
echo "CHAIN_ROOTS=${#roots[@]}"

# Correspondance clé / certificat par comparaison des clés publiques. La clé privée ne
# passe que par un tube vers `openssl pkey -pubout`.
leaf_pub="$(openssl x509 -in "${work}/server.crt" -noout -pubkey 2>/dev/null)"
key_pub="$(p12 -nocerts -nodes 2>/dev/null | openssl pkey -pubout 2>/dev/null)"
if [[ -n "${key_pub}" && "${key_pub}" == "${leaf_pub}" ]]; then echo "KEY_MATCH=yes"; else echo "KEY_MATCH=no"; fi

# Identité : CN et SAN DNS (une ligne par nom), expiration, vérification de chaîne comme
# katello-certs-check (sans magasin système, usage serveur TLS).
openssl x509 -in "${work}/server.crt" -noout -subject -nameopt RFC2253 2>/dev/null \
  | sed -n 's/^subject=//p' | tr ',' '\n' | sed -n 's/^CN=/SUBJECT_CN=/p'
openssl x509 -in "${work}/server.crt" -noout -ext subjectAltName 2>/dev/null \
  | tail -n +2 | tr ',' '\n' | sed -n 's/^[[:space:]]*DNS:/SAN_DNS=/p'
if openssl x509 -in "${work}/server.crt" -noout -checkend 0 >/dev/null 2>&1; then
  echo "EXPIRED=no"
else
  echo "EXPIRED=yes"
fi
echo "NOT_AFTER=$(openssl x509 -in "${work}/server.crt" -noout -enddate | sed 's/^notAfter=//')"
if [[ -s "${work}/ca-bundle.crt" ]] && openssl verify -no-CApath -no-CAstore \
     -CAfile "${work}/ca-bundle.crt" -purpose sslserver "${work}/server.crt" >/dev/null 2>&1; then
  echo "CHAIN_VERIFY=ok"
else
  echo "CHAIN_VERIFY=fail"
fi

[[ "${MODE}" == probe ]] && exit 0

# ── extract : écrit les trois fichiers, SEULEMENT si leur contenu change ─────────────────
# Clé normalisée en PKCS#8 non chiffrée (doc Satellite : pas de passphrase), sans les
# « Bag Attributes » du PKCS#12.
[[ -n "${key_pub}" && "${key_pub}" == "${leaf_pub}" ]] \
  || { echo "ERREUR=la clé du PFX ne correspond pas à son certificat" >&2; exit 13; }
[[ ${#roots[@]} -ge 1 && ${#inter[@]} -ge 1 ]] \
  || { echo "ERREUR=chaîne incomplète dans le PFX (intermédiaire + racine attendus)" >&2; exit 13; }
p12 -nocerts -nodes 2>/dev/null | openssl pkey -out "${work}/server.key" 2>/dev/null \
  || { echo "ERREUR=extraction de la clé impossible" >&2; exit 14; }

[[ -d "${DEST}" ]] || { echo "ERREUR=répertoire cible absent : ${DEST}" >&2; exit 14; }
changed=()
for f in server.key server.crt ca-bundle.crt; do
  if ! cmp -s "${work}/${f}" "${DEST}/${f}"; then
    install -m 0600 "${work}/${f}" "${DEST}/${f}" || { echo "ERREUR=écriture de ${f}" >&2; exit 14; }
    changed+=("${f}")
  fi
done
echo "CHANGED=${changed[*]:-none}"
