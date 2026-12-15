"""Builds long test EPUBs (series-style titles, contents page with links,
inline footnotes, non-linear endnotes file) for emulator testing.
Usage: python make_long_epub.py OUT_DIR"""
import sys, zipfile, os, random

def book(path, title, number):
    random.seed(number)
    words = ("the harbor bell rang twice while fog rolled over grey water and "
             "Mara watched the lanterns flicker along the old stone pier as gulls "
             "argued above the masts").split()
    chapters = []
    for c in range(1, 7):
        paras = []
        for i in range(1, 61):
            n = random.randint(18, 45)
            s = " ".join(random.choice(words) for _ in range(n))
            text = f"C{c}P{i}. " + s.capitalize() + "."
            if i == 5:
                text += f' See <a href="ch{c % 6 + 1}.xhtml">the next chapter</a> for more.'
            if i == 8:
                text += (f'<sup><a epub:type="noteref" href="#fn{c}">1</a></sup>'
                         f' And an endnote<a epub:type="noteref" href="notes.xhtml#en{c}">[{c}]</a>.')
            paras.append(f'<p id="p{c}-{i}">{text}</p>')
        paras.append(f'<aside epub:type="footnote" id="fn{c}"><p>Footnote for chapter {c}: the bell was cast in 1802.</p></aside>')
        body = "\n".join(paras)
        chapters.append((f"ch{c}.xhtml", f"Chapter {c}: Part {c}",
            f'<h1>Chapter {c}: Part {c}</h1>\n{body}'))
    toc_items = "".join(f'<li><a href="ch{i}.xhtml">Chapter {i}: Part {i}</a></li>' for i in range(1, 7))
    contents = ("contents.xhtml", "Contents", f'<h1>Contents</h1><ol>{toc_items}</ol><p><a href="https://example.org">An external link</a></p>')
    notes = ("notes.xhtml", "Notes", "<h1>Notes</h1>" + "".join(
        f'<p id="en{c}">[{c}] Endnote for chapter {c}: the harbor was rebuilt.</p>' for c in range(1, 7)))
    docs = [contents] + chapters
    def xhtml(t, b):
        return ('<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml" '
                f'xmlns:epub="http://www.idpf.org/2007/ops"><head><title>{t}</title></head><body>{b}</body></html>')
    nav = xhtml("Nav", '<nav epub:type="toc"><ol>' + "".join(
        f'<li><a href="{f}">{t}</a></li>' for f, t, _ in docs) + "</ol></nav>")
    manifest = "".join(f'<item id="d{i}" href="{f}" media-type="application/xhtml+xml"/>' for i, (f, _, _) in enumerate(docs + [notes]))
    spine = "".join(f'<itemref idref="d{i}"/>' for i in range(len(docs))) + f'<itemref idref="d{len(docs)}" linear="no"/>'
    opf = f'''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">long-{number}</dc:identifier>
<dc:title>{title}</dc:title><dc:creator>Test Author</dc:creator><dc:language>en</dc:language></metadata>
<manifest><item id="nav" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/>{manifest}</manifest>
<spine>{spine}</spine></package>'''
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip")
        z.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>', zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/content.opf", opf, zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/nav.xhtml", nav, zipfile.ZIP_DEFLATED)
        for f, t, b in docs + [notes]:
            z.writestr("OEBPS/" + f, xhtml(t, b), zipfile.ZIP_DEFLATED)

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
book(os.path.join(out, "harbor-tales-3.epub"), "Harbor Tales 3: A Foggy Adventure", 3)
book(os.path.join(out, "harbor-tales-4.epub"), "Harbor Tales 4: A Foggy Adventure", 4)
print("ok")
