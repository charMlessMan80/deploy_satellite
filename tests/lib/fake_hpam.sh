#!/usr/bin/env bash
# Sourcé par les suites qui jouent le preflight ou le rôle certificates (lecture HPAM du
# mot de passe du PFX) : démarre le faux serveur HPAM HTTPS (tests/fixtures/fake_hpam.py)
# sur 127.0.0.1:18443, AC de test tests/certs/hpam/ca.crt (cf. double de test).
#   start_fake_hpam   -> exporte FAKE_HPAM_PID et FAKE_HPAM_LOG
#   stop_fake_hpam    -> à appeler dans le trap EXIT de la suite
start_fake_hpam() {
  [[ -f tests/certs/hpam/server.crt ]] || { echo "Certs de test absents — make test-certs" >&2; exit 2; }
  FAKE_HPAM_LOG="$(mktemp /tmp/fake_hpam.XXXXXX.log)"
  python3 tests/fixtures/fake_hpam.py 18443 tests/certs/hpam/server.crt \
    tests/certs/hpam/server.key "${FAKE_HPAM_LOG}" &
  FAKE_HPAM_PID=$!
  local _
  for _ in $(seq 50); do
    (exec 3<>/dev/tcp/127.0.0.1/18443) 2>/dev/null && return 0
    sleep 0.1
  done
  echo "Faux serveur HPAM injoignable" >&2; exit 2
}
stop_fake_hpam() {
  [[ -n "${FAKE_HPAM_PID:-}" ]] && kill "${FAKE_HPAM_PID}" 2>/dev/null
  [[ -n "${FAKE_HPAM_LOG:-}" ]] && rm -f "${FAKE_HPAM_LOG}"
  return 0
}
