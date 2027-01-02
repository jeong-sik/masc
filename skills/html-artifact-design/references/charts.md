# `data-masc-chart` 표 규격

```html
<figure data-masc-chart="column">
  <figcaption>주간 배포 건수</figcaption>
  <table>
    <tr><th>항목</th><th>성공</th><th>롤백</th></tr>
    <tr><td>W48</td><td>14</td><td>1</td></tr>
    <tr><td>W49</td><td>19</td><td>0</td></tr>
  </table>
</figure>
```

- `data-masc-chart` 값은 보여 줄 것에 맞춰 하나를 고른다. 표 모양은 모두 같다.

  | 보여 줄 것 | 값 |
  |---|---|
  | 항목끼리 크기 비교 | `column`, 이름이 길면 `bar` |
  | 합계와 그 안의 구성 | `stacked` |
  | 시간에 따른 변화 | `line`, 계열이 하나이고 양이 중요하면 `area` |
  | 전체에서 차지하는 비율 | `pie` |
  | 행과 열이 만나는 자리마다의 크기(요일×시간대) | `heatmap` |
- 첫 열 헤더는 범주 이름(예: `항목`), 나머지 열 헤더는 계열 이름, 각 데이터 행 첫 셀은 범주명이다.
- 수치 셀은 순수 숫자(`12`, `-4.5`, `0`) 또는 결측 빈 셀만 허용한다(`12건`, `1,200`, `45%`처럼 단위·쉼표를 섞지 않는다). `line` 차트는 빈 셀에서 선을 자연스럽게 끊는다.
- `line`과 `area`에서는 달라진 때의 줄에 `<tr data-masc-note="필터를 켬">`처럼 한마디를 적는다. 그 자리에 세로선과 말이 서고 값이 적힌다. 견줄 값만 보이려면 `data-masc-note=""`로 비워 둔다. 바로 앞 줄과 마지막 줄이 그런 자리다. 말은 열 글자 안팎으로, 모두 서너 줄까지만 적는다. 계열이 셋 이상이면 값은 나오지 않는다. 이 말은 그림에만 있고 표와 엑셀에는 없으니, 꼭 알아야 할 일이면 `<figcaption>`에도 쓴다.
- `pie`와 `area`는 계열이 하나여야 한다. `pie`, `stacked`, `heatmap`은 음수를 받지 않고, `pie`는 합계가 양수여야 한다. `stacked`는 빈 셀도 받지 않는다. 부분 하나를 모르면 합계도 모르기 때문이다. 맞지 않으면 차트 없이 표만 보인다.
- 차트 표에서는 `rowspan`/`colspan` 병합이나 중첩 서식을 쓰지 않는다(일반 본문 표에서는 사용 가능).
- 같은 `<figure>` 안에 직접 만든 `<svg>`를 넣으면 자동 차트 합성은 건너뛴다.
- 루트 `<html>`에 `data-masc-foundation="off"`가 설정되어 있으면 파운데이션 CSS와 함께 `data-masc-chart` 자동 SVG 합성도 비활성화된다.
- `data-masc-chart` 자동 차트 합성은 대시보드 프리뷰와 다운로드, 공유 링크, PDF·HWPX·HWP·DOCX·PPTX·Markdown 내보내기에서 일어난다. XLSX에는 고칠 수 있는 엑셀 차트로 들어간다. 내보낸 HTML에서는 표 그대로 보인다.
- 산출물은 PDF·HWPX·HWP·DOCX·PPTX·XLSX·Markdown·HTML로 내보낼 수 있다. `<details>`와 `.masc-tabs`는 펼쳐진 채로 들어간다. 직접 만든 라디오 탭은 PDF에 고른 탭만 찍히니 `@media print`에서 모든 칸을 펼친다.
- 내보낸 문서의 차례와 슬라이드는 `<h1>`~`<h6>`에서, 엑셀 시트는 `<table>`에서 나온다. 제목과 표를 `<div>`로 흉내 내지 않는다. 머리글은 `<thead>`, 합계는 `<tfoot>`에 쓴다. 그래야 엑셀에서 머리글이 고정되고 합계가 수식이 된다.
