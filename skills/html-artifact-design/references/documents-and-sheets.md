# 문서지와 시트

위에서 아래로 읽고 인쇄하거나 서명하는 글은 문서지로, 찾고 견주는 표는 시트로 쓴다. 둘 다 `<html data-masc-foundation="on">` 에서 테마를 따라간다.

| 쓰임 | 틀 |
|---|---|
| 규정, 공문, 제안서, 회의록, 계약 초안 | `<article class="masc-paper">` |
| 명단, 재고, 예산, 일정, 견적 비교 | `<main class="masc-doc">` 안의 `<div class="masc-sheet">` |

## 문서지

- `.masc-paper-head` 에 제목과 문서 정보를 둔다. 문서 정보는 `<dl class="masc-kv">` 로 쓴다.
- 결재나 서명이 필요한 글에만 `<table class="masc-sign">` 을 `<h1>` 앞에 둔다. 이름 줄 아래의 빈칸이 서명할 자리다.
- 제목 번호(`1.`, `2.1`)는 글자로 적는다. CSS 로 매긴 번호는 내보낸 워드와 한글 파일에 남지 않는다.
- 각주는 본문에 `<sup>1</sup>`, 글 끝에 `<ol class="masc-notes">` 로 쓴다.
- 문서지 안에는 `.masc-card` 와 `.masc-kpi` 를 넣지 않는다. 종이 위에 상자가 겹친다.

## 시트

- 표를 `<div class="masc-sheet" role="region" tabindex="0" aria-label="…">` 로 감싼다. 머리글(`<thead>`)과 합계(`<tfoot>`)는 스크롤해도 남고, 행 이름을 `<th>` 로 쓰면 왼쪽에도 남는다. 스무 줄까지는 모든 줄이 보이고, 더 길면 틀 안에서 스크롤한다. 높이와 스크롤은 기본 모양이 정한다. `.masc-sheet` 에 `max-height` 나 `overflow` 를 쓰면 짧은 표의 마지막 줄이 합계 뒤에 숨는다.
- 읽는 사람이 물어볼 것을 행 이름 바로 옆 열에 둔다. 휴대폰에서는 앞의 두세 열만 보이고 나머지는 옆으로 밀어야 나온다. 「그날 누가 이겼지?」에 답할 표면 날짜 다음이 이긴 팀이다.
- 숫자 칸과 그 머리글에 `class="masc-num"` 을 준다. 오른쪽으로 맞춘다.
- 크기를 한눈에 보일 열에는 `class="masc-num masc-fill" style="--fill:57%"` 로 숫자 뒤에 막대를 깐다. 한 표에 한두 열만 쓴다.
- 판정 칸에는 `data-tone="ok|warn|err|info"` 를 준다. 색만으로 말하지 않고 `부족` 처럼 글자로도 적는다.
- 표마다 `<caption>` 을 쓴다. 내보낸 엑셀에서 시트 이름이 된다. 표 밖의 글은 맨 앞 「안내」 시트에 모인다. 합계는 `<tfoot>` 에 쓴다.
- 예산, 견적, 재고처럼 받은 사람이 엑셀로 고쳐 쓸 표에는 계산한 칸마다 수식을 적는다. `<td data-masc-formula="=C2*D2">900,000</td>` 처럼 칸에는 계산한 값을 쓰고 수식은 속성에 쓴다. 엑셀에서 수량을 고치면 금액이 따라 바뀐다.
  - 주소는 내보낸 시트의 주소다. 머리글 첫 줄이 1행, 첫 칸이 A열이고 `<caption>` 은 세지 않는다. 같은 표의 칸만 가리킨다.
  - 사칙연산, 괄호, `%`, `SUM`, `AVERAGE`, `MIN`, `MAX`, `ROUND` 만 쓴다.
  - 수식이 가리키는 칸에는 숫자만 쓴다. `24명`, `12,000원` 은 글자라서 계산하지 못한다. 단위는 머리글에 쓴다.
  - 위 칸을 더한 합계는 `<tfoot>` 첫 줄에 쓰면 저절로 수식이 된다. 그 아래의 부가세와 총액에는 `=ROUND(B7*10%,0)`, `=B7+B8` 처럼 직접 적는다. 위 칸이 반올림해 보인 값이면 합계에도 `=SUM(B2:B6)` 을 적는다.
  - 제목이나 글에 표의 숫자를 다시 쓰면 그 숫자를 표에 잇는다. `<strong data-masc-formula="='월 납품 내역'!D8">1,096,700원</strong>` 처럼 숫자마다 따로 감싸고 `='캡션'!칸` 을 적는다. 그러면 「안내」 시트의 그 줄도 표를 따라 바뀐다. 잇지 않은 숫자는 표를 고쳐도 그대로라서 맨 위 총액과 표의 총액이 어긋난다.
  - 계산한 값이 칸에 보이는 숫자와 다르면 수식이 빠진다. 게시한 뒤 `look` 의 `formulas.problems` 를 보고 다음 판에서 고친다. 작년 금액처럼 원래 고정된 숫자는 그대로 둔다. `unread` 가 0 보다 크면 캡션, 칸 안의 요소, 문단 여럿을 담은 요소처럼 쓸 수 없는 곳에 적은 수식이 있다.
