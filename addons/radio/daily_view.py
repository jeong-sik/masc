"""Local HTML for the production desk. The public player never loads this file."""

from datetime import datetime
from html import escape


STYLE = """:root{--bg:#f4f1e9;--ink:#212a28;--sub:#53635b;--line:#d7dacf;--p:#fcfbf7;--pine:#074c42;--gold:#ffcf66;--accent:#ac3e24}
*{box-sizing:border-box}
body{margin:0;color:var(--ink);background:var(--bg);font:16px/1.67 -apple-system,BlinkMacSystemFont,"Apple SD Gothic Neo","Noto Sans KR",sans-serif;word-break:keep-all;overflow-wrap:anywhere;-webkit-font-smoothing:antialiased}
header{background:var(--pine);color:#fffdf6;padding:24px 0 32px}
header a{color:#fffdf6;text-decoration:none}
header a:hover{text-decoration:underline}
main,.inner{width:min(1100px,92%);margin:auto}
.flex{display:flex;align-items:center;justify-content:space-between;gap:8px 14px;flex-wrap:wrap}
.brand{font-weight:800;letter-spacing:.02em}
.mono,time{font:600 .82rem/1.35 ui-monospace,SFMono-Regular,monospace;font-variant-numeric:tabular-nums}
.mono{text-transform:uppercase;letter-spacing:.1em}
.dial{height:22px;margin-top:21px;position:relative;background:repeating-linear-gradient(90deg,#fff5 0 1px,transparent 1px 10px) left bottom/100% 7px no-repeat,repeating-linear-gradient(90deg,#fff9 0 1px,transparent 1px 50px) left bottom/100% 16px no-repeat}
.dial:before{content:"";background:var(--gold);height:25px;width:4px;position:absolute;left:24%}
h1,h2,h3,p,blockquote{margin:0}
h1{font-size:clamp(30px,5vw,50px);line-height:1.25;margin:24px 0 8px;letter-spacing:-.045em}
h2{font-size:clamp(21px,3.2vw,29px);line-height:1.4;letter-spacing:-.025em}
h3{font-size:1.15rem;line-height:1.5;letter-spacing:-.015em}
header p{color:#deebe2;max-width:710px}
header .mono{color:var(--gold)}
a{color:var(--pine);text-underline-offset:.2em}
a:hover{color:var(--accent)}
header a:hover{color:var(--gold)}
button,input,select{font:inherit;line-height:1.4;border:1px solid #bbc5bc;border-radius:8px;padding:.65em .9em;color:var(--ink);background:var(--p);min-height:44px;max-width:100%}
button,summary,select{cursor:pointer}
button:hover,button[aria-pressed="true"]{background:var(--pine);color:white;border-color:var(--pine)}
input[type=search]{flex:1 1 210px;min-width:0}
:focus-visible{outline:3px solid #bb5300;outline-offset:3px}
nav{display:flex;gap:7px;align-items:center;flex-wrap:wrap;padding:18px 0}
nav .meta{margin-left:6px}
.filters{display:grid;grid-template-columns:auto auto minmax(140px,1fr);gap:9px}
.stats{display:grid;grid-template-columns:repeat(4,1fr);gap:1px;background:var(--line);border:1px solid var(--line);border-radius:14px;overflow:hidden;margin:24px 0 6px}
.stats div{padding:15px 19px;background:var(--p);color:var(--sub);font-weight:500;font-size:.9rem}
.stats strong{display:block;font-size:clamp(22px,4vw,31px);font-weight:750;color:var(--ink);line-height:1.45;letter-spacing:-.03em;font-variant-numeric:tabular-nums}
.grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:16px 18px;align-items:start;margin:5px 0 16px}
details,article,.box{border:1px solid var(--line);border-radius:14px;background:var(--p)}
details{overflow:hidden;margin:12px 0;scroll-margin-top:10px}
details[open]{border-color:#849e92}
summary{padding:18px 22px;list-style:none;display:flex;align-items:center;gap:15px}
summary::-webkit-details-marker{display:none}
summary:after{content:"+";font:400 24px ui-monospace,monospace;color:var(--sub);margin-left:auto}
details[open]>summary:after{content:"−"}
summary:hover{background:#edf2e9}
summary b,summary small{display:block}
summary b{font-size:1.18rem;letter-spacing:-.018em}
summary .info{flex:1}
summary .tag{width:88px;flex:0 0 88px}
.tag{font:700 .78rem/1.55 ui-monospace,monospace;letter-spacing:.035em;color:var(--pine)}
.tag time{display:block;font-size:1.25rem}
.cinema .tag{color:#934723}
.meta,small{font-size:.88rem;line-height:1.6;color:var(--sub)}
.card{padding:21px 24px 23px;border-top:1px solid var(--line)}
.loud{padding:16px 18px;margin:9px 0 17px;background:#edf2e9;border-left:3px solid var(--pine);font-size:1.15rem;line-height:1.65;border-radius:0 10px 10px 0}
.label{display:block;color:var(--accent);font-weight:700;font-size:.85rem;margin:13px 0 4px}
.grid article,.box{padding:19px 21px}
.box{margin:12px 0}
.box .label,article .label,.card>.label:first-child{margin-top:0}
.grid article{height:100%}
.grid p,.box p{margin:6px 0}
.pane{min-width:0}
.pane p{margin-top:7px}
aside{margin:16px 0 2px;border-top:1px solid var(--line);padding-top:12px}
aside a{display:inline-block;margin:2px 6px 2px 0}
audio{height:40px;width:100%;display:block;min-width:0;margin:12px 0 8px}
footer{margin:26px auto 52px;color:var(--sub);font-size:.86rem}
.tagline{font-weight:600}
table{width:100%;border-spacing:0;border-collapse:collapse;font-variant-numeric:tabular-nums;font-size:.93rem;text-align:left}
td,th{border-bottom:1px solid var(--line);padding:10px 7px;vertical-align:top}
td:first-child,th:first-child{white-space:nowrap}
th{font-size:.81rem;color:var(--sub)}
.turn{padding:13px 0;display:grid;grid-template-columns:94px minmax(0,1fr);gap:8px;border-bottom:1px solid var(--line)}
.turn p+p{margin-top:6px}
.turn:last-child{border-bottom:none}
[hidden]{display:none!important}
@media(max-width:690px){.grid{grid-template-columns:1fr}.stats{grid-template-columns:1fr 1fr}.stats div{padding:12px 14px}.card,.box,.grid article{padding:15px 15px}summary{padding:13px 12px;gap:9px}summary .tag{width:62px;flex-basis:62px}.tag time{font-size:1.04rem}summary b{font-size:1.03rem}nav{gap:6px}button,select,input{padding:10px;font-size:.91rem}.turn{grid-template-columns:1fr;gap:3px}td,th{padding:8px 3px}table{font-size:.88rem}.loud{font-size:1.03rem;padding:12px}.brand{font-size:.9rem}header{padding:16px 0 23px}.filters{grid-template-columns:1fr 1fr}.filters input{grid-column:1/-1}body{font-size:15px}}
@media print{body{background:white;color:black;font-size:10pt}header{background:white;color:black;padding:0}header p,header a,header .mono{color:black}nav,.filters,.dial,footer,audio,button{display:none}details{break-inside:avoid}summary:after{display:none}.card{padding:10px}article{break-inside:avoid}.turn{break-inside:avoid}}
.summary{max-width:100%}
.info{min-width:0}
.card p{white-space:pre-line}
.card a{display:inline-block;margin:8px 9px 0 0}
.brief{max-width:74ch}
.brief strong{display:block;color:var(--pine);margin:14px 0 3px}
.brief a{display:block;width:fit-content;max-width:100%;font-size:.92rem;font-weight:500}
.actions{margin:15px 0;display:flex;gap:10px;align-items:center;flex-wrap:wrap}
.actions a{padding:6px 8px}
.card a,.actions a{font-weight:650}
details[data-card] .tag{font-family:inherit;word-break:normal}
#empty{text-align:center;padding:30px 10px;color:var(--sub)}
.preview header{padding:16px 0 20px}
.preview .dial{margin-top:10px}
.preview h1{margin:10px 0 4px;font-size:clamp(28px,4vw,40px)}
.preview .actions{margin:6px 0}
.preview .stats{margin:16px 0 6px}
.preview .stats div{padding:9px 14px}
.preview nav{padding:8px 0 12px}
@media(min-width:691px){.filters{grid-template-columns:auto auto minmax(120px,1fr) auto}}
.preview .box{padding:10px 14px;font-size:.92rem;color:var(--sub)}
@media(max-width:690px){
 .preview header{padding:12px 0 15px}
 .preview .stats{grid-template-columns:repeat(4,minmax(0,1fr));margin-top:12px}
 .preview .stats div{padding:7px 3px;text-align:center;font-size:.79rem}
 .filters{grid-template-columns:1fr 1fr auto}
 .filters input{grid-row:2}
 .filters button{padding:8px}
 .preview .actions{gap:4px}
 .preview .actions a{padding:7px 4px}
}
@media(max-width:420px){
 .filters{grid-template-columns:minmax(0,1fr) auto}
 .filters input{grid-column:1;grid-row:2}
 .filters select{width:100%;min-width:0}
 .filters button{grid-column:2}
}
/* Avoid moving a button under the pointer when a filtered page is resized. */
html:has(.filters :focus){overflow-anchor:none}
@media print{.actions,nav,#empty,.filters{display:none}}
"""
SCRIPT = """const $=q=>document.querySelector(q), all=q=>Array.from(document.querySelectorAll(q));
const tabs=all('button[data-view]'), cards=all('[data-card]'), query=$('#query'), where=$('#where'), out=$('#count');
let current=tabs[0].dataset.view;
function apply(){
  const key=query.value.trim().toLocaleLowerCase(),ch=where.value;let n=0,solo=null;
  for(const el of all('[data-pane]'))el.hidden=current!==el.dataset.pane;
  for(const b of tabs)b.setAttribute('aria-pressed',String(b.dataset.view===current));
  for(const el of cards){
    const ok=el.dataset.card===current&&(!ch||!el.dataset.ch||el.dataset.ch.split(' ').includes(ch))&&(!key||el.textContent.toLocaleLowerCase().includes(key));
    el.hidden=!ok;
    if(ok){n++;solo=el}else el.querySelectorAll('audio').forEach(a=>a.pause())
  }
  if(n===1&&solo.tagName==='DETAILS')solo.open=true;
  $('#empty').hidden=n>0;
  out.textContent=n?n+'건':'일치하는 항목이 없습니다.';
  $('#expand').hidden=!cards.some(c=>!c.hidden&&c.tagName==='DETAILS');
  where.disabled=!cards.some(c=>c.dataset.card===current&&c.dataset.ch);
}
for(const b of tabs)b.onclick=()=>{current=b.dataset.view;query.value='';where.value='';apply()};
$('#expand').onclick=()=>{let rows=cards.filter(c=>c.tagName==='DETAILS'&&!c.hidden);let expand=rows.some(c=>!c.open);rows.forEach(c=>c.open=expand)};
$('#clear').onclick=()=>{query.value='';where.value='';apply();query.focus()};
query.oninput=apply;where.onchange=apply;
document.addEventListener('play',ev=>{for(const a of all('audio'))if(a!==ev.target)a.pause()},true);
let folded=[];window.onbeforeprint=()=>{folded=all('details:not([open])').filter(a=>!a.hidden);folded.forEach(a=>a.open=true)};
window.onafterprint=()=>folded.forEach(a=>a.open=false);
apply();
"""


