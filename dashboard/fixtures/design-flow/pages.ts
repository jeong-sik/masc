// 25 December game snapshot. The two clipboard outcomes are example screens.
const style = `
* { box-sizing:border-box }
body { margin:0; color:#14253b; font:16px/1.55 system-ui,sans-serif; background:#f2f5f9; padding:22px }
nav, .pair { display:flex; align-items:center; justify-content:space-between; gap:8px }
nav { font-weight:800; color:#16439a; letter-spacing:.02em }
small { font-size:13px; font-weight:500; color:#5b687a }
h1 { font-size:24px; margin:32px 0 14px; letter-spacing:-.04em }
article, section { padding:20px; border-radius:18px; box-shadow:0 3px 12px #1221310b }
article { color:white; background:linear-gradient(120deg,#0b2147,#15488c) }
article small { color:#d1e3fc }
.score { font-size:45px; font-weight:800; letter-spacing:-.04em; margin:14px 0 0; font-variant-numeric:tabular-nums }
.score em { font:400 28px system-ui; color:#92b5ed }
summary { margin-top:20px; padding:14px 0 0; border-top:1px solid #ffffff4d }
table { margin-top:10px; width:100%; text-align:center; font-size:14px; font-variant-numeric:tabular-nums }
section { background:white; margin:16px 0 }
.option { display:flex; align-items:center }
label { line-height:44px }
input { accent-color:#1856bd; width:18px; height:18px; margin:0 8px 0 0; vertical-align:middle }
a { display:block; border-radius:12px; padding:15px; color:white; text-align:center; text-decoration:none; font-weight:700; background:#1856bd }
strong { display:block; margin:4px 0 }
aside { color:#08744d; font-weight:700; margin-bottom:12px }`

const score = `<article>
  <div class="pair"><small>12월 25일</small><small>경기 종료</small></div>
  <div class="pair score"><span>70</span><em>–</em><span>66</span></div>
  <div class="pair"><b>삼성생명</b><b>신한은행</b></div>
  <details><summary id="quarters">쿼터별 점수</summary>
  <table><tr><th>팀</th><th>1Q</th><th>2Q</th><th>3Q</th><th>4Q</th></tr>
  <tr><td>삼성생명</td><td>23</td><td>25</td><td>7</td><td>15</td></tr>
  <tr><td>신한은행</td><td>25</td><td>14</td><td>14</td><td>13</td></tr></table></details>
</article>`

const draft = (body: string) => `<!doctype html><html lang="ko"><head>
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'">
<meta charset="utf-8"><meta name="viewport" content="width=device-width"><style>${style}</style></head>
<body><nav>WKBL <small>여자프로농구 · 기록실</small></nav>${body}</body></html>`

export const pages = [
  draft(`<h1>경기 결과</h1>${score}<section><strong>공유할 내용</strong>
    <div class="option"><input type="checkbox" id="include"><label for="include">쿼터별 점수 포함</label></div></section>
    <a id="copy" href="https://outside.invalid/copy">경기 정보 복사</a>`),
  draft(`<h1>공유할 경기 정보</h1>${score}<section><aside>경기 정보를 복사했어요</aside>
    <strong>삼성생명 70 – 66 신한은행</strong>
    <small>1Q 23–25 · 2Q 25–14 · 3Q 7–14 · 4Q 15–13</small></section>
    <a href="https://outside.invalid/back">경기 기록으로 돌아가기</a>`),
  draft(`<h1>경기 정보 복사</h1>${score}<section><strong>복사 권한이 필요해요</strong>
    <small>내용을 확인한 뒤 직접 복사해 주세요.</small>
    <details><summary id="text">공유할 내용 보기</summary>
    <p>12월 25일 · 삼성생명 70 – 66 신한은행</p></details></section>
    <a href="https://outside.invalid/back">경기 기록으로 돌아가기</a>`),
]