- 시트가 여럿이면 `.masc-tabs` 를 쓴다. `<input type="radio">`, `<label for>`, `.masc-tab` 이 한 묶음이고, 묶음을 차례로 늘어놓는다. `name` 은 한 `.masc-tabs` 안에서 같게, 다른 `.masc-tabs` 와는 다르게 쓴다. 두 곳이 같은 `name` 을 쓰면 한쪽을 누를 때 다른 쪽 내용이 사라진다. `id` 는 문서 안에서 모두 다르게 쓴다. `data-side="bottom"` 이면 탭이 아래에 온다. 인쇄와 내보낸 파일에는 모든 탭이 들어간다.

## 예시: 문서지

```html
<!DOCTYPE html>
<html lang="ko" data-masc-foundation="on">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>자료실 이용 규정 개정안</title></head>
<body>
<article class="masc-paper">
<header class="masc-paper-head">
<table class="masc-sign"><tr><th rowspan="2">결재</th><th>담당</th><th>검토</th><th>승인</th></tr><tr><td></td><td></td><td></td></tr></table>
<h1>자료실 이용 규정 개정안</h1>
<dl class="masc-kv"><dt>문서 번호</dt><dd>자료-2027-03</dd><dt>시행일</dt><dd>2027년 2월 1일</dd><dt>받는 곳</dt><dd>전 부서</dd></dl>
</header>
<p>빌린 책이 제때 돌아오지 않아 예약한 사람이 평균 9일을 기다립니다. 대출 기간을 줄이는 대신 연장을 쉽게 하고, 예약이 걸린 책은 연장할 수 없게 고칩니다.</p>
<h2>1. 바꾸는 까닭</h2>
<p>지난해 대출 1,204건 가운데 연체는 318건입니다. 연체의 절반은 사흘 안에 돌아왔습니다. 잊어버린 것이지 책이 더 필요했던 것이 아닙니다.<sup>1</sup></p>
<h2>2. 바뀌는 내용</h2>
<table>
<caption>개정 전과 뒤</caption>
<thead><tr><th>항목</th><th>지금</th><th>개정안</th></tr></thead>
<tbody>
<tr><td>대출 기간</td><td>21일</td><td>14일</td></tr>
<tr><td>연장</td><td>직접 찾아와 신청, 한 번</td><td>알림에서 바로 신청, 두 번</td></tr>
<tr><td>예약이 걸린 책</td><td>연장할 수 있음</td><td>연장할 수 없음</td></tr>
<tr><td>반납 알림</td><td>없음</td><td>사흘 전과 당일</td></tr>
</tbody></table>
<h3>2.1 연체한 사람</h3>
<p>연체한 날만큼 새로 빌릴 수 없습니다. 이 규칙은 그대로 둡니다.</p>
<h2>3. 시행 순서</h2>
<ol><li>1월 셋째 주에 모든 부서에 알립니다.</li><li>1월 넷째 주에 반납 알림을 켭니다.</li><li>2월 1일부터 새로 빌리는 책에 적용합니다. 이미 빌린 책은 원래 기간을 지킵니다.</li></ol>
<blockquote>예약이 걸린 책을 먼저 돌려주자는 것이 이번 개정의 전부입니다. 벌칙을 늘리지 않습니다.</blockquote>
<ol class="masc-notes"><li>자료실 대출 기록, 2026년 1월부터 12월까지. 사흘 안에 돌아온 연체 161건.</li></ol>
</article>
</body></html>
```

## 예시: 시트

