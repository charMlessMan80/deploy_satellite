#!/usr/bin/env python3
"""Faux Foreman (API du Satellite) pour le harnais. HTTPS uniquement, secrets FACTICES.

Usage : fake_foreman.py PORT CERTCHAIN KEY PASSFILE LOG
PASSFILE contient le mot de passe COURANT de « admin » (posé par le stub satellite-installer,
modifié par un PUT valide). Comportement calqué sur Foreman 3.18 :
  GET /api/users/current        Basic admin:<courant> → 200 {"id": 4, "login": "admin"} ; sinon 401
  PUT /api/users/4              Basic valide ET user.current_password == courant
                                ET password == password_confirmation → change, 200 ; sinon 401/422
Journal LOG : méthode, chemin, statut. JAMAIS d'en-tête Authorization ni de corps.
"""
import base64
import json
import ssl
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT, CHAIN, KEY, PASSFILE, LOG = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]


def current():
    try:
        with open(PASSFILE, encoding="utf-8") as fh:
            return fh.read()
    except FileNotFoundError:
        return None


class Handler(BaseHTTPRequestHandler):
    def _auth_ok(self):
        h = self.headers.get("Authorization", "")
        if not h.startswith("Basic "):
            return False
        user, _, pw = base64.b64decode(h[6:]).decode().partition(":")
        return user == "admin" and current() is not None and pw == current()

    def _reply(self, status, obj=None):
        with open(LOG, "a", encoding="utf-8") as fh:
            fh.write(f"{self.command} {self.path} {status}\n")
        body = json.dumps(obj or {}).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):  # noqa: N802
        if self.path == "/api/users/current":
            return self._reply(200, {"id": 4, "login": "admin"}) if self._auth_ok() else self._reply(401)
        return self._reply(404)

    def do_PUT(self):  # noqa: N802
        if self.path != "/api/users/4":
            return self._reply(404)
        if not self._auth_ok():
            return self._reply(401)
        data = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        u = data.get("user", {})
        if u.get("current_password") != current():
            return self._reply(422, {"error": "Incorrect password"})
        if not u.get("password") or u.get("password") != u.get("password_confirmation"):
            return self._reply(422, {"error": "password confirmation"})
        with open(PASSFILE, "w", encoding="utf-8") as fh:
            fh.write(u["password"])
        return self._reply(200, {"id": 4, "login": "admin"})

    def log_message(self, *args):
        pass


ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(CHAIN, KEY)
srv = HTTPServer(("127.0.0.1", PORT), Handler)
srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
srv.serve_forever()
