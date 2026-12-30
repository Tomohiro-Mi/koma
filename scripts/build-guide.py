#!/usr/bin/env python3
"""Build the printable Japanese handbook from the in-app guide and actual Koma screenshots.

Requires reportlab, pypdf and IPAex Gothic. Supply an alternative Japanese TTF with
--font. No network access or conversion of the source screenshots is required.
"""
from __future__ import annotations

import argparse
import re
import shutil
import subprocess
from dataclasses import dataclass
from functools import lru_cache
from pathlib import Path

from pypdf import PdfReader
from reportlab.lib.colors import HexColor
from reportlab.lib.pagesizes import A4
from reportlab.lib.utils import ImageReader
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.pdfgen.canvas import Canvas

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "docs" / "USER_GUIDE.md"
OUTPUT = ROOT / "output" / "pdf" / "Koma-User-Guide-ja.pdf"
W, H = A4
M = 43
WIDTH = W - M*2
INK, DIM, LINE = "#1C2028", "#505A68", "#D7DCE1"
AMBER, WARM = "#FFB224", "#FFF3DB"
LILAC, MINT = "#B6ACFF", "#66E0C8"
GROUPS = {
    1: ("START", "はじめる", AMBER),
    4: ("EDIT", "カットと仕上げ", "#84BCFF"),
    9: ("MOTION", "図形と立体", LILAC),
    12: ("SOUND", "声と音楽", MINT),
    17: ("EXPORT", "書き出しと保存", "#FFAF88"),
    22: ("REFERENCE", "操作早見表", "#C6D0DD"),
    24: ("WORKSPACE", "制作ツールと素材", AMBER),
    28: ("TIMELINE", "編集とことば", "#84BCFF"),
    33: ("COMPOSITING", "合成と動き", LILAC),
    39: ("FINISHING", "立体と色", "#FA96AD"),
    42: ("AUDIO", "音の仕上げ", MINT),
    45: ("DELIVERY", "共有と納品", "#FFAF88"),
    50: ("CINEMA", "映画の仕上げ", LILAC),
    59: ("CONTROL", "手元で操作する", AMBER),
}
JP = "KomaJP"
BOLD = "Helvetica-Bold"
OPEN = set("（「『［【〈《([")
CLOSE = set("。、！？」』）］】〉》)]・：％…々ーゃゅょっぁぃぅぇぉァィゥェォヮャュョッ,.!?%")
TAG = re.compile(r"(\*\*|[a-zA-Z0-9]+(?:[./:_\-][a-zA-Z0-9]+)*|.)")
FIGURE = re.compile(r"!\[(.*?)\]\((guide/[^/]+\.png)\)")
NUM = re.compile(r"^(\d+)\. (.*)")


def font_path() -> str:
    query = shutil.which("kpsewhich")
    if query:
        path = subprocess.run([query, "ipaexg.ttf"], capture_output=True, text=True).stdout.strip()
        if path:
            return path
    for directory in (Path.home() / "Library/Fonts", Path("/Library/Fonts"), Path("/usr/share/fonts")):
        found = next(directory.rglob("ipaexg.ttf"), None)
        if found:
            return str(found)
    raise SystemExit("Specify the path to ipaexg.ttf with --font.")


@lru_cache(maxsize=16384)
def width(text: str, size: float, family=JP) -> float:
    return pdfmetrics.stringWidth(text, family, size)


def wrap(text: str, limit: float, size: float) -> list[list[tuple[str, bool]]]:
    """Preserve English words and inline emphasis, keeping paired punctuation with its text."""
    bold = False
    lines, row = [], []
    used = 0.0
    for token in TAG.findall(text):
        if token == "**":
            bold = not bold
            continue
        advance = width(token, size)
        if row and used+advance > limit and token not in CLOSE:
            carry = []
            while row and row[-1][0] in OPEN:
                carry.insert(0, row.pop())
            while row and row[-1][0].isspace():
                row.pop()
            if row:
                lines.append(row)
            row = carry
            used = sum(width(s, size) for s, _ in carry)
        if token.isspace() and not row:
            continue
        row.append((token, bold))
        used += advance
    if row:
        lines.append(row)
    return lines


