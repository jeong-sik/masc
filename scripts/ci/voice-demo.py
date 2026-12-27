"""Package the exact receiver dialog, styles and silent peer check in one offline file."""
from pathlib import Path

site = Path("addons/radio/site")
page = (site / "index.html").read_text(encoding="utf-8")
start = page.index('<dialog id="preview-room"')
dialog = page[start:page.index("</dialog>", start) + len("</dialog>")]
opening = """<!doctype html>
<html lang="ko">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'none'; media-src 'none'; form-action 'none'; base-uri 'none'">
<title>라디오 무료 체험 · MASC</title>
<style>
:root {
  --panel:#fffdf7; --panel-alt:#ffffff; --text:#23271e; --muted:#625f55;
  --sunken:#f4f0e7; --accent:#995127; --on-accent:#fff; --guest:#12614f;
  --border:#c8c5b6; --line:#dcd7c8; --ok:#12614f; --live-ink:#ae2e20;
  --display:"Apple SD Gothic Neo","Noto Sans CJK KR",system-ui,sans-serif;
  font: 16px/1.55 var(--display); color:var(--text);
  background:#f4efe4; -webkit-text-size-adjust:100%;
}
* { box-sizing:border-box }
[hidden] { display:none !important }
body { margin:0; min-height:100vh; display:grid; align-content:center; word-break:keep-all; overflow-wrap:anywhere }
button,input,textarea { font:inherit }
button { cursor:pointer; color:inherit; touch-action:manipulation }
.btn-secondary,.btn-primary { border:1px solid var(--border); padding:9px 15px; border-radius:10px; background:var(--panel); font-weight:650 }
.btn-primary { background:var(--accent); color:white; border-color:var(--accent) }
button:focus-visible, input:focus-visible,textarea:focus-visible { outline:3px solid var(--guest); outline-offset:3px }
main { width:min(910px,92vw); margin:28px auto }
header,.signature,.deck { display:flex; align-items:center; justify-content:space-between; gap:10px }
header { padding:0 0 16px; border-bottom:1px solid #c6c1b0 }
.signature { font-size:1.05rem; letter-spacing:.04em; font-weight:850 }
.signature svg { flex:none }
header small { font-size:.82rem; color:var(--guest); font-weight:700 }
main article { padding:clamp(24px,5vw,48px) 0; display:grid; grid-template-columns:1fr 1fr; align-items:center; gap:5% }
h1 { margin:0; font-size:clamp(2rem,4.6vw,3.2rem); line-height:1.22; letter-spacing:-.06em }
h1 span { color:var(--accent) }
main p { font-size:1rem; line-height:1.75; color:var(--muted); margin:14px 0 0; max-width:37ch }
.receiver { background:#123e34; color:#fff9e8; border-radius:24px; padding:clamp(18px,3vw,30px); min-width:0 }
.receiver .deck { font-weight:600; font-size:.87rem; color:#f9c786 }
.receiver b { font-size:1.55rem; display:block; margin-top:22px; letter-spacing:-.03em }
.receiver small { color:#d3ddd1; font-size:.91rem }
.receiver svg { width:100%; height:72px; display:block; margin:18px 0 8px }
.receiver #preview-open { margin-top:18px; background:#ffd299; color:#352618; border:none; font-weight:740; min-height:52px; border-radius:12px; width:100% }
.receiver #preview-open:focus-visible { outline-color:white }
.actions { display:grid; grid-template-columns:1fr 1fr; gap:12px }
.actions button { background:transparent; text-align:left; border:1px solid var(--border); border-radius:16px; padding:20px 24px; min-width:0 }
.actions button:hover { background:var(--panel) }
.actions b { display:flex; justify-content:space-between; align-items:baseline; font-size:1.12rem }
.actions b::after { content:"→"; color:var(--accent) }
.actions span { display:block; font-size:.91rem; margin-top:6px; color:var(--muted) }
#draft { background:var(--panel); margin-top:20px; border-radius:20px; padding:24px }
#draft h2 { font-size:1.25rem; margin:0 0 12px }
#draft p { margin:0 0 16px; max-width:100%; font-size:.9rem; }
#draft label { font-size:.9rem; font-weight:600 }
#draft input,#draft textarea { display:block; margin:6px 0 14px; padding:10px; resize:vertical; width:100%; border:1px solid var(--border); border-radius:8px; background:#fff; color:inherit }
footer { color:var(--muted); font-size:.85rem; margin-top:20px; line-height:1.7 }
@media (max-width:720px) {
  main { max-width:460px; margin:18px auto }
  main article { grid-template-columns:1fr; gap:18px; padding:20px 0 14px }
  .actions { grid-template-columns:1fr; gap:10px }
  .actions button { padding:13px 16px }
  .actions span { margin-top:3px }
  .receiver svg { height:40px; margin:10px 0 0 }
  .receiver b { margin-top:9px; font-size:1.3rem }
  .receiver #preview-open { margin-top:12px; min-height:44px }
  main p { font-size:.93rem; margin-top:10px }
  header { padding-bottom:10px }
  footer { margin-top:12px }
}
"""
body = """
</style></head><body>
<main>
<header>
<div class="signature"><svg viewBox="0 0 34 25" width="33" height="24" aria-hidden="true">
<g fill="none" stroke="currentColor" stroke-width="2.8" stroke-linecap="round"><path d="M3 9v7m7-12v17M17 2v21m7-17v13m7-10v7"/></g></svg>MASC RADIO</div>
<small>오프라인 체험</small>
</header>
<article>
<div>
<h1>방금 들은 곡에<br><span>사연을 담아 보세요.</span></h1>
<p>예시 선곡에서 한 곡을 골라 신청서를 써 보세요. 이 파일에서는 방송국으로 아무것도 보내지 않아요.</p>
</div>
<div class="receiver">
<div class="deck"><span>저녁 산책</span><span>예시 선곡</span></div>
<svg viewBox="0 0 344 68" aria-hidden="true" preserveAspectRatio="none">
<defs><pattern id="marks" width="8" height="28" patternUnits="userSpaceOnUse"><path d="M1 0V16" stroke="#adc2ad" stroke-width="2"/></pattern></defs>
<path d="M0 1H344M0 60H344" fill="none" stroke="#87a795"/>
<path d="M0 4H344V24H0Z" fill="url(#marks)"/>
<path d="M1 0V31M41 0V31M81 0V31M121 0V31M161 0V31M201 0V31M241 0V31M281 0V31M321 0V31" fill="none" stroke="#f3f1de" stroke-width="2"/>
<path d="M169 0V58" stroke="#ffc475" stroke-width="4"/><circle cx="169" cy="56" r="7" fill="#ffc475"/></svg>
<b id="example-title"></b>
<small id="example-artist"></small>
<button id="preview-open" aria-haspopup="dialog" hidden></button>
</div>
</article>
<div class="actions">
<button id="rehearse" aria-haspopup="dialog"><b>리허설</b><span>두 사람의 대사를 고치고 기기 음성으로 들어요.</span></button>
<button id="diagnose" aria-haspopup="dialog"><b>기기 점검</b><span>브라우저에서 무음 연결을 직접 시험해요.</span></button>
</div>
<section id="draft" hidden>
<h2>신청 화면 연습</h2>
<p>이 탭에만 남는 초안입니다. 탭을 새로고침하면 지워집니다.</p>
<label>신청곡<input id="song" autocomplete="off" maxlength="160"></label>
<label>사연<textarea rows="3" id="note" autocomplete="off" maxlength="240"></textarea></label>
<button class="btn-secondary" id="clear">초안 지우기</button>
</section>
<footer>마이크와 유료 AI 통화는 꺼져 있어요. 기기에 한국어 음성이 없으면 한 줄씩 읽어 볼 수 있어요.</footer>
</main>
"""
app = """
const byId = id => document.getElementById(id);
const station = { id: "sample", name: "예시 방송국" };
const facts = {
  programme: "저녁 산책", channel: station.id, requests_open: true,
  song: { title: "산책길의 작은 불빛", artist: "여름 정거장" },
  previous_song: { title: "일요일의 창가", artist: "초록 찻집" }
};
byId("example-title").textContent = facts.song.title;
byId("example-artist").textContent = facts.song.artist;
byId("preview-config").parentElement.hidden = true;
window.RadioListening.configure("ko");
window.RadioLiveTools = { context: async () => ({facts}) };
window.RadioPlayer = { outputLevel: () => 0.7 };
const sample = window.RadioLivePreview.bind({
  language: (_, ko) => ko, channel: () => station.id,
  inCall: () => false, interrupt: () => () => {},
  useDraft({query, note}) {
    if (!byId("draft").hidden && (byId("song").value || byId("note").value) &&
        !confirm("신청 화면에 쓰던 곡과 사연을 이 초안으로 바꿀까요?")) return;
    byId("song").value = query;
    byId("note").value = note;
    byId("draft").hidden = false;
    return () => { byId("song").focus(); byId("draft").scrollIntoView({block: "center"}); };
  }
});
sample.configure("preview", station);
for (const [id, panel] of [["rehearse","studio"],["diagnose","device"]]) {
  byId(id).onclick = () => { byId("preview-open").click(); byId("preview-" + panel).click(); };
}
byId("clear").onclick = () => {
  byId("song").value = byId("note").value = "";
  byId("draft").hidden = true;
  byId("preview-open").focus();
};
"""
scripts = [site / name for name in ("listening.js", "live_peer.js", "live_preview.js")]
content = opening + (site / "live.css").read_text(encoding="utf-8") + body + dialog
for source in scripts:
    content += "\n<script>\n" + source.read_text(encoding="utf-8") + "\n</script>"
content += "\n<script>\n" + app + "\n</script></body></html>\n"
Path("artifacts/dashboard/looks/radio-preview.html").write_text(content, encoding="utf-8")
