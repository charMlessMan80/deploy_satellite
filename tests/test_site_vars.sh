#!/usr/bin/env bash
# Variables du site : la production ne doit pas diverger de la qualification sans qu'on le
# voie, et aucune valeur du site ne doit entrer dans le dépôt (public).
#   1. aucun 99-site.yml suivi par git ; chacun serait ignoré (.gitignore) ;
#   2. group_vars VERSIONNÉES (sans 99-site.yml ni vault.yml) chargées par Ansible pour
#      CHAQUE environnement réel : toutes les variables obligatoires y sont déclarées ;
#   3. satellite_prod et satellite_qual déclarent exactement les mêmes clés ;
#   4. les variables du site y sont VIDES (aucune valeur réelle versionnée) ;
#   5. les modèles 99-site.yml.example citent chaque variable du site.
# Liste des variables du site : SOURCE UNIQUE preflight_required_site_vars
# (roles/preflight/defaults/main.yml), la même que celle du contrôle du preflight.
# Auto-contrôle : les mêmes vérifications DOIVENT échouer sur une copie rendue divergente.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"

WORK="$(mktemp -d)"; trap 'rm -rf "${WORK}"' EXIT
fails=0
ok() { echo "OK  : $*"; }
ko() { echo "KO  : $*"; fails=$((fails + 1)); }

# 1. Aucun 99-site.yml suivi ; tous ignorés.
tracked="$(git ls-files | grep -E '(^|/)99-site\.ya?ml$' || true)"
[[ -z "${tracked}" ]] && ok "aucun 99-site.yml suivi par git" || ko "99-site.yml SUIVI : ${tracked}"
for d in inventory/group_vars/*/; do
  git check-ignore -q "${d}99-site.yml" || ko "${d}99-site.yml ne serait PAS ignoré par git"
done
ok "tout 99-site.yml de inventory/group_vars/* est ignoré"

# Variables du site (source unique) + structure obligatoire.
mapfile -t SITE < <(python3 -c '
import yaml; print("\n".join(yaml.safe_load(open("roles/preflight/defaults/main.yml"))["preflight_required_site_vars"]))')
SITE+=(hpam_base_url_qa hpam_base_url_prod storage_device)
STRUCT=(env_name hpam_environment_code pulp_min_size_gb pgsql_min_size_gb ansible_host
        storage_min_disk_gib storage_pgsql_size_gib)

check_tree() {  # racine d'une copie de inventory/ -> lignes « KO … » sur stdout
  local inv="$1" env host keys v
  for env in qual prod; do
    host="satellite-${env}"
    keys="$(ansible-inventory -i "${inv}/${env}.yml" --host "${host}" 2>/dev/null \
            | python3 -c 'import json,sys; d=json.load(sys.stdin); [print(f"{k}\t{json.dumps(v)}") for k,v in d.items()]')"
    [[ -n "${keys}" ]] || { echo "KO ${env} : inventaire illisible"; continue; }
    for v in "${SITE[@]}" "${STRUCT[@]}"; do
      grep -q "^${v}"$'\t' <<<"${keys}" || echo "KO ${env} : ${v} non déclarée dans les group_vars versionnées"
    done
    for v in "${SITE[@]}"; do
      grep -q "^${v}"$'\t""$' <<<"${keys}" || { grep -q "^${v}"$'\t' <<<"${keys}" \
        && echo "KO ${env} : ${v} a une valeur versionnée (doit être vide : 99-site.yml)"; }
    done
  done
  python3 - "${inv}" <<'PY'
import glob, os, sys, yaml
def keys(g):
    k = set()
    for f in glob.glob(os.path.join(sys.argv[1], "group_vars", g, "*.yml")):
        if os.path.basename(f) in ("99-site.yml", "vault.yml"):
            continue
        k |= set((yaml.safe_load(open(f)) or {}).keys())
    return k
p, q = keys("satellite_prod"), keys("satellite_qual")
for k in sorted(p - q): print(f"KO divergence : {k} déclarée en prod, absente en qual")
for k in sorted(q - p): print(f"KO divergence : {k} déclarée en qual, absente en prod")
PY
}

copy_versioned() {  # destination -> copie de inventory/ SANS 99-site.yml ni vault.yml
  mkdir -p "$1"; cp -r inventory/. "$1/"
  find "$1" \( -name '99-site.yml' -o -name 'vault.yml' \) -delete
}

# 2 + 3 + 4 sur les group_vars versionnées réelles.
copy_versioned "${WORK}/real"
out="$(check_tree "${WORK}/real")"
if [[ -z "${out}" ]]; then
  ok "prod et qual : ${#SITE[@]} variables du site + ${#STRUCT[@]} de structure déclarées, vides, mêmes clés"
else
  ko "group_vars versionnées non conformes :"; sed 's/^/      /' <<<"${out}"
fi

# 2-bis. Un 99-site.yml déposé L'EMPORTE sur les valeurs vides versionnées (ordre de
#        chargement alphabétique : 00-main.yml puis 99-site.yml ; avec main.yml, c'était
#        l'inverse et les valeurs du site étaient écrasées en silence).
copy_versioned "${WORK}/site"
for env in qual prod; do
  echo 'satellite_fqdn: "site-value.invalid"' > "${WORK}/site/group_vars/satellite_${env}/99-site.yml"
  got="$(ansible-inventory -i "${WORK}/site/${env}.yml" --host "satellite-${env}" 2>/dev/null \
         | python3 -c 'import json,sys; print(json.load(sys.stdin).get("satellite_fqdn"))')"
  [[ "${got}" == "site-value.invalid" ]] && ok "${env} : 99-site.yml l'emporte sur 00-main.yml" \
    || ko "${env} : 99-site.yml écrasé (satellite_fqdn = « ${got} »)"
done

# 5. Modèles 99-site.yml.example : chaque variable du site y est citée (commentée).
for v in "${SITE[@]}"; do
  grep -qE "^# ${v}:" inventory/group_vars/*/99-site.yml.example || ko "${v} absente des modèles 99-site.yml.example"
done
for env in qual prod; do
  grep -qvE '^(#|[[:space:]]*$)' "inventory/group_vars/satellite_${env}/99-site.yml.example" \
    && ko "modèle satellite_${env} : ligne non commentée (aucune valeur active versionnée)"
done
ok "modèles 99-site.yml.example complets et entièrement commentés"

# Auto-contrôle : copie volontairement divergente -> les vérifications DOIVENT échouer.
copy_versioned "${WORK}/bad"
sed -i '/^satellite_alias:/d' "${WORK}/bad/group_vars/satellite_prod/00-main.yml"
sed -i 's/^expected_seed: ""/expected_seed: "valeur-versionnee"/' "${WORK}/bad/group_vars/satellite_qual/00-main.yml"
out="$(check_tree "${WORK}/bad")"
if grep -q "prod : satellite_alias non déclarée" <<<"${out}" \
   && grep -q "divergence : satellite_alias déclarée en qual, absente en prod" <<<"${out}" \
   && grep -q "qual : expected_seed a une valeur versionnée" <<<"${out}"; then
  ok "(auto-contrôle) clé manquante en prod, divergence et valeur versionnée détectées"
else
  ko "auto-contrôle : la copie divergente n'est pas détectée"; sed 's/^/      /' <<<"${out}"
fi

echo
if [[ ${fails} -eq 0 ]]; then echo "TOUS LES CAS OK"; else echo "${fails} cas en échec"; fi
exit $(( fails > 0 ))
