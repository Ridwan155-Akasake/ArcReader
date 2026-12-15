# Builds ARCNIR-branded ArcReader icon drafts from assets\icon\audiobook.png.
# Recolors the purple book + grey headphones to ARCNIR brand colors and draws the
# ARCNIR "A" mark (geometry from 00_Brand/Logos/.../icon/ARCNIR.svg) centered on the book front.
# Usage: powershell -File tools\make_icon_variants.ps1 [-CenterX 256] [-CenterY 285] [-Width 150]
param([double]$CenterX = 256, [double]$CenterY = 268, [double]$Width = 146, [double]$Thicken = 0, [string]$Suffix = "")

Add-Type -AssemblyName System.Drawing
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;

public static class IconGen {
    static double Lum(Color c) { return 0.299 * c.R + 0.587 * c.G + 0.114 * c.B; }
    static Color Lerp(Color a, Color b, double t, int alpha) {
        t = Math.Max(0, Math.Min(1, t));
        return Color.FromArgb(alpha,
            (int)Math.Round(a.R + (b.R - a.R) * t),
            (int)Math.Round(a.G + (b.G - a.G) * t),
            (int)Math.Round(a.B + (b.B - a.B) * t));
    }

    // face/spine: book colors. hpDark/hpMid/hpBand: headphone colors (3 stops). mark: A color.
    public static Bitmap Make(string src, Color face, Color spine, Color hpDark, Color hpMid, Color hpBand,
                              Color pageLight, Color pageShade, Color mark,
                              double cx, double cy, double width, double thicken) {
        var bmp = new Bitmap(src);
        var o = new Bitmap(bmp.Width, bmp.Height, PixelFormat.Format32bppArgb);
        Color srcFace = ColorTranslator.FromHtml("#D5B0EC"), srcSpine = ColorTranslator.FromHtml("#BB80E0");
        double lf = Lum(srcFace), ls = Lum(srcSpine);
        double h0 = Lum(ColorTranslator.FromHtml("#394949")), h1 = Lum(ColorTranslator.FromHtml("#465961")), h2 = Lum(ColorTranslator.FromHtml("#567981"));
        double p0 = Lum(ColorTranslator.FromHtml("#C6D0DA")), p1 = Lum(ColorTranslator.FromHtml("#EAEAEA"));
        for (int y = 0; y < bmp.Height; y++)
        for (int x = 0; x < bmp.Width; x++) {
            Color c = bmp.GetPixel(x, y);
            if (c.A == 0) { o.SetPixel(x, y, Color.Transparent); continue; }
            // erase the two cover lines (dark purple) -> plain face
            if (x >= 196 && x < 316 && y >= 224 && y < 304 && c.B - c.G > 40) { o.SetPixel(x, y, Color.FromArgb(c.A, face)); continue; }
            double l = Lum(c);
            if (c.B - c.G > 40 && c.R - c.G > 20) {            // purple book
                o.SetPixel(x, y, Lerp(spine, face, (l - ls) / (lf - ls), c.A));
            } else if (Math.Max(c.R, Math.Max(c.G, c.B)) < 150) { // headphones
                o.SetPixel(x, y, l <= h1 ? Lerp(hpDark, hpMid, (l - h0) / (h1 - h0), c.A)
                                         : Lerp(hpMid, hpBand, (l - h1) / (h2 - h1), c.A));
            } else {                                            // page edges
                o.SetPixel(x, y, Lerp(pageShade, pageLight, (l - p0) / (p1 - p0), c.A));
            }
        }
        bmp.Dispose();

        // ARCNIR A mark, SVG viewBox 1080. bbox x 156.71..923.29, y 205.45..874.55
        double bx0 = 156.71, bx1 = 923.29, by0 = 205.45, by1 = 874.55;
        double s = width / (bx1 - bx0);
        double ox = cx - (bx0 + bx1) / 2 * s, oy = cy - (by0 + by1) / 2 * s;
        Func<double, double, PointF> P = (px, py) => new PointF((float)(ox + px * s), (float)(oy + py * s));
        var gp = new GraphicsPath();
        gp.AddPolygon(new[] { P(156.71, 874.55), P(208.39, 874.55), P(584, 256.28), P(560.55, 205.45) });
        gp.StartFigure();
        gp.AddLine(P(836.24, 873.85), P(725.56, 699.86));
        gp.AddBezier(P(725.56, 699.86), P(683.84, 634.27), P(628.18, 578.61), P(562.35, 537.28));
        gp.AddBezier(P(562.35, 537.28), P(561.22, 536.57), P(560.07, 535.85), P(558.93, 535.14));
        gp.AddBezier(P(558.93, 535.14), P(558.93, 535.14), P(660.69, 534.71), P(737.56, 593.41));
        gp.AddLine(P(737.56, 593.41), P(923.29, 874.55));
        gp.AddLine(P(923.29, 874.55), P(836.24, 873.85));
        gp.CloseFigure();
        using (var g = Graphics.FromImage(o)) {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            using (var br = new SolidBrush(mark)) g.FillPath(br, gp);
            if (thicken > 0) using (var pen = new Pen(mark, (float)thicken) { LineJoin = LineJoin.Miter }) g.DrawPath(pen, gp);
        }
        return o;
    }
}
'@

$root = Split-Path $PSScriptRoot -Parent
$src = Join-Path $root 'assets\icon\audiobook.png'
$out = Join-Path $root 'assets\icon\drafts'
New-Item -ItemType Directory -Force $out | Out-Null
function C($h) { [System.Drawing.ColorTranslator]::FromHtml($h) }

# ARCNIR brand: Sky #56b4e9, Sky Light #8cccf1, Sky Ink #2478ab, Sky Tint #e2f1fb, Slate #131a22 / #1a232c / #232e39, Ink #0c1a28
$slateHp = @((C '#1a232c'), (C '#232e39'), (C '#46586b'))
$skyHp   = @((C '#2478ab'), (C '#56b4e9'), (C '#8cccf1'))
$pages   = @((C '#f5f9fc'), (C '#c9d6e2'))
$variants = [ordered]@{
  '1-sky-white'      = @{ face = '#56b4e9'; spine = '#2478ab'; hp = $slateHp; mark = '#ffffff' }
  '2-skylight-ink'   = @{ face = '#8cccf1'; spine = '#56b4e9'; hp = $slateHp; mark = '#0c1a28' }
  '3-slate-white'    = @{ face = '#232e39'; spine = '#131a22'; hp = $skyHp;   mark = '#ffffff' }
  '4-deepblue-white' = @{ face = '#2478ab'; spine = '#17577f'; hp = $slateHp; mark = '#ffffff' }
}
foreach ($k in $variants.Keys) {
  $v = $variants[$k]
  $bmp = [IconGen]::Make($src, (C $v.face), (C $v.spine), $v.hp[0], $v.hp[1], $v.hp[2], $pages[0], $pages[1], (C $v.mark),
                         $CenterX, $CenterY, $Width, $Thicken)
  $bmp.Save((Join-Path $out "arcreader-$k$Suffix.png"), [System.Drawing.Imaging.ImageFormat]::Png)
  $bmp.Dispose()
  "wrote $k"
}

