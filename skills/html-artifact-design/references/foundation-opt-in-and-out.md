# 파운데이션을 켜고 끄기, 원본만 쓰이는 곳 대비

대시보드와 공유 링크가 주입하는 스타일시트는 맨 앞에서 `@layer masc-fallback, masc-foundation;` 순서를 선언한다.
우선순위는 **`@layer masc-fallback` < `@layer masc-foundation` < 레이어 없는 일반 `<style>`** 순서로 높아진다.

- **원본 HTML fallback**: 「본문 복사」로 원본을 다른 곳에 붙일 때를 위해 `:root` 기본값을 넣으려면 반드시 `@layer masc-fallback` 안에 넣는다. 레이어 없이 `:root { --bg-0: ... }`를 쓰면 CSS Cascade Layers 규칙상 대시보드의 라이트·세피아·프리셋 테마를 덮어써 버린다.
- **명시적 옵트인·옵트아웃**: 자체 색을 일부 쓰면서도 실시간 MASC 다크/라이트·프리셋 추적을 명시적으로 켜려면 `<html lang="ko" data-masc-foundation="on">`을 선언하고, 파운데이션 일부만 바꾸려면 일반(unlayered) `<style>` 규칙을 쓴다(옵트인 없이 자체 색상만 지정한 문서는 색상 보존 모드로 렌더링되어 라이트 차트 카드 fallback 토큰만 받는다). 파운데이션 주입 자체를 끄려면 루트에 `<html lang="ko" data-masc-foundation="off">`를 선언한다(원본 HTML을 수정 없이 그대로 반환하므로 파운데이션 CSS 주입과 `data-masc-chart` 자동 SVG 합성이 **모두** 비활성화된다).

```html
<style>
  @layer masc-fallback {
    :root {
      --bg-0: #151922; --bg-1: #1c222e; --bg-2: #242b3a;
      --fg-1: #eef2f7; --fg-2: #c5cedb; --fg-3: #95a2b8;
      --line-1: #313a4b; --brass-1: #d4a14a; --ok: #45b87a; --err: #e06458;
    }
  }
</style>
```
