#!/usr/bin/env python3
"""Generate a searchable local reference from FEATURE_MATRIX.md without network dependencies."""
from collections import Counter
from html import escape
from pathlib import Path
import os
import re
import sys
from urllib.parse import quote

ROOT = Path(__file__).resolve().parents[1]
BOOK = "Koma-User-Guide-ja.pdf"
PAGE = r"""<!doctype html>
<html lang="ja">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Koma 3.3 の機能比較</title>
<style>
:root{color-scheme:dark;--paper:#17191f;--raised:#242830;--ink:#eef1f7;--dim:#b3becd;--accent:#ffca5c;--active:#91dfd3}
*{box-sizing:border-box}
body{margin:0;background:var(--paper);color:var(--ink);font:15px/1.7 "Avenir Next","Hiragino Sans",sans-serif}
main{width:min(1160px,94%);margin:auto;padding-bottom:48px}
header{padding:25px 0 14px}
h1{margin:0 0 8px;font-size:clamp(24px,4vw,34px);line-height:1.35;letter-spacing:-.02em}
h1 strong{font-weight:800;color:var(--accent);margin-right:.45em}
p{margin:0}header p{max-width:74em;color:var(--dim);font-size:14px}
form{position:sticky;top:0;z-index:1;padding:12px 0;background:var(--paper);border-bottom:2px solid var(--accent)}
.tools{display:flex;gap:8px;align-items:center;flex-wrap:wrap}
button,select,input{font:inherit;padding:7px 10px;border-radius:6px;border:1px solid #4b5260;background:var(--raised);color:inherit;min-width:0}
button,select{cursor:pointer}input{flex:1 1 200px}
::placeholder{color:var(--dim)}
nav{display:flex;align-items:center;gap:4px;margin-top:12px;flex-wrap:wrap}
nav button{border:0;background:none;font-size:14px;line-height:1.55}
button:hover{background:#373d47}
[aria-pressed=true],[aria-pressed=true]:hover{background:var(--accent);color:var(--paper);font-weight:700}
output{margin-left:auto;color:var(--dim);font-variant-numeric:tabular-nums}
a{color:inherit;text-underline-offset:.24em;text-decoration-thickness:1px;text-decoration-color:#76869c}
a:hover{color:var(--accent)}
:focus-visible{outline:3px solid var(--active);outline-offset:2px}
article{display:grid;grid-template-columns:minmax(216px,30%) 1fr 5em;gap:18px;align-items:start;border-bottom:1px solid #393f49;padding:17px 4px}
article:hover{background:var(--raised)}
h2{font-size:16px;margin:3px 0;line-height:1.55}
small{color:var(--dim);font-size:13px}b{color:var(--active);padding-right:.65em}
[data-status="一部"] b{color:var(--accent)}
[data-status="拡張"] b{color:#b7c9ff}
.guide{color:var(--active);text-align:right;align-self:center;white-space:nowrap;font-size:14px}
[hidden]{display:none!important}
#empty{padding:30px 0}
@media(max-width:730px){
article{grid-template-columns:1fr auto;gap:8px 12px}article p{grid-column:1/-1}.guide{grid-column:2;grid-row:1}
input{flex-basis:100%}select{flex:1}nav button{padding:6px;font-size:13px}
form{position:static}output{font-size:13px}header{padding-bottom:2px}}
@media print{
:root{--paper:white;--ink:black;--dim:#373737;--active:#065656;--accent:#844900;color-scheme:light}
form{display:none}article{break-inside:avoid}article b{color:black!important}}
</style>
<main>
<header>
<h1><strong>Koma 3.3</strong>機能比較</h1>
<p>6 製品から選んだ作業を、Koma 2 からの変更と合わせて確認できます。「一部対応」には、手作業や別のソフトが必要な工程が残ります。同じ操作を扱う項目もあります。</p>
<p>項目名から各社の公式資料へ、章番号から日本語ガイドの PDF へ移動します。2026 年 12 月 30 日調べ。</p>
</header>
<form>
<div class="tools">
<input aria-label="絞り込む語句" type="search" placeholder="字幕、3D、AAF などで検索" autocomplete="off">
<select aria-label="比較した製品"><option value="">すべての製品</option>@@PRODUCTS@@</select>
<button type="reset">条件を解除</button>
</div>
<nav aria-label="対応状況">@@TABS@@<output aria-live="polite">@@TOTAL@@ 件</output></nav>
</form>
<p id="empty" hidden>一致する項目がありません。語句を短くするか「条件を解除」を押してください。</p>
@@ROWS@@
</main>
<script>
const form = document.querySelector('form'), search = form.querySelector('input'), product = form.querySelector('select');
const tabs = [...form.querySelectorAll('nav button')], rows = [...document.querySelectorAll('article')];
const text = s => s.normalize('NFKC').toLowerCase();
const corpus = rows.map(row=>text(row.innerText));
let statusFilter = '';
function update(){
  const terms = text(search.value).split(/\s+/).filter(Boolean);
  tabs.forEach(b=>b.setAttribute('aria-pressed', String(b.value === statusFilter)));
  let count=0;
  rows.forEach((row,i)=>{
    row.hidden = !!((statusFilter && row.dataset.status !== statusFilter) ||
                    (product.value && row.dataset.product !== product.value) ||
                    !terms.every(t=>corpus[i].includes(t)));
    if(!row.hidden) count++;
  });
  form.querySelector('output').textContent = count+' / '+rows.length+' 件';
  document.getElementById('empty').hidden = count>0;
  window.scrollTo(0,0);
}
tabs.forEach(b=>b.onclick=()=>{statusFilter=b.value;update()});
form.oninput=update;
form.onsubmit=e=>{e.preventDefault();update()};
form.onreset=()=>{statusFilter='';requestAnimationFrame(update)};
update();
</script>
</html>"""