def page(edition, tabs, stats, days, *, local, preview=False):
    station = edition.station
    tz = station.tz()
    fmt = datetime.fromtimestamp(edition.at, tz).strftime("%m.%d %H:%M:%S")
    number = "".join(f"<div><strong>{n}</strong>{escape(title)}</div>" for title, n in stats)
    nav, panels, channels = [], [], set()
    for name, (title, help_text, cards) in tabs.items():
        nav.append(f'<button type="button" data-view="{name}">{escape(title)}</button>')
        panels.append(f'<div class="box" data-pane="{name}">{escape(help_text)}</div>')
        for channel, tag, heading, caption, content, opened, audio in cards:
            channels.update(channel.split())
            panels.append(
                f'<details data-card="{name}" data-ch="{escape(channel)}" {"open" if opened else ""}>'
                f'<summary><span class="tag">{escape(channel.upper())}<time>{escape(tag)}</time></span>'
                f'<span class="info"><b>{escape(heading or "")}</b><small>{escape(caption)}</small></span></summary>'
                f'<div class="card">{audio if local else ""}{content}</div></details>'
            )
    options = "".join(f'<option value="{escape(ch)}">{escape(ch.upper())}</option>' for ch in sorted(channels))
    actions = ""
    heading = "내일의 방송 준비실" if preview else "오늘의 방송 준비실"
    hint = "방송 직전에 날짜와 출처를 다시 확인하세요." if preview else "시간대별 준비와 실제 방송 기록을 함께 살펴보세요."
    if preview:
        actions = ('<div class="actions"><a href="index.html">오늘의 방송 준비실</a>'
                   '<a href="tomorrow.html">내일 편성 새로고침</a></div>')
    elif local:
        actions = ('<div class="actions"><a href="tomorrow.html">내일의 방송 준비실 →</a>'
                   f'<a href="{edition.day}.zip" download>이 날짜의 HTML과 CSV 받기 ↓</a>'
                   f'<a href="index.html">최신판</a><a href="{edition.day}.html">이 날짜 고정 링크</a></div>')
        if days:
            links = "".join(f'<a href="{day}.html">{day}</a>' for day in days)
            actions += ('<details><summary>지난 준비실</summary><div class="card">' + links + '</div></details>')
    title = f"{edition.day} · {escape(station.name)} {heading}"
    return f"""<!doctype html>
<html lang="ko"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="referrer" content="no-referrer">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; media-src 'self' file:">
<title>{title}</title><style>{STYLE}</style></head>
<body class="{'preview' if preview else 'desk'}"><header><div class="inner"><div class="flex"><div class="brand">◉ {escape(station.name)}  /  제작진 전용</div>
<div class="mono">{edition.day} · {escape(station.timezone)}</div></div><div class="dial"></div>
<h1>{heading}</h1><p>{escape(station.motto)}</p>
<p>기록 기준 {fmt} · {hint}</p></div></header>
<main><section class="stats">{number}</section>{actions}
<nav aria-label="자료 선택">{"".join(nav)}<span class="meta" id="count" role="status"></span></nav>
<div class="filters"><select id="where" aria-label="채널"><option value="">모든 채널</option>{options}</select>
<button id="expand" type="button">모두 열기·접기</button>
<input id="query" type="search" autocomplete="off" aria-label="검색" placeholder="방송, 출연자, 곡, 매체 검색">
<button id="clear" type="button">필터 초기화</button></div>
{"".join(panels)}<p id="empty" hidden>여기에 표시할 자료가 아직 없습니다.</p>
<footer>제작 메모와 편집 의견은 내부 자료입니다. 외부에 공유할 때는 공개 가능한 대목만 골라 주세요.</footer>
</main><script>{SCRIPT}</script></body></html>""".encode()