def text(c, x, y, s, size=11, color=INK, bold=False, font=JP, align="left"):
    if align == "right":
        x -= width(s, size, font)
    elif align == "center":
        x -= width(s, size, font)/2
    c.saveState()
    c.setFillColor(HexColor(color))
    c.setStrokeColor(HexColor(color))
    c.setLineWidth(size*0.029)
    c.setLineJoin(1)
    obj = c.beginText(x, y)
    obj.setFont(font, size)
    obj.setTextRenderMode(2 if bold else 0)
    obj.textOut(s)
    c.drawText(obj)
    c.restoreState()


def line(c, x, y, end, color=LINE, stroke=0.6):
    c.setStrokeColor(HexColor(color))
    c.setLineWidth(stroke)
    c.line(x, y, end, y)


def block(c, x, y, w, h, color, radius=0):
    c.setFillColor(HexColor(color))
    c.roundRect(x, y, w, h, radius, fill=1, stroke=0)


def mark(c, x, y, w=23):
    h = w*0.78
    block(c, x, y, w, h, AMBER, w*0.12)
    for i in range(4):
        for dy in (0.12, 0.88):
            c.setFillColor(HexColor(INK))
            c.circle(x+(i+0.5)*w*0.25, y+h*dy, w*0.042, fill=1, stroke=0)
    triangle = c.beginPath()
    triangle.moveTo(x+w*0.41, y+h*0.24)
    triangle.lineTo(x+w*0.71, y+h*0.5)
    triangle.lineTo(x+w*0.41, y+h*0.76)
    triangle.close()
    c.drawPath(triangle, fill=1, stroke=0)


def group(i):
    return GROUPS[max(j for j in GROUPS if j <= i)]


def link(c, target, x, y, w, h):
    c.linkAbsolute("", target, (x, y, x+w, y+h), thickness=0)


def frame(c, page, section):
    mark(c, M, H-44, 21)
    text(c, M+28, H-41, "Koma", 15, font=BOLD)
    text(c, M+80, H-40, "3.3     /     USER GUIDE", 8.1, DIM, font=BOLD)
    text(c, W-M, H-40, section, 8.5, DIM, font=BOLD, align="right")
    line(c, M, H-57, W-M)
    line(c, M, 46, W-M)
    text(c, M, 27, "Koma   /   macOS", 8.5, DIM, font=BOLD)
    if page != 2:
        text(c, W/2, 26, "目次へ戻る", 9, DIM, align="center")
        link(c, "toc", W/2-45, 14, 90, 28)
        link(c, "toc", M, H-52, 180, 31)
    text(c, W-M, 25, str(page).zfill(2), 11, INK, font=BOLD, align="right")


@lru_cache(maxsize=32)
def picture(path):
    return ImageReader(str(SOURCE.parent / path))


def cover(c):
    c.bookmarkPage("cover")
    c.addOutlineEntry("Koma 3.3 ユーザーガイド", "cover")
    block(c, 0, 0, W, H, "#17191F")
    mark(c, M, H-72, 41)
    text(c, M+56, H-63, "KOMA     /     VIDEO EDITOR", 10, "#F6F7FA", font=BOLD)
    text(c, W-M, H-63, "macOS     3.3", 11, AMBER, font=BOLD, align="right")
    text(c, M-3, H-176, "Koma", 72, "#FFFFFF", font=BOLD)
    text(c, M, H-221, "ユーザーガイド", 27, "#FFFFFF", True)
    text(c, M+1, H-257, "最初のカットから、動きと音の仕上げまで", 13, "#CCD2DC")
    image = picture("guide/editor.png")
    w, h = image.getSize()
    height = WIDTH*h/w
    bottom = H-305-height
    block(c, M-4, bottom-4, WIDTH+8, height+8, "#414450", 5)
    c.drawImage(image, M, bottom, WIDTH, height, mask="auto")
    for i, (left, length, color) in enumerate([(0, 158, LILAC), (161, 82, MINT), (246, 178, "#80AFFF"), (427, WIDTH-427, AMBER)]):
        block(c, M+left, bottom-37, length, 5, color, 1.8)
    block(c, M+216, bottom-44, 1.5, 20, "#FFFFFF")
    text(c, M, 86, "練習作品「Orbit」を開くと、素材がなくてもすぐに編集を試せます。", 11, "#E4E6EB")
    text(c, M, 50, "01    /    9 秒の作品で始める   →", 11, AMBER, True)
    text(c, W-M, 50, "目次を開く   →", 11, "#FFFFFF", True, align="right")
    link(c, "c1", M, 36, 222, 32)
    link(c, "toc", W-M-120, 36, 120, 32)
    c.showPage()


