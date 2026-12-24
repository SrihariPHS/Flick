"""Serves a folder on this PC the way GitHub serves it, for ci/setup.ps1: scripts and lists as text."""
import functools, http.server, sys

class Handler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map, ".ps1": "text/plain; charset=utf-8", ".txt": "text/plain; charset=utf-8"}

http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), functools.partial(Handler, directory=sys.argv[2])).serve_forever()
