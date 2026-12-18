#!/usr/bin/env python3
"""Loopback-only deterministic pages for the simulator's real Legado requests."""
import sys
import json
import io
import wave

if __name__ == '__main__':
    print(f'Fixture interpreter started: {sys.executable}', flush=True)

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from socketserver import TCPServer
from urllib.parse import urlsplit

PAGES = {
    '/health': 'ok',
    '/search': '<div class="book-item"><a class="title" href="/book">Leaflow smoke book</a><span class="author">CI fixture</span></div>',
    '/book': '<h1>Leaflow smoke book</h1><span class="meta-author">CI fixture</span><a class="toc" href="/toc">Contents</a>',
    '/toc': '<ul id="chapters"><li><a href="/chapter/1">Chapter one</a></li><li><a href="/chapter/2">Chapter two</a></li></ul>',
    '/chapter/1': '<div id="article"><p>SIMULATOR_CHAPTER_ONE</p><p>AD_BANNER</p></div>',
    '/chapter/2': '<div id="article"><p>SIMULATOR_CHAPTER_TWO</p></div>',
}


def silent_tts_wav():
    buffer = io.BytesIO()
    with wave.open(buffer, 'wb') as audio:
        audio.setnchannels(1)
        audio.setsampwidth(2)
        audio.setframerate(22050)
        audio.writeframes(b'\x00\x00' * (22050 * 5))
    return buffer.getvalue()


TTS_AUDIO = silent_tts_wav()

# Keep both chapters longer than one page, but short enough that the UI test can
# reach chapter two with a handful of real page turns on a slow simulator.
for number, sentinel in [(1, 'SIMULATOR_CHAPTER_ONE'), (2, 'SIMULATOR_CHAPTER_TWO')]:
    paragraphs = ''.join(f'<p>Paragraph {index}. This is deterministic reader pagination text for the UI regression. '
                         'The reader must display, turn and restore real chapter pages.</p>' for index in range(1, 9))
    PAGES[f'/chapter/{number}'] = f'<div id="article"><p>{sentinel}</p>{paragraphs}<p>AD_BANNER</p></div>'


def source_configuration(base):
    return {
        'bookSourceUrl': base,
        'bookSourceName': 'Local UI fixture',
        'bookSourceType': 0,
        'enabled': True,
        'enabledExplore': True,
        'searchUrl': '/search?q={{key}}&p={{page}}',
        'exploreUrl': "@js:JSON.stringify([{title:'UI category',url:'/search?q=Leaflow%20smoke%20book&p=1'}])",
        'ruleSearch': {'bookList': '.book-item', 'name': 'a.title@text',
                       'author': '.author@text', 'bookUrl': 'a.title@href'},
        'ruleExplore': {'bookList': '.book-item', 'name': 'a.title@text',
                        'author': '.author@text', 'bookUrl': 'a.title@href'},
        'ruleBookInfo': {'name': 'h1@text', 'author': '.meta-author@text', 'tocUrl': 'a.toc@href'},
        'ruleToc': {'chapterList': '#chapters li a', 'chapterName': 'text', 'chapterUrl': 'href'},
        # Keep the UI fixture's content rule synchronous. The sentinel tests
        # rendered chapter text; stripping a marker with an inline JS stage
        # adds no coverage and can hold the legacy engine's content callback
        # on older simulator runs after the HTTP response already arrived.
        'ruleContent': {'content': '#article@html'},
    }


def tts_configuration(base):
    return [{
        'id': 92743104,
        'name': 'UI Loopback TTS',
        'url': base + '/tts?text={{speakText}}&s={{speakSpeed}}',
        'contentType': 'audio/.*',
        'enabled': True,
    }]


class LoopbackHTTPServer(ThreadingHTTPServer):
    def server_bind(self):
        # HTTPServer.server_bind calls socket.getfqdn(), even for 127.0.0.1.
        # A local deterministic fixture must not wait for runner DNS services.
        TCPServer.server_bind(self)
        self.server_name = self.server_address[0]
        self.server_port = self.server_address[1]


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        route = urlsplit(self.path).path
        if route == '/sources.json':
            base = f'http://127.0.0.1:{self.server.server_port}'
            payload = json.dumps([source_configuration(base)]).encode('utf-8')
            self.send_response(200)
            self.send_header('Content-Type', 'application/json; charset=utf-8')
            self.send_header('Content-Length', str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return
        if route == '/tts-source.json':
            base = f'http://127.0.0.1:{self.server.server_port}'
            payload = json.dumps(tts_configuration(base)).encode('utf-8')
            self.send_response(200)
            self.send_header('Content-Type', 'application/json; charset=utf-8')
            self.send_header('Content-Length', str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return
        if route == '/tts':
            self.send_response(200)
            self.send_header('Content-Type', 'audio/wav')
            self.send_header('Content-Length', str(len(TTS_AUDIO)))
            self.end_headers()
            self.wfile.write(TTS_AUDIO)
            return
        page = PAGES.get(route)
        self.send_response(200 if page is not None else 404)
        payload = ('<!doctype html><meta charset="utf-8">' + page if page is not None else 'not found').encode()
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


if __name__ == '__main__':
    print('Fixture binding numeric loopback (no hostname lookup)', flush=True)
    server = LoopbackHTTPServer(('127.0.0.1', 0), Handler)
    destination = Path(sys.argv[1])
    temporary = destination.with_suffix('.tmp')
    temporary.write_text(f'http://127.0.0.1:{server.server_port}', encoding='ascii')
    temporary.replace(destination)
    print(f'Fixture listening: http://127.0.0.1:{server.server_port}', flush=True)
    server.serve_forever()
