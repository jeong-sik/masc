# 스크립트로 움직이는 페이지

값을 바꿔 보는 화면, 3D 모형, 시뮬레이션, 게임처럼 CSS 로는 만들 수 없는 페이지에 쓴다. `keeper_artifact_publish` 에 `format="html_with_scripts"` 로 게시한다. 스크롤에 맞춰 움직이거나 옆으로 넘기는 페이지는 스크립트가 필요 없으니 `references/pages-with-motion.md` 를 따른다.

## 읽는 사람이 보는 차례

1. 열면 스크립트가 멈춘 채로 보인다. 대시보드와 공유 링크가 같다.
2. 「움직이기」를 누르면 페이지가 처음부터 다시 그려지며 스크립트가 돈다. 단추는 「멈추기」로 바뀐다.
3. 멈추거나 다시 열면 1번으로 돌아간다. 입력한 값은 남지 않는다.

PDF, 한글, Word 로 내보낼 때와 내려받은 파일에서는 스크립트가 돌지 않는다. 그래서 누르기 전의 모습이 곧 문서다.

## 되는 것과 안 되는 것

| 된다 | 안 된다 |
|---|---|
| 페이지 안에 쓴 `<script>`, `onclick` | `<script src="…">`, 외부 주소의 그림·글꼴·데이터, `fetch` |
| `<canvas>`, WebGL, `<svg>`, `requestAnimationFrame` | `Worker`, WebAssembly, `eval`, `new Function` |
| `data:` 로 담은 그림, 글꼴, 소리 | `localStorage`, `sessionStorage`, 쿠키. 읽기만 해도 오류가 나서 그 줄에서 스크립트가 멈춘다 |
| 단추, 슬라이더, 입력 칸 | 폼 제출, 새 창, 내려받기, `alert` |
| 틀을 가득 채우는 화면. 읽는 사람은 「움직이기」 옆의 「전체 화면」으로 모니터까지 채운다 | 페이지가 부르는 `requestFullscreen` |

**밖으로 나가는 길이 모두 막힌 것은 아니다.** Firefox, Safari, 152 보다 낮은 Chromium 에서는 스크립트가 WebRTC 로 밖에 연결할 수 있다. 페이지 내용, 읽는 사람이 입력한 글, IP 주소가 그 길로 나갈 수 있어서 「움직이기」 옆에도 그렇게 적혀 있다. 그래서 이 형식에는 다음을 넣지 않는다.

- 비공개이거나 민감한 내용. 그런 내용을 입력하게 하는 칸도 두지 않는다.
- 어디서 왔는지, 무엇을 하는지 확인하지 않은 스크립트와 라이브러리.

## 잘 되는 모양

- **결론과 숫자는 HTML 에 있다.** 처음 값으로 그린 그림과 글을 HTML 에 두고, 스크립트는 그것을 고치기만 한다. 아래 예시가 이 모양이다.
- `<canvas>` 처럼 스크립트가 그려야 하는 자리에는 `<noscript>` 를 붙여 같은 내용의 `<svg>` 나 `<table>` 을 넣는다. 누르기 전 화면과 내보낸 문서에 이것이 보인다. `<canvas hidden>` 으로 두었다가 스크립트에서 보이게 하면 빈 자리가 남지 않는다.
- 조작하는 칸은 `hidden` 으로 두었다가 스크립트가 보이게 한다. 누르기 전에는 움직여도 아무 일이 없기 때문이다.
- 이어지는 움직임은 `requestAnimationFrame` 이나 `setInterval` 로 나눠 그린다. 끝나지 않는 반복문은 그 탭을 멈추고, 브라우저에 따라 대시보드도 함께 멈춘다.
- `matchMedia('(prefers-reduced-motion: reduce)')` 가 참이면 저절로 움직이는 것을 멈춰 두고, 누를 때만 바꾼다.

## 라이브러리 넣기

라이브러리는 파일 안에 들어 있어야 한다. 모델이 글로 옮겨 쓰지 않고 파일로 합친다. 한 장은 32MiB 까지다.