def contents(c, chapters):
    c.bookmarkPage("toc")
    c.addOutlineEntry("目次", "toc")
    frame(c, 2, "CONTENTS")
    text(c, M, H-96, "目次", 25, INK, True)
    text(c, W-M, H-93, "章名を押すと、そのページを開きます。", 10, DIM, align="right")
    span = (WIDTH-22)/2
    for i, (title, _) in enumerate(chapters, 1):
        if i in (1, 28):
            x = M if i == 1 else M+span+22
            y = H-110
        if i in GROUPS:
            en, ja, color = group(i)
            y -= 19
            block(c, x, y-1, 5, 11, color, 1)
            text(c, x+10, y, ja, 10.8, INK, True)
            text(c, x+span, y+1, en, 8.3, DIM, font=BOLD, align="right")
            y -= 3
        y -= 15.6
        fs = min(9.8, (span-52)/width(title,1))
        if fs < 8.5 or y < 55:
            raise ValueError(f"Contents overflow at {i} — {title}")
        text(c, x+3, y, f"{i:02d}", 9, DIM, font=BOLD)
        text(c, x+24, y, title, fs)
        text(c, x+span, y, f"{i+2:02d}", 9, INK, font=BOLD, align="right")
        line(c, x+29+width(title, fs), y+3, x+span-18, "#E0E3E8", 0.4)
        link(c, f"c{i}", x, y-5, span, 16)
    c.showPage()


@dataclass
class Block:
    kind: str
    value: str
    number: str = ""
    path: str = ""


def parse(source):
    result = []
    for raw in source.splitlines():
        s = raw.strip()
        if not s or s.startswith("# "):
            continue
        if s.startswith("## "):
            result.append((s[3:], []))
            continue
        if s.startswith("### "):
            b = Block("h", s[4:])
        elif s.startswith("> "):
            b = Block("note", s[2:])
        elif s.startswith("- "):
            b = Block("item", s[2:])
        elif m := NUM.match(s):
            b = Block("number", m[2], m[1])
        elif m := FIGURE.fullmatch(s):
            b = Block("figure", m[1], path=m[2])
        else:
            b = Block("p", s)
        result[-1][1].append(b)
    return result


def rich(c, row, x, y, size):
    part, kind = "", False
    for token, bold in row + [("", None)]:
        if bold != kind:
            if part:
                text(c, x, y, part, size, INK, kind)
                x += width(part, size)
            part, kind = "", bold
        part += token


def layout(parts, size, spacing, max_image, draw=None):
    leading = size * spacing
    gap = max(6, (spacing-1)*size*1.35)
    start = H-125
    y = start
    for b in parts:
        if b.kind == "figure":
            img = picture(b.path)
            w, h = img.getSize()
            scale = min(WIDTH/w, max_image/h, 0.80)
            w, h = w*scale, h*scale
            y -= h+2
            if draw:
                x = (W-w)/2
                draw.drawImage(img, x, y, width=w, height=h, mask="auto")
                text(draw, W/2, y-15, b.value, 9, DIM, align="center")
            y -= 20 + gap
            continue
        if b.kind == "h":
            if y != start:
                y -= 4
            if draw:
                block(draw, M, y-14, 3, 12, AMBER, 1)
                text(draw, M+10, y-13, b.value, 13.1, INK, True)
            y -= 22+gap*0.35
            continue
        note = b.kind == "note"
        indent = {"number": 24, "item": 15, "note": 14}.get(b.kind, 0)
        available = WIDTH - indent - (14 if note else 0)
        body = size - (0.35 if note else 0)
        rows = wrap(b.value, available-body*1.25, body)
        if note:
            y -= 2
            if draw:
                height = 16+leading*len(rows)
                block(draw, M, y-height, WIDTH, height, WARM, 6)
                block(draw, M, y-height+5, 2.5, height-10, AMBER, 1)
            y -= 9
        if draw and b.kind == "number":
            block(draw, M, y-body-3.4, 15.5, 15.5, INK, 4.2)
            text(draw, M+7.75, y-body+1, b.number, 9.5, "#FFFFFF", font=BOLD, align="center")
        if draw and b.kind == "item":
            block(draw, M+2, y-body+2, 4, 4, "#BA7310", 1)
        for row in rows:
            if draw:
                used = sum(width(w, body) for w, _ in row)
                if used > available+1:
                    raise ValueError(f"Long line {used:.1f} > {available:.1f}: {row}")
                rich(draw, row, M+indent, y-body, body)
            y -= leading
        if note:
            y -= 7
        y -= gap
    return y+gap


