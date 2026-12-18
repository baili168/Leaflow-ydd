#!/usr/bin/env python3
"""Prepare deterministic private-sandbox files for real local-book UI imports."""
from pathlib import Path
import sys
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile


def prepare(destination: Path) -> tuple[Path, Path, Path]:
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

    pdf_target = destination / "《UI PDF Book》作者：Fixture.pdf"
    text_stream = b"BT /F1 18 Tf 72 720 Td (PDF LOCAL READER SENTINEL) Tj 0 -32 Td (Local PDF UI fixture page 1) Tj ET\n"
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        b"<< /Length " + str(len(text_stream)).encode("ascii") + b" >>\nstream\n" + text_stream + b"endstream",
    ]
    pdf = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = [0]
    for index, obj in enumerate(objects, 1):
        offsets.append(len(pdf))
        pdf.extend(f"{index} 0 obj\n".encode("ascii"))
        pdf.extend(obj)
        pdf.extend(b"\nendobj\n")
    xref_offset = len(pdf)
    pdf.extend(f"xref\n0 {len(offsets)}\n".encode("ascii"))
    pdf.extend(b"0000000000 65535 f \n")
    for offset in offsets[1:]:
        pdf.extend(f"{offset:010d} 00000 n \n".encode("ascii"))
    pdf.extend(f"trailer\n<< /Size {len(offsets)} /Root 1 0 R >>\nstartxref\n{xref_offset}\n%%EOF\n".encode("ascii"))
    pdf_target.write_bytes(pdf)
    return txt_target, epub_target, pdf_target


if __name__ == "__main__":
    output = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(".")
    for file in prepare(output):
        print(file)
