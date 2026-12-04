#!/usr/bin/env bash
# Lanceur CANONIQUE du harnais. La liste des suites obligatoires vit ICI, pas dans le
# Makefile. Raison : au tour où le Makefile a été tronqué, `make test` est resté vert alors
# qu'une suite (test-blocking) ne tournait pas — le harnais s'est menti à lui-même, le pire
# mode de défaillance. Ici, toute suite absente / non exécutable / manquante à l'appel =
# ROUGE. Un vert amputé est refusé.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Conteneur AlmaLinux 9 + ansible-core 2.14 obligatoires (cf. tests/lib/require_container.sh).
source "${REPO_ROOT}/tests/lib/require_container.sh"
cd "${REPO_ROOT}"

# Prérequis (setup, pas une suite d'assertions).
bash tests/gen_test_certs.sh >/dev/null || { echo "ÉCHEC : génération des certs de test"; exit 1; }

# ─── SUITES OBLIGATOIRES ───────────────────────────────────────────────────────────────
# Toute modification de cette liste est un acte délibéré. Une suite qui disparaît du disque
# sans disparaître d'ici → ROUGE (c'est le but).
REQUIRED_SUITES=(
  tests/test_vars_symmetry.sh
  tests/test_site_vars.sh
  tests/test_preflight_negatives.sh
  tests/test_certificates.sh
  tests/test_subscription.sh
  tests/test_installer_args.sh
  tests/test_post_checks.sh
  tests/test_hpam_read.sh
  tests/test_storage.sh
  tests/test_pretask_blocking.sh
  tests/test_run_wrapper.sh
  tests/test_no_secrets.sh
  tests/test_no_devpaths.sh
  tests/test_history_clean.sh
)

# 1) Présence + exécutabilité (un chmod oublié doit ROUGIR, pas passer).
problems=0
for s in "${REQUIRED_SUITES[@]}"; do
  if [[ ! -f "${s}" ]]; then
    echo "MANQUANTE      : ${s} (déclarée mais absente du disque)"; problems=1
  elif [[ ! -x "${s}" ]]; then
    echo "NON EXÉCUTABLE : ${s} (chmod +x oublié ?)"; problems=1
  fi
done

# 1-bis) Comparaison BIDIRECTIONNELLE liste ↔ disque. Sinon le garde-fou a l'angle mort
# qu'il corrige : un 9ᵉ test écrit demain mais oublié dans la liste ne tournerait jamais,
# avec un 8/8 vert trompeur. On découvre tous les tests/test_*.sh réels et on exige l'égalité.
mapfile -t _discovered < <(find tests -maxdepth 1 -type f -name 'test_*.sh' | sort)
undeclared="$(comm -23 \
  <(printf '%s\n' "${_discovered[@]}") \
  <(printf '%s\n' "${REQUIRED_SUITES[@]}" | sort))"
if [[ -n "${undeclared}" ]]; then
  echo "SUR LE DISQUE MAIS NON DÉCLARÉE (ne tournerait jamais) :"
  printf '  - %s\n' ${undeclared}
  problems=1
fi

if [[ ${problems} -ne 0 ]]; then
  echo
  echo "ROUGE : liste ≠ disque (suite absente, non exécutable, ou non déclarée) — vert amputé refusé."
  exit 1
fi

# 2) Exécution + comptage : les N attendues doivent TOUTES tourner ET passer.
expected=${#REQUIRED_SUITES[@]}
ran=0
failed=0
for s in "${REQUIRED_SUITES[@]}"; do
  echo "═══════════════════════ ${s} ═══════════════════════"
  if bash "${s}"; then
    ran=$((ran + 1))
  else
    failed=$((failed + 1))
    echo ">>> ÉCHEC : ${s}"
  fi
done

echo
echo "Suites attendues : ${expected} | exécutées : ${ran} | en échec : ${failed}"
if [[ ${ran} -ne ${expected} || ${failed} -ne 0 ]]; then
  echo "ROUGE : le compte ne correspond pas, ou une suite a échoué."
  exit 1
fi
echo "VERT : les ${expected} suites obligatoires ont toutes tourné et passé."