1. 샌드박스에서 만든 곳이 직접 배포하는 브라우저용 파일 하나로 된 판을 받는다(Chart.js 의 `dist/chart.umd.js` 등). 모듈로만 나오는 라이브러리(three.js 등)는 쓰는 부분만 `import` 한 파일을 `esbuild entry.js --bundle --minify --format=iife` 로 묶는다. `esbuild` 는 npm 의 `@esbuild/linux-arm64`(또는 `linux-x64`) 묶음에 든 실행 파일 하나라 Node.js 없이 돈다.
2. 페이지의 자리에 끼워 넣는다. 라이브러리 안의 `</script` 는 `<\/script` 로 바꾼다.

   ```python
   from pathlib import Path
   library = Path("chart.umd.js").read_text().replace("</script", "<\\/script")
   Path("page.html").write_text(Path("source.html").read_text().replace("/*LIBRARY*/", library))
   ```

3. `keeper_artifact_transfer` 의 `export` 에 `page.html` 을 주고, 답에 있는 값을 `keeper_artifact_publish` 의 `artifact` 로 준다.

## 예시

슬라이더로 창구 수를 바꾸면 줄이 다시 그려진다. 누르기 전에는 창구 둘일 때의 그림과 결론이 보인다. 구조만 가져가고, 내용과 모양은 다룰 대상에서 정한다.

```html
<!DOCTYPE html>
<html lang="ko" data-masc-foundation="on">
<head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>창구를 하나 늘리면 줄이 얼마나 줄까</title>
<style>
svg{width:100%;height:auto}
rect{fill:var(--brass-1)}
text{fill:var(--fg-2);font-size:15px;text-anchor:middle}
label{display:flex;gap:12px;align-items:center}
label[hidden]{display:none}
input{flex:1;max-width:280px}
@media (max-width:640px){text{font-size:24px}}
</style>
</head>
<body>
<main class="masc-doc">
<h1>창구를 하나 늘리면 줄이 얼마나 줄까</h1>
<p>창구가 둘이면 오후 세 시에 68명까지 늘어선다. 셋이면 가장 긴 줄이 10명이다.</p>
<label id="control" hidden>창구 <input id="desks" type="range" min="1" max="5" value="2"> <output id="count">2개</output></label>
<p id="result">창구 2개: 가장 긴 줄 68명</p>
<svg viewBox="0 0 640 230" role="img" aria-label="시간마다 기다리는 사람 수">
<g id="bars">
<rect x="12" y="200" width="56" height="0"/><rect x="92" y="185" width="56" height="15"/><rect x="172" y="135" width="56" height="65"/><rect x="252" y="100" width="56" height="100"/><rect x="332" y="95" width="56" height="105"/><rect x="412" y="55" width="56" height="145"/><rect x="492" y="30" width="56" height="170"/><rect x="572" y="50" width="56" height="150"/>
</g>
<text x="40" y="222">9시</text><text x="120" y="222">10시</text><text x="200" y="222">11시</text><text x="280" y="222">12시</text><text x="360" y="222">13시</text><text x="440" y="222">14시</text><text x="520" y="222">15시</text><text x="600" y="222">16시</text>
</svg>
<p>한 창구가 한 시간에 12명을 맞는다고 보고 계산했다.</p>
</main>
<script>
const arrivals = [12, 30, 44, 38, 26, 40, 34, 16]
const PER_DESK = 12, FLOOR = 200, TALLEST = 190
const desks = document.querySelector('#desks')
const bars = document.querySelectorAll('#bars rect')
function draw() {
  let waiting = 0
  const line = arrivals.map(come => waiting = Math.max(0, waiting + come - desks.value * PER_DESK))
  const scale = Math.min(2.5, TALLEST / Math.max(...line, 1))
  line.forEach((people, hour) => {
    bars[hour].setAttribute('height', people * scale)
    bars[hour].setAttribute('y', FLOOR - people * scale)
  })
  document.querySelector('#count').textContent = `${desks.value}개`
  document.querySelector('#result').textContent = `창구 ${desks.value}개: 가장 긴 줄 ${Math.max(...line)}명`
}
desks.addEventListener('input', draw)
document.querySelector('#control').hidden = false
draw()
</script>
</body>
</html>
```
