"""Exercise the loopback fixture used by the simulator before starting expensive CI."""
import importlib.util
import io
import json
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
import wave
from pathlib import Path
from zipfile import ZipFile
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location('rule_fixture', Path(__file__).with_name('ci-rule-fixture.py'))
fixture = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(fixture)


class FixtureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = fixture.LoopbackHTTPServer(('127.0.0.1', 0), fixture.Handler)
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()
        cls.base = f'http://127.0.0.1:{cls.server.server_port}'
        cls.client = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(timeout=5)

    def test_all_pages_respond_with_complete_utf8_body(self):
        for path, expected in fixture.PAGES.items():
            with self.subTest(path=path), self.client.open(self.base + path, timeout=5) as response:
                body = response.read()
                self.assertEqual(response.status, 200)
                self.assertEqual(int(response.headers['Content-Length']), len(body))
                self.assertIn(expected, body.decode('utf-8'))
                self.assertIn('utf-8', response.headers['Content-Type'])

    def test_search_accepts_legado_query_parameters(self):
        with self.client.open(self.base + '/search?q=fixture&p=1', timeout=5) as response:
            self.assertIn('Leaflow smoke book', response.read().decode())

    def test_import_payload_points_to_this_real_server(self):
        with self.client.open(self.base + '/sources.json', timeout=5) as response:
            source, = json.load(response)
            self.assertEqual(source['bookSourceUrl'], self.base)
            self.assertEqual(source['bookSourceName'], 'Local UI fixture')
            self.assertTrue(source['enabled'])
            self.assertTrue(source['enabledExplore'])
            self.assertIn('UI category', source['exploreUrl'])
            self.assertIn('ruleExplore', source)
            self.assertIn('ruleContent', source)
            self.assertIn('application/json', response.headers['Content-Type'])

    def test_http_tts_source_and_wav_endpoint_are_playable_fixtures(self):
        with self.client.open(self.base + '/tts-source.json', timeout=5) as response:
            source, = json.load(response)
            self.assertEqual(source['name'], 'UI Loopback TTS')
            self.assertIn(self.base + '/tts', source['url'])
            self.assertEqual(source['contentType'], 'audio/.*')

        with self.client.open(self.base + '/tts?text=hello&s=10', timeout=5) as response:
            self.assertEqual(response.headers['Content-Type'], 'audio/wav')
            audio = wave.open(io.BytesIO(response.read()), 'rb')
            self.assertEqual(audio.getnchannels(), 1)
            self.assertEqual(audio.getsampwidth(), 2)
            self.assertGreaterEqual(audio.getnframes(), audio.getframerate() * 4)

    def test_deterministic_local_book_fixtures_are_complete(self):
        prepare_spec = importlib.util.spec_from_file_location(
            'prepare_local_books', Path(__file__).with_name('prepare-ui-local-books.py')
        )
        prepare = importlib.util.module_from_spec(prepare_spec)
        prepare_spec.loader.exec_module(prepare)
        with tempfile.TemporaryDirectory() as directory:
            txt, epub, pdf = prepare.prepare(Path(directory))
            txt_data = txt.read_text(encoding='utf-8')
            self.assertIn('LOCAL_BOOK_CHAPTER_ONE', txt_data)
            self.assertIn('LOCAL_BOOK_CHAPTER_TWO', txt_data)

            with ZipFile(epub) as archive:
                self.assertIsNone(archive.testzip())
                self.assertEqual(archive.read('mimetype'), b'application/epub+zip')
                self.assertIn(b'EPUB_CHAPTER_ONE_SENTINEL', archive.read('OEBPS/chapter1.xhtml'))
                self.assertIn(b'EPUB_CHAPTER_TWO_SENTINEL', archive.read('OEBPS/chapter2.xhtml'))

            pdf_data = pdf.read_bytes()
            self.assertTrue(pdf_data.startswith(b'%PDF-1.4'))
            self.assertIn(b'PDF LOCAL READER SENTINEL', pdf_data)
            self.assertIn(b'startxref', pdf_data)

    def test_reader_fixtures_have_multiple_pages_and_distinct_sentinels(self):
        for number, sentinel in [(1, 'SIMULATOR_CHAPTER_ONE'), (2, 'SIMULATOR_CHAPTER_TWO')]:
            page = fixture.PAGES[f'/chapter/{number}']
            self.assertTrue(page.startswith('<div id="article"><p>' + sentinel))
            # Keep each fixture chapter multi-page without making the E2E page
            # turn test need dozens of slow simulator gestures.
            self.assertGreaterEqual(page.count('<p>'), 10)
            self.assertIn('AD_BANNER', page)

    def test_unknown_page_does_not_succeed(self):
        with self.assertRaises(urllib.error.HTTPError) as raised:
            self.client.open(self.base + '/missing', timeout=5)
        self.assertEqual(raised.exception.code, 404)
        raised.exception.close()

    def test_binding_never_requests_a_reverse_dns_lookup(self):
        with patch('socket.getfqdn', side_effect=AssertionError('Fixture must not use DNS')) as lookup:
            server = fixture.LoopbackHTTPServer(('127.0.0.1', 0), fixture.Handler)
            try:
                self.assertEqual(server.server_name, '127.0.0.1')
                self.assertGreater(server.server_port, 0)
                lookup.assert_not_called()
            finally:
                server.server_close()

    def test_cli_publishes_a_complete_url_and_serves_health(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / 'fixture-url.txt'
            log_path = Path(directory) / 'fixture.log'
            with log_path.open('w') as log:
                process = subprocess.Popen([sys.executable, '-u', str(Path(fixture.__file__).resolve()), str(target)],
                                           stdout=log, stderr=log)
                try:
                    deadline = time.monotonic() + 15
                    while not target.exists() and time.monotonic() < deadline:
                        self.assertIsNone(process.poll(), log_path.read_text())
                        time.sleep(0.05)
                    self.assertTrue(target.exists(), log_path.read_text())
                    url = target.read_text(encoding='ascii')
                    self.assertRegex(url, r'^http://127\.0\.0\.1:\d+$')
                    with self.client.open(url + '/health', timeout=5) as response:
                        self.assertEqual(response.status, 200)
                        self.assertIn('ok', response.read().decode('utf-8'))
                    self.assertIn('Fixture interpreter started:', log_path.read_text())
                    self.assertIn('Fixture listening:', log_path.read_text())
                finally:
                    process.terminate()
                    process.wait(timeout=5)


if __name__ == '__main__':
    unittest.main()
