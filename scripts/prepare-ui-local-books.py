#!/usr/bin/env python3
"""Prepare deterministic private-sandbox files for real local-book UI imports."""
from pathlib import Path
import sys
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile


def prepare(destination: Path) -> tuple[Path, Path]:
    destination.mkdir(parents=True, exist_ok=True)
    root = Path(__file__).resolve().parent
    txt_target = destination / "《Local UI Book》作者：Fixture.txt"
    txt_target.write_bytes((root / "fixtures" / "ui-local-book.txt").read_bytes())

    epub_target = destination / "《UI EPUB Book》作者：Fixture.epub"
    container = '''<?xml version="1.0" encoding="UTF-8"?>
<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
 <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>'''
    opf = '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id">
 <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
  <dc:identifier id="book-id">leaflow-ui-epub-fixture</dc:identifier><dc:title>UI EPUB Book</dc:title>
  <dc:creator>UI Fixture</dc:creator><dc:language>zh</dc:language>
 </metadata>
 <manifest>
  <item id="chapter1" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
  <item id="chapter2" href="chapter2.xhtml" media-type="application/xhtml+xml"/>
 </manifest>
 <spine><itemref idref="chapter1"/><itemref idref="chapter2"/></spine>
</package>'''
    chapters = {
        "OEBPS/chapter1.xhtml": '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>EPUB 第一章</title></head>
<body><h1>EPUB 第一章</h1><p>EPUB_CHAPTER_ONE_SENTINEL</p><p>本地 EPUB UI 回归正文。</p></body></html>''',
        "OEBPS/chapter2.xhtml": '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>EPUB 第二章</title></head>
<body><h1>EPUB 第二章</h1><p>EPUB_CHAPTER_TWO_SENTINEL</p><p>本地 EPUB 第二章回归正文。</p></body></html>''',
    }
    with ZipFile(epub_target, "w") as archive:
        archive.writestr("mimetype", "application/epub+zip", compress_type=ZIP_STORED)
        archive.writestr("META-INF/container.xml", container, compress_type=ZIP_DEFLATED)
        archive.writestr("OEBPS/content.opf", opf, compress_type=ZIP_DEFLATED)
        for name, text in chapters.items():
            archive.writestr(name, text, compress_type=ZIP_DEFLATED)
    return txt_target, epub_target


if __name__ == "__main__":
    output = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(".")
    for file in prepare(output):
        print(file)
