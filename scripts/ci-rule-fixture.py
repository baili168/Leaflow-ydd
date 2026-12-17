#!/usr/bin/env python3
"""Loopback-only deterministic pages for the simulator's real Legado requests."""
import sys

if __name__ == '__main__':
    print(f'Fixture interpreter started: {sys.executable}', flush=True)

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

PAGES = {
    '/health': 'ok',
    '/search': '<div class="book-item"><a class="title" href="/book">Leaflow smoke book</a><span class="author">CI fixture</span></div>',
    '/book': '<h1>Leaflow smoke book</h1><span class="meta-author">CI fixture</span><a class="toc" href="/toc">Contents</a>',
    '/toc': '<ul id="chapters"><li><a href="/chapter/1">Chapter one</a></li><li><a href="/chapter/2">Chapter two</a></li></ul>',
    '/chapter/1': '<div id="article"><p>SIMULATOR_CHAPTER_ONE</p><p>AD_BANNER</p></div>',
    '/chapter/2': '<div id="article"><p>SIMULATOR_CHAPTER_TWO</p></div>',
}


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        page = PAGES.get(urlsplit(self.path).path)
        self.send_response(200 if page is not None else 404)
        payload = ('<!doctype html><meta charset="utf-8">' + page if page is not None else 'not found').encode()
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


if __name__ == '__main__':
    server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    destination = Path(sys.argv[1])
    temporary = destination.with_suffix('.tmp')
    temporary.write_text(f'http://127.0.0.1:{server.server_port}', encoding='ascii')
    temporary.replace(destination)
    print(f'Fixture listening: http://127.0.0.1:{server.server_port}', flush=True)
    server.serve_forever()
