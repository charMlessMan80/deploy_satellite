#!/usr/bin/env python3
"""Faux serveur HPAM (BeyondTrust Password Safe) pour le harnais. HTTPS uniquement.

Usage : fake_hpam.py PORT CERT KEY LOG
Ne renvoie que des secrets FACTICES. Comportement piloté par le titre demandé :
  satellite-test-secret  -> 1 secret exact (réponse en liste)
  single-object          -> 1 secret exact (réponse en objet seul, pas en liste)
  dup-title              -> 2 secrets de même titre exact (ambigu)
  prefix                 -> 1 secret dont le titre COMMENCE par « prefix » (pas exact)
  empty-pass             -> 1 secret exact au mot de passe vide
  satellite-test-pfx     -> mot de passe des PFX de test
  autre                  -> aucun résultat
Instance « qui refuse » : préfixe /refuse/ devant /api/public/v3 → 401 à l'ouverture de
session (clé d'API pourtant obtenue), comme une mauvaise instance HPAM (hpam_environment_code).
Chaque requête est journalisée (méthode + chemin) dans LOG, pour vérifier la déconnexion.
"""
import json
import ssl
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlparse

PORT, CERT, KEY, LOG = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]

SECRETS = {
    "satellite-test-secret": [{"Id": "101", "Title": "satellite-test-secret"}],
    "single-object": {"Id": "102", "Title": "single-object"},
    "dup-title": [{"Id": "103", "Title": "dup-title"}, {"Id": "104", "Title": "dup-title"}],
    "prefix": [{"Id": "105", "Title": "prefix-and-more"}],
    "empty-pass": [{"Id": "106", "Title": "empty-pass"}],
    "satellite-test-pfx": [{"Id": "107", "Title": "satellite-test-pfx"}],
    "satellite-test-admin": [{"Id": "108", "Title": "satellite-test-admin"}],
}
DETAILS = {
    "101": {"Username": "svc-test", "Password": "FAKE-HPAM-SECRET-101"},
    "102": {"Username": "svc-test", "Password": "FAKE-HPAM-SECRET-102"},
    "106": {"Username": "svc-test", "Password": ""},
    # Mot de passe FACTICE des PFX de test : identique à TEST_PFX_PASSWORD (gen_test_certs.sh).
    "107": {"Username": "", "Password": "test-pfx-password"},
    # Mot de passe admin Satellite FACTICE (faux Foreman : tests/fixtures/fake_foreman.py).
    "108": {"Username": "admin", "Password": "Fake-Real-Admin-108"},
}


class Handler(BaseHTTPRequestHandler):
    def _log(self):
        with open(LOG, "a", encoding="utf-8") as fh:
            url = urlparse(self.path)
            fh.write(f"{self.command} {url.path} {url.query}\n")

    def _json(self, obj, status=200, cookie=False):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        if cookie:
            self.send_header("Set-Cookie", "ASP.NET_SessionId=fake-session; Path=/")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):  # noqa: N802
        self._log()
        url = urlparse(self.path)
        if url.path.startswith("/apikey/API_"):
            return self._json({"Value": "fake-api-key"})
        if url.path == "/api/public/v3/Secrets-Safe/Secrets":
            title = parse_qs(url.query).get("Title", [""])[0]
            return self._json(SECRETS.get(title, []))
        if url.path.startswith("/api/public/v3/Secrets-Safe/secrets/"):
            sid = url.path.rsplit("/", 1)[1]
            if sid in DETAILS:
                return self._json(DETAILS[sid])
            return self._json({"error": "not found"}, status=404)
        return self._json({"error": "unknown"}, status=404)

    def do_POST(self):  # noqa: N802
        self._log()
        path = urlparse(self.path).path
        if path == "/refuse/api/public/v3/Auth/SignAppin":
            return self._json({"error": "Unauthorized"}, status=401)
        if path == "/api/public/v3/Auth/SignAppin":
            return self._json({"UserId": 42}, cookie=True)
        if path == "/api/public/v3/Auth/Signout":
            self.send_response(204)
            self.end_headers()
            return None
        return self._json({"error": "unknown"}, status=404)

    def log_message(self, *args):  # silence stderr
        pass


ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(CERT, KEY)
srv = HTTPServer(("127.0.0.1", PORT), Handler)
srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
srv.serve_forever()