```html
<!DOCTYPE html>
<html lang="ko" data-masc-foundation="on">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>12월 지점별 재고와 매출</title></head>
<body>
<main class="masc-doc">
<header class="masc-hero"><h1>12월 지점별 재고와 매출</h1><p class="masc-subtitle">재고가 일주일치보다 적은 지점은 서면과 동성로입니다.</p></header>
<div class="masc-tabs" data-side="bottom">
<input type="radio" name="book" id="stock" checked><label for="stock">재고</label>
<section class="masc-tab"><div class="masc-sheet" role="region" tabindex="0" aria-label="지점별 재고"><table>
<caption>지점별 재고</caption>
<thead><tr><th>지점</th><th class="masc-num">재고(개)</th><th class="masc-num">하루 판매</th><th class="masc-num">남은 날</th><th>상태</th><th>들어올 날</th><th>메모</th></tr></thead>
<tbody>
<tr><th>강남</th><td class="masc-num">1,840</td><td class="masc-num">92</td><td class="masc-num masc-fill" style="--fill:67%" data-masc-formula="=B2/C2">20</td><td data-tone="ok">넉넉함</td><td>2027-01-11</td><td>연말 행사 물량이 남았습니다.</td></tr>
<tr><th>홍대</th><td class="masc-num">1,120</td><td class="masc-num">80</td><td class="masc-num masc-fill" style="--fill:47%" data-masc-formula="=B3/C3">14</td><td data-tone="ok">넉넉함</td><td>2027-01-08</td><td></td></tr>
<tr><th>잠실</th><td class="masc-num">760</td><td class="masc-num">76</td><td class="masc-num masc-fill" style="--fill:33%" data-masc-formula="=B4/C4">10</td><td data-tone="info">보통</td><td>2027-01-06</td><td></td></tr>
<tr><th>서면</th><td class="masc-num">245</td><td class="masc-num">49</td><td class="masc-num masc-fill" style="--fill:17%" data-masc-formula="=B5/C5">5</td><td data-tone="warn">부족</td><td>2027-01-04</td><td>주말 전에 잠실에서 옮깁니다.</td></tr>
<tr><th>동성로</th><td class="masc-num">90</td><td class="masc-num">45</td><td class="masc-num masc-fill" style="--fill:7%" data-masc-formula="=B6/C6">2</td><td data-tone="err">급함</td><td>2027-01-02</td><td>택배로 먼저 보냅니다.</td></tr>
<tr><th>광주</th><td class="masc-num">528</td><td class="masc-num">33</td><td class="masc-num masc-fill" style="--fill:53%" data-masc-formula="=B7/C7">16</td><td data-tone="ok">넉넉함</td><td>2027-01-13</td><td></td></tr>
<tr><th>대전</th><td class="masc-num">396</td><td class="masc-num">36</td><td class="masc-num masc-fill" style="--fill:37%" data-masc-formula="=B8/C8">11</td><td data-tone="info">보통</td><td>2027-01-08</td><td></td></tr>
</tbody>
<tfoot><tr><th>합계</th><td class="masc-num">4,979</td><td class="masc-num">411</td><td></td><td></td><td></td><td></td></tr></tfoot>
</table></div></section>
<input type="radio" name="book" id="sales"><label for="sales">매출</label>
<section class="masc-tab"><div class="masc-sheet" role="region" tabindex="0" aria-label="지점별 매출"><table>
<caption>지점별 매출 (만 원)</caption>
<thead><tr><th>지점</th><th class="masc-num">10월</th><th class="masc-num">11월</th><th class="masc-num">12월</th><th class="masc-num">12월 비율</th></tr></thead>
<tbody>
<tr><th>강남</th><td class="masc-num">8,120</td><td class="masc-num">8,460</td><td class="masc-num">11,040</td><td class="masc-num masc-fill" style="--fill:40.7%" data-masc-formula="=D2/$D$5">40.7%</td></tr>
<tr><th>홍대</th><td class="masc-num">6,300</td><td class="masc-num">6,150</td><td class="masc-num">9,600</td><td class="masc-num masc-fill" style="--fill:35.4%" data-masc-formula="=D3/$D$5">35.4%</td></tr>
<tr><th>서면</th><td class="masc-num">4,010</td><td class="masc-num">4,380</td><td class="masc-num">6,480</td><td class="masc-num masc-fill" style="--fill:23.9%" data-masc-formula="=D4/$D$5">23.9%</td></tr>
</tbody>
<tfoot><tr><th>합계</th><td class="masc-num">18,430</td><td class="masc-num">18,990</td><td class="masc-num">27,120</td><td class="masc-num">100.0%</td></tr></tfoot>
</table></div></section>
<input type="radio" name="book" id="trend"><label for="trend">추이</label>
<section class="masc-tab"><figure data-masc-chart="line"><figcaption>지점별 매출 추이 (만 원)</figcaption><table><tr><th>월</th><th>강남</th><th>홍대</th><th>서면</th></tr><tr><td>10월</td><td>8120</td><td>6300</td><td>4010</td></tr><tr><td>11월</td><td>8460</td><td>6150</td><td>4380</td></tr><tr><td>12월</td><td>11040</td><td>9600</td><td>6480</td></tr></table></figure></section>
</div>
</main>
</body></html>
```
