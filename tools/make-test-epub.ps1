<#
  Builds a small test EPUB (original text) for emulator/phone testing:
  3 chapters, dialog, footnote, scene break, image, series metadata, cover.
  Usage: .\tools\make-test-epub.ps1 [-Out path]
#>
param([string]$Out = "$PSScriptRoot\test-data\arcreader-test-book.epub")
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem, System.Drawing

New-Item -ItemType Directory -Force (Split-Path $Out) | Out-Null
if (Test-Path $Out) { Remove-Item $Out }

# Cover image (purple card with title) generated with System.Drawing.
$bmp = New-Object System.Drawing.Bitmap 600, 900
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.Clear([System.Drawing.Color]::FromArgb(0x53, 0x4A, 0xB7))
$font = New-Object System.Drawing.Font 'Georgia', 54, ([System.Drawing.FontStyle]::Bold)
$small = New-Object System.Drawing.Font 'Georgia', 28
$white = [System.Drawing.Brushes]::White
$g.DrawString("The Harbor`nBells", $font, $white, 50, 300)
$g.DrawString('Test Author', $small, $white, 50, 780)
$ms = New-Object System.IO.MemoryStream
$bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
$coverBytes = $ms.ToArray()
$g.Dispose(); $bmp.Dispose()

function Chapter($title, $body) {
@"
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>$title</title></head>
<body>
<h1>$title</h1>
$body
</body></html>
"@
}

$ch1 = Chapter 'Chapter One: Fog' @'
<p>The fog rolled off the water before dawn, and the harbor bells rang twice as the first boats slipped out. Mara stood at the end of the pier, counting the lanterns as they faded one by one.</p>
<p>&#8220;We leave at first light,&#8221; said the captain, not looking up from the chart. &#8220;If the wind holds, we reach the islands by evening.&#8221;</p>
<p>&#8220;And if it doesn&#8217;t?&#8221; Mara asked.</p>
<p>He folded the chart along its old creases. &#8220;Then we row, Mr. Hale says, and we complain about it all the way there.&#8221;<a epub:type="noteref" href="notes.xhtml#n1">1</a></p>
<p>Dr. Ames arrived late, carrying a crate of books, a tin of tea, and 3.5 kilograms of rope that nobody had asked for. She set it down with a thump, wiped her hands on her coat, and smiled as if the whole voyage had been her idea.</p>
<p>* * *</p>
<p>By noon the coast was a thin grey line. The gulls had given up following them; only one stubborn bird remained, riding the top of the mast like a weathervane.</p>
'@

$ch2 = Chapter 'Chapter Two: The Islands' @'
<p>The islands rose out of the sea like the backs of sleeping animals. Green on top, black at the waterline, and quiet in a way that made everyone lower their voices.</p>
<figure><img src="../images/cover.png" alt="Drawing of the harbor"/><figcaption>The harbor, as Mara drew it.</figcaption></figure>
<p>&#8220;Wait... listen,&#8221; said Dr. Ames. Somewhere beyond the rocks, a bell was ringing, slow and steady, though there was no church on any map.</p>
<p>Nobody answered her. The captain only turned the wheel, and the boat began to move toward the sound.</p>
'@

$ch3 = Chapter 'Chapter Three: Home' @'
<p>They came home a week later with no fish, one broken oar, and a story that none of them told the same way twice.</p>
<p>Mara kept the bell. It sits on her windowsill still, and on foggy mornings, if you listen carefully, it rings twice.</p>
'@

$notes = @'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>Notes</title></head><body>
<aside epub:type="footnote" id="n1"><p>Mr. Hale had never rowed anywhere in his life.</p></aside>
</body></html>
'@

$nav = @'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>Contents</title></head><body>
<nav epub:type="toc"><ol>
<li><a href="text/ch1.xhtml">Chapter One: Fog</a></li>
<li><a href="text/ch2.xhtml">Chapter Two: The Islands</a></li>
<li><a href="text/ch3.xhtml">Chapter Three: Home</a></li>
</ol></nav></body></html>
'@

$opf = @'
<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="bookid">urn:uuid:arcreader-test-0001</dc:identifier>
<dc:title>The Harbor Bells</dc:title>
<dc:creator>Test Author</dc:creator>
<dc:language>en</dc:language>
<meta name="calibre:series" content="ArcReader Test Series"/>
<meta name="calibre:series_index" content="1"/>
<meta name="cover" content="cover-img"/>
</metadata>
<manifest>
<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
<item id="cover-img" href="images/cover.png" media-type="image/png" properties="cover-image"/>
<item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
<item id="ch2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
<item id="ch3" href="text/ch3.xhtml" media-type="application/xhtml+xml"/>
<item id="notes" href="text/notes.xhtml" media-type="application/xhtml+xml"/>
</manifest>
<spine>
<itemref idref="ch1"/><itemref idref="ch2"/><itemref idref="ch3"/>
<itemref idref="notes" linear="no"/>
</spine>
</package>
'@

$container = @'
<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
'@

$zip = [System.IO.Compression.ZipFile]::Open($Out, 'Create')
function AddText($name, $text, $level = 'Optimal') {
  $e = $zip.CreateEntry($name, [System.IO.Compression.CompressionLevel]::$level)
  $w = New-Object System.IO.StreamWriter($e.Open(), (New-Object System.Text.UTF8Encoding $false))
  $w.Write($text); $w.Close()
}
AddText 'mimetype' 'application/epub+zip' 'NoCompression'
AddText 'META-INF/container.xml' $container
AddText 'OEBPS/content.opf' $opf
AddText 'OEBPS/nav.xhtml' $nav
AddText 'OEBPS/text/ch1.xhtml' $ch1
AddText 'OEBPS/text/ch2.xhtml' $ch2
AddText 'OEBPS/text/ch3.xhtml' $ch3
AddText 'OEBPS/text/notes.xhtml' $notes
$e = $zip.CreateEntry('OEBPS/images/cover.png')
$s = $e.Open(); $s.Write($coverBytes, 0, $coverBytes.Length); $s.Close()
$zip.Dispose()
Write-Host "Wrote $Out ($((Get-Item $Out).Length) bytes)"