def build(output, guide):
    if not guide.is_file():
        raise ValueError(f"Missing guide {guide}")
    link = quote(os.path.relpath(guide, output.parent))
    rows = []
    counts = Counter()
    products = []
    for line in (ROOT / "docs/FEATURE_MATRIX.md").read_text().splitlines():
        if line.startswith("## "):
            product = escape(line[3:].strip())
        if not re.match(r"^\| \d+ \|", line):
            continue
        index, source, state, note, chapter, _ = (x.strip() for x in line.strip("|").split("|"))
        if int(index) != len(rows)+1 or not 1 <= int(chapter) <= 60 or state not in ("一部", "拡張", "新規"):
            raise ValueError(line)
        match = re.fullmatch(r"\[([^]]+)\]\((https://\S+)\)", source)
        if not match:
            raise ValueError(source)
        title, url = map(escape, match.groups())
        if product not in products:
            products.append(product)
        counts[state] += 1
        label = "一部対応" if state == "一部" else state
        rows.append(f'''<article id="item{index}" data-product="{product}" data-status="{state}">
<div><small><b>{label}</b>{product}</small>
<h2><a href="{url}" target="_blank" rel="noopener noreferrer">{title} ↗</a></h2></div>
<p>{escape(note)}</p>
<a class="guide" href="{link}#page={int(chapter)+2}" target="_blank" rel="noopener" aria-label="{title}のガイド 第{chapter}章">第 {chapter} 章</a></article>''')
    if len(rows) != 61 or len(products) != 6:
        raise ValueError("Unexpected matrix size")
    options = "".join(f'<option>{p}</option>' for p in products)
    tabs = '<button type="button" value="" aria-pressed="true">全項目</button>'
    for state in ("一部", "新規", "拡張"):
        label = "一部対応" if state == "一部" else state
        tabs += f'<button type="button" value="{state}" aria-pressed="false">{label} {counts[state]}</button>'
    html = PAGE.replace("@@PRODUCTS@@", options).replace("@@TABS@@", tabs)
    output.parent.mkdir(exist_ok=True, parents=True)
    output.write_text(html.replace("@@TOTAL@@", str(len(rows))).replace("@@ROWS@@", "\n".join(rows)), encoding="utf-8")


if __name__ == "__main__":
    if len(sys.argv) == 1:
        build(ROOT / "out/Koma-Comparison.html", ROOT / "output/pdf" / BOOK)
    elif len(sys.argv) == 2:
        folder = Path(sys.argv[1]).resolve()
        build(folder / "Koma-Comparison.html", folder / BOOK)
    else:
        raise SystemExit("Usage: python3 scripts/build-matrix.py [package-root]")