def chapter(c, i, title, parts):
    c.bookmarkPage(f"c{i}")
    c.addOutlineEntry(f"{i:02d}   {title}", f"c{i}")
    en, ja, color = group(i)
    frame(c, i+2, en)
    block(c, M, H-103, 41, 31, color, 6)
    text(c, M+20.5, H-94, f"{i:02d}", 17.5, INK, font=BOLD, align="center")
    text(c, M+54, H-96, title, 20.8, INK, True)
    has_image = any(p.kind == "figure" for p in parts)
    # Each chapter stays on one sheet. Prefer readable text, then a larger illustration.
    options = []
    for size in (12.1, 11.8, 11.5, 11.25, 11, 10.75, 10.5, 10.25, 10):
        for spacing in (1.68, 1.60, 1.54, 1.47):
            if not has_image and size < 10.75:
                continue
            available = layout(parts, size, spacing, 0)-61
            if has_image:
                if available < 151:
                    continue
                max_image = min(335, available)
                used = layout(parts, size, spacing, max_image)
                image_height = available-(used-61)
            elif available >= 0:
                max_image, used, image_height = 0, available+61, 0
            else:
                continue
            score = size*49 + spacing*125 + min(310, image_height)*0.75 - abs(used-78)*0.16
            options.append((score, size, spacing, max_image))
    if not options:
        raise ValueError(f"Chapter {i} too long")
    _, size, spacing, image_height = max(options)
    bottom = layout(parts, size, spacing, image_height, c)
    if bottom < 60:
        raise ValueError(f"Chapter {i} overflow")
    print(f"{i:02d}  {size:4.2f} pt  margin {bottom:3.0f}   {title}")
    c.showPage()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--font")
    parser.add_argument("--out", type=Path, default=OUTPUT)
    args = parser.parse_args()
    source = SOURCE.read_text(encoding="utf-8")
    font = TTFont(JP, args.font or font_path())
    pdfmetrics.registerFont(font)
    missing = {c for c in source + "目次へ戻る" if not c.isspace() and ord(c) not in font.face.charWidths}
    if missing:
        raise ValueError(f"Missing characters in the font: {missing}")
    chapters = parse(source)
    output = args.out.resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    work = output.with_suffix(".pending.pdf")
    canvas = Canvas(str(work), pagesize=A4, pageCompression=1, invariant=1, lang="ja-JP")
    canvas.setTitle("Koma 3.3 ユーザーガイド")
    canvas.setAuthor("Koma")
    canvas.setSubject("macOS の動画編集・モーション・3D・音声と音楽・書き出し")
    cover(canvas)
    contents(canvas, chapters)
    for i, (title, parts) in enumerate(chapters, 1):
        chapter(canvas, i, title, parts)
    canvas.save()

    # Confirm missing images, text, navigation and page breaks before replacing an earlier edition.
    reader = PdfReader(work)
    assert len(reader.pages) == len(chapters)+2
    assert len(reader.pages[1]["/Annots"]) == len(chapters)
    def compact(value):
        return "".join(value.replace("**", "").split())
    for i, (title, parts) in enumerate(chapters, 2):
        page = reader.pages[i]
        content = compact(page.extract_text())
        for value in [title] + [b.value for b in parts]:
            if compact(value) not in content:
                raise ValueError(f"Page {i+1} missing '{value[:55]}'")
        if any(p.kind == "figure" for p in parts):
            assert "/XObject" in page["/Resources"]
    work.replace(output)
    print(f"{len(reader.pages)} pages | {output.stat().st_size:,} bytes | {output}")


if __name__ == "__main__":
    main()
