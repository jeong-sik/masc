# SVG 텍스트 가독성 규칙 (다크/라이트 공용)

- 문서 루트에는 `<html lang="ko" data-masc-foundation="on">`을 선언해 다크/라이트 OKLCH 토큰 브리지를 활성화한다.
- `<svg>`에 `fill`을 지정하지 않은 채 `<text>`의 `fill`도 생략하지 않는다. 모든 `<text>`/`<tspan>`에 `fill="var(--fg-1)"`(보조 라벨은 `fill="var(--fg-2)"` 또는 `fill="var(--fg-3)"`)를 명시한다.
- 루트 `<svg fill="none">`을 두어 내부 `<text>`가 투명하게 사라지게 하지 않는다. 윤곽선만 필요한 도형에는 각 `<circle>`/`<path>`/`<rect>`에 `fill="none"`을 준다.
- 다크·투명 표면 위에 `#000`/`#111`/`#222`/`#333`/`black` 같은 어두운 고정 색을 쓰지 않는다. 밝은 배경판 `<rect fill="#ffffff">` 위가 아닌 한 항상 `currentColor` 또는 `var(--fg-*)`를 사용한다.
