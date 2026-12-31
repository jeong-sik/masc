# MASC Design System Specification

**Status**: canonical (Single OKLCH SSOT)
**Scope**: `dashboard/` (React + Tailwind v4) & cross-surface TUI parity (`lib/masc_tui/core/{theme,say,glyph}.ml*`)
**Audience**: agents, contributors, reviewers adding tokens, primitives, or UI copy

---

## 1. Why this exists

이 spec은 MASC Dashboard(`dashboard/`)의 단일 OKLCH 토큰 체계, 컴포넌트·접근성 계약, Pattern Atlas 프리미티브, 그리고 TUI(`Say.t` / `Theme.t`)와의 교차 표면 정합 규칙을 정의한다.

| Surface | 경로 | 스타일 시스템 | Active 테마 |
|---------|------|----------------|------|
| `dashboard/` | `/dashboard/*` | React + Tailwind v4 (`src/styles/tokens.generated.css`)와 화면별 CSS | `dark` (기본), `light`, 고대비, 색상과 그림 프리셋(§4) |
| `lib/masc_tui/` | OCaml 5.5 + Eio TUI | `Theme.t` (Oklab 대비 보정 ≥ 4.5:1) + `Typography` 4-tier + `Say.t` | 14개 프리셋 (`config/themes/*.toml`) |

디자인 시스템 토큰 정의는 `dashboard/design-system/tokens/source.ts` SSOT에서 codegen(`pnpm --dir dashboard tokens:build`)으로 2개 artifact를 emit한다 (§6.1). 대시보드는 생성된 토큰과 사용자 설정 스타일을 `src/main.ts`에서 읽는다. [CSS 구조](../CSS-ARCHITECTURE.md)를 참고한다.

**Governance Rule**: 이 spec이 변경되기 전에 새 token, 새 테마, 또는 새 공용 컴포넌트 계약을 코드에 도입해서는 안 된다.

---

## 2. Token taxonomy (3 tier)

| Tier | 이름 패턴 | 역할 | 변경 빈도 | 예시 |
|------|-----------|------|-----------|------|
| **Raw** | `--bg-0`, `--cta-bg`, `--focus`, `--brass-1`, `--ok` | 원시 OKLCH 색·치수·모션 값. 테마별 다른 값을 가질 수 있는 가장 낮은 layer. | 테마 추가/조정 시 | `--bg-0: oklch(0.180 0.020 253);` |
| **Semantic** | `--ok-soft`, `--brass-border`, `--color-bg-page`, `--enter-duration` | 의도를 표현하는 alias 또는 `color-mix(...)` 파생 토큰. 테마 override 시 의미는 유지하고 raw만 바뀐다. | spec 갱신 시 | `--color-bg-page: var(--bg-0);` |
| **Role** | `--button-primary-bg`, `--input-border-focus`, `--mobile-touch-target-min`, `--focus-ring` | 컴포넌트 contract을 표현하는 역할 토큰. | 컴포넌트 패턴 추가 시 | `--mobile-touch-target-min: 44px;` |

**Tier 간 참조 방향**: Role → Semantic → Raw. 원시 색상은 `oklch(...)`로 표현한다. 파생 색상은 OKLCH 또는 같은 색 공간의 직교 좌표인 OKLab에서 혼합한다. 선택 색상은 OKLab을 사용해 따뜻한 배경 위에서도 강조색의 색조를 유지한다. **Raw hex 리터럴은 0건**을 유지한다.

---

## 3. Canonical vocabulary ("Tempered Slate + Surgical Hearth")

### 3.1 Surface stack (background)

| Canonical (Role) | Raw | Dark default (OKLCH) | Light (`Warm Archival Paper`) | 의미 |
|------------------|-----|----------------------|-------------------------------|------|
| `--color-bg-page` | `--bg-0` | `oklch(0.180 0.020 253)` | `oklch(0.968 0.007 75)` | 페이지 캔버스 |
| `--color-bg-surface` | `--bg-1` | `oklch(0.220 0.024 253)` | `oklch(0.992 0.003 75)` | topbar / nav rail / 기본 카드 |
| `--color-bg-panel-alt` | `--bg-2` | `oklch(0.255 0.029 253)` | `oklch(0.948 0.009 75)` | 패널 표면 / 툴바 |
| `--color-bg-elevated` | `--bg-3` | `oklch(0.290 0.033 253)` | `oklch(0.920 0.011 75)` | 떠있는 카드 / 팝오버 |
| `--color-bg-hover` | `--bg-4` | `oklch(0.328 0.035 253)` | `oklch(0.884 0.014 75)` | hover / 누른 컨트롤 |

큰 카드와 분할 패널에는 `--radius-xl` (`14px`)을 사용한다.

### 3.2 Text (4-step ink, APCA Lc >= 75 primary / >= 60 secondary)

| Canonical (Role) | Raw | 의미 |
|------------------|-----|------|
| `--color-fg-primary` | `--fg-1` | 기본 본문 텍스트 (Dark `Lc >= 85`) |
| `--color-fg-secondary` | `--fg-2` | 보조 본문 / 설명 (`Lc >= 60`) |
| `--color-fg-muted` | `--fg-3` | 라벨, 캡션, 메타데이터, 빈 상태 문구 |
| `--color-fg-disabled` | `--fg-4` | 비활성 컨트롤, 구분자 (읽어야 하는 안내 문구에는 `--fg-3` 사용) |

### 3.3 Border

| Canonical (Role) | Raw | 의미 |
|------------------|-----|------|
| `--color-border-subtle` / `--color-border-default` | `--line-1` | 기본 1px hairline 경계 |
| `--color-border-strong` | `--line-2` | 강조 경계 (팝오버, 입력창, 활성 탭) |
| `--color-border-divider` | `--line-3` | 영역 구분 divider |

### 3.4 Primary CTA vs Domain Accent (Strict separation)

| 역할 | Canonical / Raw | 의미 |
|------|-----------------|------|
| **Primary CTA** | `--button-primary-bg` (`--cta-bg`), `--button-primary-fg` (`--cta-fg`), `--button-primary-bg-hover` (`--cta-bg-hover`) | 주요 실행 버튼. 다크에서는 밝은 슬레이트, 라이트에서는 짙은 잉크 색을 사용한다. |
| **Candle Brass (the ONE domain accent)** | `--color-accent-fg` / `--color-fg-accent` (`--brass-1`), `--brass-2`, `--color-accent-fg-dim` (`--brass-3`), `--color-accent-soft` (`--brass-soft`), `--color-brass-border` (`--brass-border`) | Candle economy, live Hearth, active run / modified stage 표시 전용. |
| **Focus Ring** | `--color-focus-ring` (`--focus`), `--focus-ring`, `--focus-ring-err` | 키보드 포커스 표시. 기본은 Steel-Ice(245°)이며 강조색 설정을 따른다. |
| **Selection** | `--selection-bg`, `--selection-bg-inactive`, `--selection-border` | 탐색 탭, 선택 행, 토글에 쓰는 강조색 배경과 경계. 텍스트는 기본 잉크를 사용한다. |

### 3.5 Status (data, not chrome — 5 disjoint hues + idle)

| Canonical (Role) | Raw | Hue | 의미 |
|------------------|-----|-----|------|
| `--color-status-ok` | `--ok`, `--ok-fg`, `--ok-soft`, `--ok-border` | 152° | 정상, 완료, hot-reload |
| `--color-status-warn` | `--warn`, `--warn-fg`, `--warn-soft`, `--warn-border` | 95° | 경고, 주의, 재시작 필요 |
| `--color-status-err` | `--err`, `--err-fg`, `--err-soft`, `--err-border` | 24° | 실패, 오류, 차단, 치명적 |
| `--color-status-info` | `--info`, `--info-fg`, `--info-soft`, `--info-border` | 238° | 진행 중, 대기, 동기화 |
| `--color-status-stalled` | `--stalled`, `--stalled-fg`, `--stalled-soft`, `--stalled-border` | 310° | 정체, drift |
| `--color-status-idle` | `--idle`, `--idle-fg`, `--idle-soft`, `--idle-border` | neutral | 유휴, 기본값, 미보고 |
| `--color-status-added` / `-modified` / `-deleted` | `--ok` / `--warn` / `--err-fg` | — | Diff 상태 |

### 3.6 Attribution — 12-slot OKLCH Keeper spectrum

| Canonical | Raw | Hue stride 30° |
|-----------|-----|----------------|
| `--color-keeper-1` .. `--color-keeper-12` | `--k-1` .. `--k-12` (`-soft` 16%, `-border` 35%) | rose(0°), clay(30°), amber(60°), olive(90°), moss(120°), jade(150°), teal(180°), cyan(210°), sky(240°), iris(270°), violet(300°), mauve(330°) |

- **Mapping**: `kSlot(id)` (FNV-1a mod 12). 로스터가 늘어나도 색상이 재할당되지 않는다.
- **Color is not enough**: 색상만으로 Keeper를 구분하지 않는다. 항상 2글자 sigil(`kSigil(id)`)과 함께 `<KeeperBadge>`로 표시한다.
- **Status × Keeper non-collision**: Status는 고채도 pill, Keeper는 저채도(`C=0.105`) sigil-chip으로 분리한다.

### 3.7 Spacing, Control Heights & Motion

| 카테고리 | 토큰 | 값 | 규칙 |
|----------|------|----|------|
| **4px Spacing Scale** | `--sp-0` .. `--sp-6`, `--grid-unit` | `2px, 4px, 8px, 12px, 16px, 24px, 32px`, `8px` | 레이아웃 CSS에서 오프그리드 px 리터럴(`1,2,3,5,6,10px`) 금지 |
| **Control Heights** | `--ctrl-h-sm`, `--ctrl-h-md`, `--ctrl-h-lg` | `26px`, `32px`, `40px` | density 배율(`--density-scale`) 적용 시에도 최소 `26px` 이상 유지 |
| **Motion** | `--t-fast`, `--t-med`, `--t-slow`, `--enter-duration`, `--enter-easing`, `--ease`, `--ease-out`, `--ease-in`, `--ease-inout` | `120ms`, `200ms`, `320ms`, `var(--t-fast)`, `var(--ease-out)` | `prefers-reduced-motion: reduce` 및 `:root[data-reduce-motion="on"]` 시 즉시 해제 |
| **Scroll Shadows** | `--scroll-shadow` | Dark `oklch(0 0 0 / 0.36)`, Light `oklch(0.200 0.010 70 / 0.14)` | `.ap-scroll-shadow` / `.ap-scroll-shadow-x` 에지 오버플로 암시 |
| **Typography Tracking** | `--track-tight`, `--track-heading`, `--track-caps` | `-0.02em`, `-0.015em`, `0.06em` | 디스플레이·제목 광학 자간 및 대문자 모노 라벨·배지 자간 |

### 3.8 Focus

| Canonical (Role) | Backing Raw | 의미 |
|------------------|-------------|------|
| `--color-focus-ring` | `--focus` (Steel-Ice 245°) | `:focus-visible` outline color |
| `--focus-ring` | `0 0 0 1px var(--focus), 0 0 0 3px color-mix(in oklch, var(--focus) 28%, transparent)` | 입력·선택 컨트롤 이중 링 focus box-shadow |
| `--focus-ring-err` | `0 0 0 1px var(--err-fg), 0 0 0 3px color-mix(in oklch, var(--err-fg) 30%, transparent)` | `[aria-invalid="true"]` 유효성 오류 이중 링 포커스 링 |

### 3.9 Mobile operator touch target

| Canonical (Role) | Value | Density | Runtime Scope | 의미 |
|------------------|-------|---------|---------------|------|
| `--mobile-touch-target-min` | `44px` | invariant | `:root[data-mobile="true"] body` | 모바일 운영자 컨트롤의 최소 포인터 hit area |

- `--mobile-touch-target-min`은 일반 밀도(`--density-scale`)와 분리한다. compact 밀도에서도 물리적 터치 영역이 `44px` 미만으로 줄어들지 않는다.
- 모바일 스코프의 단일 런타임 SSOT는 `isMobileViewport`이다. 앱이 그 값을 `<html>`과 `.ap-shell`에 `data-mobile`로 표시한다. 앱은 창 폭이 768px 보다 좁거나, 화면(`screen`)의 짧은 변이 500px 이하일 때(옆으로 눕힌 휴대폰) 휴대폰 화면을 고른다(`isMobileViewport`). 화면 크기를 0 으로 주는 환경(jsdom 등)에서는 폭만 본다. 눕힌 휴대폰(휴대폰 화면이고 창 폭이 화면의 짧은 변보다 넓음, `isPhoneOnItsSide`)은 하위 탭을 위 막대 가운데에 둔다. 화면의 짧은 변은 키보드가 바꾸지 못한다. 화면 크기를 모르면 창 높이가 500px 이하이고 폭이 더 넓은지 본다. 아래에 탭 줄을 둘 높이가 없어서다. 눕힌 휴대폰의 목록 칸은 머리와 목록이 한 스크롤로 움직인다(`VirtualList` 의 `scrollParent`). 칸 안의 목록이 따로 스크롤하지 않는다. 한 Keeper 안에서는 위 막대가 숨으므로 탭이 제자리에 있다. 페이지를 크게 확대해 화면의 짧은 변이 500 CSS px 이하가 되면 데스크톱도 휴대폰 화면이 된다. 휴대폰 CSS 규칙은 폭 media query 대신 `:where(:root[data-mobile="true"])` 안에 둔다(`pnpm check:phone-media`). `:has(.ap-shell[data-mobile="true"])`로 셸을 찾는 규칙은 화면이 조금만 바뀌어도 페이지 전체의 스타일을 다시 계산하게 하므로 쓰지 않는다. 바닥 규칙은 `:root[data-mobile="true"] body`에서 시작해 `document.body`로 portal 한 대화상자까지 닿는다(16px 입력 글자 규칙과 같다). 버튼(`.btn-*`), 입력/선택(`.ap-input`, `.ap-select`), 세그먼트/탭(`.ap-seg-btn`, `.ap-viewbtn`, `.md-switch-btn`), 메뉴 항목(`.pm-item`, `.ap-disclosure-trigger`, `.set-nav-btn`), 상태/칩 액션(`.ap-top-btn`, `.ap-toast-close`, `.att-chip-remove`) 모두 이 스코프에서 `min-height: var(--mobile-touch-target-min)`과 `touch-action: manipulation`을 적용한다.
- 모달 대화상자(`[role="dialog"][aria-modal="true"]`) 안의 `button`·`select`는 클래스와 관계없이 44px이고, `aria-label`로만 이름 붙은 버튼(아이콘, ✕)은 폭도 44px이다.
- 작은 checkbox/radio는 클릭 가능한 `<label class="ap-touch-label">` 래퍼에 44px hit area를 부여한다.
- 본문/Markdown 흐름 내부의 inline 링크는 행 높이를 강제로 늘리지 않는다.
- 휴대폰(셸의 `data-mobile`)에서 `--fs-10`·`--fs-11`·`--fs-12`는 `max(11px, 기본값 × --ui-scale)`이다. Apple HIG Typography는 iOS 최소 글자 크기를 11pt로 둔다. UI 배율을 줄여도 작은 토큰이 큰 토큰보다 커지지 않는다. 토큰 없이 px·rem으로 적은 글자(그래프·patchbay 라벨 등)는 이 바닥 밖이다.

### 3.10 Cross-surface TUI `Theme.t` crosswalk

| Dashboard OKLCH Token | TUI `Theme.t` (`lib/masc_tui/core/theme.mli`) | 의미 |
|-----------------------|-----------------------------------------------|------|
| `--bg-0` / `--bg-1` / `--bg-2` / `--bg-4` | `surface_0` / `surface_1` / `surface_2` / `selection_bg` | 4단계 표면 고도 |
| `--line-1` / `--line-2` / `--focus` | `border_subtle` / `border_inactive` / `border_focused` | 3단계 구조 경계 및 포커스 |
| `--fg-1` (bold) / `--fg-1` / `--fg-2` / `--fg-3` | `Typography.anchor` (`text_bright` + bold) / `Typography.primary` (`text_primary`) / `Typography.structure` (`text_secondary`) / `Typography.whisper` (`text_muted` + italic) | 4단계 타이포그래피 위계 (SGR dim 금지) |
| `--ok` / `--info` / `--warn` / `--err` / `--brass-1` / `--idle` | `Status_ok` / `Status_active` / `Status_attention` / `Status_critical` / `Status_ai` / `Status_historical` | 6종 시맨틱 상태 (모든 표면 대비 ≥ 4.5:1) |

---

## 4. Theme matrix & Appearance ownership

### 4.1 Canonical themes (`tokens/source.ts`)

| Theme ID | Selector | Mode | 의도 |
|----------|----------|------|------|
| `dark` | `:root` (default) | dark | Tempered Slate + Surgical Hearth (기본 다크) |
| `light` | `[data-theme="light"]` | light | Warm Archival Paper (고대비 아카이벌 라이트) |
| `high-contrast-dark` | `:root[data-contrast="high"]` & `@media (prefers-contrast: more)` | dark | 정적 고대비 다크 (APCA Lc ≥ 90) |
| `high-contrast-light` | `[data-theme="light"][data-contrast="high"]` & `@media (prefers-contrast: more)` | light | 정적 고대비 라이트 (APCA Lc ≥ 90) |

### 4.2 User preference presets & accents (`user-prefs.css` / `userPrefs`)

- `system` 프리셋은 OS의 `prefers-color-scheme`을 따른다. OS 설정이 바뀌어도 저장된 프리셋은 `system`으로 유지되며, `data-theme-preset`에 실제 적용한 프리셋이 들어간다.
- 추가 테마 프리셋은 `midnight` (OLED), `ash` (Cool Slate), `paper-sepia` (Sepia Paper)다. 직접 고른 고대비와 `Auto`에서 감지한 시스템 고대비가 팔레트보다 우선한다.
- 강조색 프리셋: `brass` (기본), `steel`, `jade`, `rose`, `iris` — `:root[data-accent="..."]`.
- **Single Appearance Owner**: `src/lib/user-prefs.ts` (`localStorage` key `masc:user-prefs:v1`)가 테마·대비·강조색·언어(`ko`/`en`)·글꼴·배율·밀도·모션 감소 설정의 단일 소유자다 (`?theme=`, `?contrast=`, `?lang=` 쿼리 지원).
- 새 테마 추가 시 모든 필수 raw 카테고리(Surface, Text, Border, Accent, Status)를 빠짐없이 override해야 한다.

### 4.3 Lanes 모습

- 처음 열면 `목록`을 보인다. 머리줄의 그림 단추는 이 탭에서 마지막으로 고른 그림을 연다. 아직 고른 그림이 없으면 단추로 `유리`를 연다. 모든 모습이 같은 사실과 동작을 쓴다.
- 고른 모습은 `userPrefs.lanesLook`에 저장한다. 모르는 값이나 초기화한 설정에는 `DEFAULT_USER_PREFS.lanesLook`을 적용한다. 휴대폰과 작은 창에서는 저장한 선택을 바꾸지 않고 목록을 보인다. 작은 창의 기준은 `looks/look-size.ts`에 있다.
- 그림은 호스트가 주는 `FlowScene`을 그린다. 선택은 `point`와 `open`으로 알리고 편집 기능을 받은 화면에서만 연결과 스위치를 조작한다. Lanes의 주소 해석, 권한 확인과 저장은 `workspaces/lanes/looks`에서 맡는다. 그림끼리 서로 가져오지 않고 공통 도구는 `flow-views/kit`에 둔다.
- 연결 편집(`edits`)과 질문의 답변 폼(`opensAnswerForm`)은 독립적이다. 각 동작은 호스트가 제공하고 서버가 허용한 경우에만 표시한다. 쓰기 권한이 사라지면 열린 그림과 카드에서 편집을 중단한다. 읽기 전용 화면에서도 사람과 질문, 흐름을 열 수 있다.
- 모습 하나는 `src/flow-views/<id>/` 안의 코드로, 자기 shadow root 안에만 그린다. 이 폴더는 raw hex를 쓸 수 있고 §6.2의 간격 눈금을 따르지 않아도 되며, 자기 글꼴을 쓸 수 있다. `<id>/<id>.css`는 그림 안에서만 적용한다.
- 카드, 질문, 되돌리기는 Lanes가 한 번만 만들고 모든 모습에 같이 쓴다. 기본 세 색(바탕, 글자, 강조)은 `src/flow-views/catalogue.ts`에 있다. 흐름 카드의 색은 그림과 같은 팔레트에서 읽는다.
- 그림 선택기와 흐름 카드는 같은 `LookEntry.order`에서 연결을 보는 기준을 가져온다. 카드를 열 때 보낸 곳별로 묶고, 같은 값은 받은 순서를 유지한다. 수치가 바뀌어도 열린 카드에서 버튼을 옮기지 않는다.
- 카드의 모양은 `workspaces/lanes/looks/cards/`에서 관리한다. 각 스타일시트는 실제로 열린 그림의 프레임 안에서만 적용하고 화면의 공통 디자인 규칙을 따른다. 그림에는 카드의 구조나 스타일을 넣지 않는다.
- 나머지 규칙은 그대로 따른다. 글자는 11px 이상이다. 모션을 줄인 사람에게는 멈춘 그림을 보이고, 전달이 지나가는 표시는 만들지 않는다. 자리가 모자라 접힌 질문도 하나씩 가리키고 열 수 있다. 누르는 것은 키보드로도 닿는다.

### 4.4 대시보드 그림 테마

상단의 테마 선택기와 계정 화면, 명령 팔레트에서 같은 `userPrefs.theme`을 바꾼다.
처음에는 `dark`다. 전체 테마를 바꿔도 `lanesLook`은 그대로다.
대시보드 테마와 Lanes 장면은 서로 독립적으로 추가하고 뺀다.
테마는 공통 UI와 색상, 질감, 글꼴만 정의한다.
플러그인은 [공통 스타일](../CSS-ARCHITECTURE.md#styling-a-plug-in)을 골라 쓴다.
테마에 기능 이름이나 경로, 플러그인 전용 선택자를 넣지 않는다.

| ID | 이름 | 바탕 | 그림 |
|---|---|---|---|
| `glass` | 유리 | 어두움 | 색유리, 장미창, 빛줄기 |
| `cult` | 촛불 | 어두움 | 아치, 촛대, 불꽃 |
| `btop` | 터미널 | 어두움 | 인광, 문자 격자, 주사선 |
| `machine` | 기계 | 밝음 | 케이블, 금속, 스위치 |
| `ink` | 먹 | 밝음 | 산수, 한지, 낙관 |
| `news` | 촛불일보 | 밝음 | 활판, 신문, 비둘기 |
| `metro` | 노선도 | 밝음 | 안내판, 역, 환승 노선 |
| `stitch` | 조각보 | 어두움 | 비단, 나비 수틀, 복주머니 |
| `najeon` | 자개 | 어두움 | 옻칠, 학, 꽃넝쿨 |
| `city` | 촛불시티 | 어두움 | 야경, 항구, 현수교 |
| `samguk` | 촛불지 | 어두움 | 픽셀 지도, 성문, 횃불 |
| `lodge` | 심야극장 | 어두움 | 붉은 막, 안개 낀 침엽수림, 라디오 |
| `quiet` | 여백 | 밝음 | 종이 위에 겹친 낮은 산과 아침 해 |
| `dusk` | 잔광 | 어두움 | 초승달과 잔잔한 수면에 남은 노을 |
| `cloud` | 클라우드 | 밝음 | 맑은 흰 바탕, 하늘빛 겹 시트와 네 빛깔 도형 |
| `carbon` | 카본 | 어두움 | 짙은 흑연 바탕, 하늘빛 겹 시트와 네 빛깔 도형 |

- `data-theme-preset`은 고른 프리셋이다. 그림을 입힐 때만 문서 루트에 `data-dashboard-look`을 붙인다.
  직접 고른 고대비, 시스템을 따를 때의 고대비, 강제 색에서는 떼고 명암을 유지한다.
- `src/styles/looks/`에서 기존 표면·글자·경계·상태 토큰을 바꾼다.
  기본 강조색일 때는 각 그림의 강조색을 쓴다. 따로 고른 강조색은 유지한다.
- 한 화면을 테마의 재질로 꾸미는 스타일은 그 화면의 폴더에 둔다. 커넥터 피드는 `workspaces/keepers/connector-feed-looks/`에 있다.
- 머리글의 글꼴과 배경 그림은 테마 내부에서만 정한다. 본문과 코드는 사용자 설정을 따른다.
  장식은 클릭이나 읽기 순서에 들어가지 않는다. 움직임을 줄이면 정지 화면을 쓴다.
  그림과 애니메이션을 뺀 상태에서도 상태와 선택을 알 수 있어야 한다.

#### Keeper 대화의 그림

- 그림 이름과 ID는 `src/lib/picture-names.ts`에 둔다. 워크플로와 대시보드는 각자 지원하는 ID를 고른다.
  대시보드의 그림 선택기·계정·명령 팔레트는 `src/lib/appearance-names.ts`의 등록 정보로 목록을 만든다.
  Keeper 대화에서 그리기 모듈이나 워크플로를 불러오지 않는다.
- 대화 주소에 유효한 `chatPicture`가 있으면 그 그림을 쓰고, 없으면 전체 테마를 따른다.
  워크플로 카드는 지금 보이는 그림의 ID를 건넨다. 고대비에서는 그림만 숨긴다.
- 그림마다 어디로 이동할지는 Keeper 대화의 `chat-landmarks.ts`에서 정의한다. 이미 표시한 기록과
  명시적인 상태, 접근 권한만 사용한다. 사용자가 누를 때만 이동한다. 대화 필터, 저장한 테마, 초안은 유지한다.
- 대화 그림 선택기는 채팅창의 배경과 말풍선을 축소해 보여 준다. 책갈피는 그 대화의 바로가기와
  같은 판정으로 붙인다. 기록이 바뀌어도 그림 순서와 키보드 초점은 유지한다.
- 전체 테마와 대화 그림의 선택기는 같은 대화상자와 방향키 탐색을 쓴다. 선택한 항목에서 시작하고
  화살표로 둘러볼 때는 적용하지 않는다. 닫으면 선택기를 연 단추로 초점이 돌아간다.
- 그림 선택기는 글자 크기에 맞춰 열 수를 조절한다. 두 칸에 이름을 읽을 공간이 부족하면
  한 행에 그림 하나를 놓고 이름 옆에 미리보기를 둔다. 확대해도 글자 크기를 줄이지 않는다.
- 최신 대화로 돌아가는 단추는 본문을 가리지 않게 입력 도구 사이에 둔다. 휴대폰에서는 단추가
  나타나도 첨부와 보내기 위치가 유지된다. 입력할 공간이 좁아지면 도구 줄이 통째로 아래로 내려간다.

### 4.5 직접 가져온 팔레트

- [팔레트 v1](../docs/themes.md#팔레트-제작-규격-v1)은 이름, ID, 바탕과 다섯 색만 담는다.
  제작, 가져오기와 저장본 읽기는 [같은 검사](../src/lib/palette-format.ts)를 거친다.
  제작 규격은 여기서 쓰는 필드, 바탕 목록, 형식과 예제에서 만든다. 중복 키를 허용하지 않는다.
  미리보기는 영역 안에만 색 변수를 둔다. 파일을 내려받아도 현재 선택은 바뀌지 않는다.
  위 표의 그림이나 `dark`, `light` 중에서 바탕을 고른다.
  플러그인, 경로, CSS, 스크립트, 외부 이미지를 등록할 수 없다.
- 브라우저에 파일마다 `masc:palette:v1:<id>`로 저장한다.
  화면 설정에는 선택한 값 `palette:<id>`만 기록한다.
  다른 탭의 변경은 목록과 선택에 반영한다. 읽지 못한 파일은 남겨 둔다.
  `data-theme-preset`에 바탕을, `data-local-palette`에 팔레트 ID를 적는다.
  `--palette-background`, `--palette-panel`, `--palette-text`, `--palette-accent`, `--palette-action`은
  기존 색상 토큰에만 연결한다. 화면과 플러그인은 기존 토큰을 계속 읽는다.
- 바탕과 패널 양쪽에서 본문 대비는 7 이상, 강조색과 동작 색 대비는 4.5 이상이어야 한다.
  명암의 방향은 바탕을 따른다. 별도로 선택한 강조색이 우선한다.
  고대비나 강제 색을 쓰면 그림과 함께 팔레트를 잠시 숨긴다.
- 설정 초기화는 팔레트를 보존한다. 선택한 팔레트를 지우면 바탕으로 돌아간다.
  같은 ID가 있는 파일과 알 수 없는 항목을 넣은 파일은 기존 설정을 바꾸지 않는다.
- 브라우저 상단의 색은 `--bg-0`을 따른다. 앱이 시작하기 전에는 기본 배경색을 쓴다.
  HTML 문서는 `data-masc-foundation="on"` 또는 `"theme"`과 함께 `data-masc-surfaces`를
  선언할 때만 버튼과 카드에 대시보드 색과 질감을 입힌다.
  미리보기에는 배경 그림이나 외부 주소를 넘기지 않는다.

---

## 5. ARIA & UI Pattern Atlas catalog

### 5.1–5.6 Core ARIA contracts

| 패턴 | 필수 attr | 키보드 규약 |
|------|-----------|-------------|
| **region** | `role="region"` + `aria-label` / `aria-labelledby` | 일반 탐색 |
| **list / listitem** | 부모 `role="list"` + `aria-label`, 자식 `role="listitem"` | 일반 탐색 |
| **tablist / tab** | 부모 `role="tablist"` + `aria-label`, 자식 `role="tab"` + `aria-selected` + `aria-controls` | `ArrowLeft/Right`, `Home/End`, `Enter/Space` |
| **radiogroup / radio** | 부모 `role="radiogroup"` + `aria-label`, 자식 `role="radio"` + `aria-checked` | `ArrowLeft/Right` 또는 `ArrowUp/Down`, `Home/End` |
| **log** | `role="log"` + `aria-live="polite"` + `aria-label` | 자동 announce |
| **dialog** | `role="dialog"` + `aria-modal="true"` + `aria-labelledby` | `Escape` 닫기, `useFocusScope` focus trap + 복원 |

화면 전환이나 조회를 일으키는 탭은 `useManualTabs`로 묶는다.
Tab으로 들어오면 선택된 탭에 포커스가 간다. 좌우 방향키는 양 끝을 순환하고
Home과 End는 처음과 끝으로 이동한다. Enter 또는 Space를 누를 때 선택을 바꾼다.
다음 Tab은 탭 묶음을 벗어난다. 같은 영역의 보기나 정렬을 바꾸는 도구 모음은
`useToggleToolbar`와 `aria-pressed`를 쓴다. 한글 조합과 보조 키 입력은 가로채지 않는다.

### 5.7 보조 attribute 규약

- `aria-pressed`: 토글 버튼 전용 (`aria-checked`와 혼용 금지).
- `aria-checked`: checkbox / radio / switch 전용.
- `aria-selected`: tab / listbox option 전용.
- `aria-current`: 현재 페이지/카테고리 위치.
- `aria-invalid="true"` + `aria-describedby`: 인라인 유효성 오류 연결.
- `aria-hidden="true"`: 장식 아이콘/구분자 전용.

### 5.8 Pattern Atlas primitives (`ui-pattern-atlas.pages.dev`)

| Pattern | Dashboard 구현 | TUI 대응 | 계약 |
|---------|----------------|----------|------|
| `scroll-shadows` | `.ap-scroll-shadow`, `.ap-scroll-shadow-x` (`primitives.css`) | `Table.draw_virtual` / `Form.draw` 상·하단 `▲ +N` / `▼ +N` 표시 | 추가 레이아웃 높이 없이 오버플로 방향 시각화 |
| `segmented-control` | `<SegmentedControl>` (`components/primitives/segmented-control.ts`, `.ap-seg`) | `Form.draw` 2–3개 짧은 enum 인라인 세그먼트 | `role="radiogroup"` + roving tabindex, 44px 모바일 터치 타깃 |
| `inline-validation` | `.ap-field-error`, `.ap-field-hint`, `[aria-invalid="true"]` + `--focus-ring-err` | `Form.validate_field` 실시간 행 오류 + 헤더 오류 카운트(`✕ N`) | 제출 전 실시간 인라인 피드백, 스크린리더 `role="alert"` |
| `empty-state` / `error-state` | `<EmptyState>`, `<LoadingState>`, `<ErrorState>`, `<ErrorRecoverable>`, `<ErrorFatal>` (`common/feedback-state.ts`) | `Ops_common.draw_observed_empty`, `Table` `?empty_label` | OKLCH 시맨틱 토큰 + 복구 액션 슬롯 |
| `slash-command-menu` | `<SlashCommandMenu>` (`components/primitives/slash-command-menu.ts`, `.ap-slash-menu`) | `Composer.draw_popup` (`/`·`@` 팝업) | 설정 검색창은 `aria-activedescendant`로 현재 명령을 알린다. ↑·↓ 이동, Enter 실행, Esc 닫기, Tab·Shift+Tab은 실행 없이 이동 |
| `reduced-motion` | `@media (prefers-reduced-motion: reduce)` + `:root[data-reduce-motion="on"]` | `tui.reduce_motion` | 모든 전환·애니메이션 즉시 비활성화 |

---

## 6. Governance

### 6.1 새 token 추가 절차

1. 본 `SPEC.md`에 token 항목과 용도를 먼저 문서화한다.
2. `dashboard/design-system/tokens/source.ts`의 `raw` / `semantic` / `themes`에 OKLCH 값 또는 `var()` / `color-mix(...)` 식으로 정의한다.
3. `pnpm --dir dashboard tokens:build`를 실행해 2개 artifact를 생성한다:
   - `dashboard/src/styles/tokens.generated.css` (`:root` + theme override + Tailwind v4 `@theme inline`)
   - `dashboard/design-system/tokens/build/tokens.json` (DTCG 2025.10)
4. `pnpm --dir dashboard exec vitest run design-system/tokens/source.test.ts`로 토큰 이름이 겹치지 않는지 확인한다.

### 6.2 Hardcoded color / off-grid spacing 금지

`dashboard/src/styles/*.css`와 `tokens/source.ts`에서 raw hex(`#...`)와 오프그리드 spacing px 리터럴(`1,2,3,5,6,10px`)을 금지한다. Lanes 모습 폴더는 §4.3을 따른다.

---

## 7. Cross-surface Copy & Language Glossary (`Say.t` ↔ `dashboard/src/lib/copy.ts`)

TUI(`lib/masc_tui/core/say.ml`)와 Dashboard(`dashboard/src/lib/copy.ts`)는 같은 언어 집합(`ko | en`)을 쓴다. 낱말은 화면마다 따로 적으며, 아래 표는 대시보드 쪽이다. 파서는 알 수 없는 언어 코드에 `None`/`null`을 반환한다(`strict_parse_no_default`).

### 7.1 Settings

설정 화면의 이름, 순서와 묶음은 `dashboard/src/workspaces/settings/settings-catalog.ts`의 `SETTINGS_PAGES`에만 적는다.

#### 7.1.1 Dashboard Navigation Hierarchy (`L0` → Grouped `L1` → `L2` `<SegmentedControl>`)

대시보드 탐색은 3단계 위계(L0 트렁크 → 그룹 L1 탭 → L2 `<SegmentedControl>`)로 묶이며, 화면 언어(`ko` | `en`) 변경 시 `currentUiLang()` 신호로 즉시 반영된다. 도메인 고유명사(`Keeper`, `Task`, `Goal`, `Board`, `Wiki`, `Patchbay`, `Add-on`, `Candle`, `Lane`, `Pulse`, `Slack`)는 영문 표기를 유지한다(§7.4). 아래 표는 대시보드 탐색 크롬(`NAV_TRUNK_COPY`·`NAV_SUBTAB_COPY`)의 표기를 정의한다. 한국어 모바일 하단 탭(`NAV_TRUNK_SHORT_COPY`)은 데스크톱과 같은 표기를 유지한다.

**L0 트렁크 / 푸터**

| ID | Korean (`ko`) | English (`en`) | 단축키 |
|----|---------------|----------------|--------|
| `lanes` | Lanes | Lanes | `1` |
| `work` | 작업 | Work | `2` |
| `keepers` | Keepers | Keepers | `3` |
| `knowledge` | 지식 | Knowledge | `4` |
| `observability` | 관측 | Observability | `5` |
| `models` | 모델 | Models | `6` |
| `settings` | 설정 | Settings | `,` |
| `account` | 내 계정 · 구성원 | Account & Members | — |

**그룹 L1 탭 및 L2 세그먼트**

화면 제목(`h1`)과 브라우저 탭 제목은 그 화면을 여는 메뉴 이름과 같다. 화면은 이름을 따로 적지 않고 `lib/copy.ts`의 메뉴 이름을 읽는다. 명령 팔레트와, 다른 화면으로 보내는 글도 같은 이름을 읽는다(`routes/screen-name.ts`의 `screenName`, `menuPath`). Keeper 화면의 제목은 그 Keeper의 이름이다. `src/routes/screen-title.test.ts`가 화면마다 비교한다.

`지식`, `관측`, `모델`의 탭 줄은 톱니와 설정 화면의 이름으로 끝난다. 그 메뉴가 보여 주는 것을 정하는 화면을 연다: `지식` → `Keeper 기억 · 스킬 · Wiki`, `관측` → `기록 남기기 · 지표 보내기`, `모델` → `파일 · 이미지 · 음성의 한도`. 이름은 읽는 곳이 아니라 정하는 곳으로 읽혀야 한다. 휴대폰에서는 톱니만 보인다. 관리자에게만 있다(`shell/top-bar.ts`의 `SETTINGS_OF_MENU`). 화면 머리에 같은 링크를 또 두지 않는다.

| 영역 | L1 그룹 (`ko` / `en`) | L2 세그먼트 (`ko` / `en`) | 기본 권한 |
|------|------------------------|---------------------------|-----------|
| `Lanes` | `워크플로` / `Workflows` | — | `member` |
| `Lanes` | `Add-on` / `Add-ons` | — | `member` |
| `Work` | `Goal` / `Goals` | — | `member` |
| `Work` | `Task` / `Tasks` | — | `member` |
| `Work` | `예약` / `Schedules` | — | `member` |
| `Work` | `승인 · 질문` / `Inbox` | — | `member` |
| `Work` | `Candle` / `Candle` | — | `member` |
| `Knowledge` | `Board` / `Board` | — | `member` |
| `Knowledge` | `Wiki` / `Wiki` | — | `member` |
| `Knowledge` | `산출물` / `Artifacts` | — | `member` |
| `Knowledge` | `공유 기억` / `Shared Memory` | — | `member` |
| `Knowledge` | `스킬` / `Skills` | — | `member` |
| `Observability` | `Pulse` / `Pulse` | — | `member` |
| `Observability` | `사용량 · 한도` / `Usage & Quotas` | `지금 실행` / `Running Now`, `한도` / `Limits` (`admin`), `사용량 · 비용` / `Usage & Cost` | `member` |
| `Observability` | `도구` / `Tools` | — | `member` |
| `Observability` | `인프라` / `Infra` | `샌드박스` / `Sandboxes`, `디스크` / `Disk`, `로그` / `Logs`, `내부 작업 기록` / `Internal Job Runs` | `admin` |
| `Models` | `모델 순서 · 계정` / `Model Orders & Accounts` | — | `admin` |
| `Models` | `모델 답` / `Model Answers` | — | `admin` |
| `Account` | `내 계정` / `My Account` | `프로필 · 화면` / `Profile & UI` (`public`), `액세스 토큰` / `Access Tokens` (`member`), `내 모델 계정` / `My Model Accounts` (`member`), `Slack` / `Slack` (`public`) | `public` |
| `Account` | `접근 관리` / `Access Control` | `구성원` / `Members`, `권한 묶음` / `Permission Sets`, `초대` / `Invites`, `허용 목록` / `Allowlist`, `접근 변경` / `Access Changes` | `admin` |
| `Keeper Detail` | `대화` / `Chat` | — | `member` |
| `Keeper Detail` | `기억` / `Memory` | — | `member` |
| `Keeper Detail` | `작업 공간` / `Workspace` | `하는 일 · 실행 상태` / `Work & Status`, `파일` / `Files`, `받은 프롬프트` / `Received Prompts` | `member` |
| `Keeper Detail` | `초상화 · Candle` / `Portrait & Candle` | — | `member` |
| `Keeper Detail` | `설정` / `Settings` | `모델 · 지시문 · 샌드박스 · 예약` / `Model, Instructions, Sandbox & Schedules`, `메신저 · 웹훅` / `Messengers & Webhooks`, `서비스` / `Services`, `시크릿` / `Secrets` (뒤의 셋은 개인 Keeper에는 없음) | `member` |

### 7.2 Common Actions & States

| Key | Korean (`ko`) | English (`en`) |
|-----|---------------|----------------|
| `working` | 작업 중 | Working |
| `loading` | 불러오는 중… | Loading… |
| `empty` | 없음 | Empty |
| `no_data` | 표시할 내용이 없습니다. | Nothing to display. |
| `select_item` | 항목을 선택하세요. | Select an item. |
| `retry` | 다시 시도 | Retry |
| `reload` | 다시 불러오기 | Reload |
| `apply` | 적용 | Apply |
| `cancel` | 취소 | Cancel |
| `close` | 닫기 | Close |
| `reset_default` | 기본값 복원 | Reset to default |
| `removed` | 제거됨 | Removed |
| `secret` | 시크릿 | Secret |
| `recoverable` | 복구 가능 | Recoverable |
| `fatal` | 치명적 | Fatal |
| `paused` | 일시정지 | Paused |
| `turn_activity.preparing` | 준비 중 | Preparing |
| `turn_activity.waiting` | 응답 대기 중 | Awaiting response |
| `turn_activity.streaming` | 응답 받는 중 | Receiving response |
| `turn_activity.tool` | 도구 실행 중 | Running tool |
| `turn_activity.failed` | 시도 실패 | Attempt failed |
| `task_status.Todo` | 시작 전 | To do |
| `task_status.Claimed` | 배정 | Claimed |
| `task_status.InProgress` | 진행 중 | In progress |
| `task_status.AwaitingVerification` | 검증 대기 | Awaiting verification |
| `task_status.Done` | 완료 | Done |
| `task_status.Cancelled` | 취소됨 | Cancelled |
| `goal_phase.Executing` | 실행 중 | Executing |
| `goal_phase.Verifying` | 검증 중 | Verifying |
| `goal_phase.Awaiting_confirmation` | 확인 대기 | Awaiting confirmation |
| `goal_phase.Blocked` | 차단됨 | Blocked |
| `goal_phase.Paused` | 일시정지 | Paused |
| `goal_phase.Completed` | 완료 | Completed |
| `goal_phase.Dropped` | 중단 | Dropped |

`turn_activity.*`(`TURN_ACTIVITY_COPY`), `task_status.*`(`TASK_STATUS_COPY`), `goal_phase.*`(`GOAL_PHASE_COPY`)는 한국어로 쓴 줄 안에 들어갈 때 화면 언어와 상관없이 `.ko`를 읽는다. 한 줄 안에 두 언어가 섞이지 않게 하려는 것이다.

### 7.3 Prompt Block 이름

프롬프트 블록의 이름은 프롬프트 탭의 `BLOCK_NAMES`(`src/workspaces/keepers/keeper-prompt-tab.ts`)를 따른다.

### 7.4 Lanes 화면 낱말

대시보드 `Lanes` 작업 공간(워크플로 · Add-on · Patchbay)의 문구는 같은 것을 아래 한 낱말로 부른다.

| 가리키는 것 | 화면에 쓰는 말 | 뜻 |
|-------------|----------------|-----|
| 워크플로 탭의 흐름 하나 | 흐름 | Patchbay에 저장된 패치 하나다. 목록과 그림에서 같은 패치 ID, 선, 권한을 사용한다. 그룹에 한 명만 남아도 그룹 주소의 수신 이력은 그룹에 남는다. 서버의 Lane(고정 실행 경로, `docs/spec/00-glossary.md`)과 구분한다. |
| Lane Add-on | Add-on | 선언 파일로 띄우는 worker. Keeper에게 도구나 관측을 준다. |
| Task | Task | Keeper가 맡는 일 하나. Keeper·Add-on처럼 영어 그대로 적는다. 작업 화면도 같은 말을 쓴다. |
| Schedule | 예약 | 정한 때에 Keeper나 Add-on에 보내는 일. 작업 화면과 Add-on 예약 카드도 같은 말을 쓴다. |
| 랙에 꽂힌 한 단 | 모듈 | Add-on 랙에서는 Add-on 하나다. Patchbay 랙에서는 Keeper·그룹·목표·도구·제어·Add-on 출력 한 단이다. |

### 7.5 문장 끝

대시보드 화면 문구(버튼, 알림, 툴팁, 빈 상태)는 아래처럼 끝낸다.

| 문장 | 끝 | 예 |
|------|-----|-----|
| 사실을 알리는 문장 | 「~합니다 / ~습니다 / ~입니다」 | 목록을 다시 불러오는 중입니다 |
| 사용자에게 하는 요청 | 「~하세요 / ~해 주세요」 | 놓을 자리를 고르세요 |
| 확인 질문 | 「~하시겠습니까?」 | 저장되지 않은 변경을 버리시겠습니까? |
| 짧은 상태 | 명사 | 읽기 실패, 연결 끊김 |
| 버튼과 메뉴의 동작 이름 | 명사나 「~기」 | 저장, 새로고침, 다시 불러오기 |

「~어요」·「~해요」·「~예요」로 UI 문구를 쓰지 않는다. 한 화면에 두 말투가 섞여 보이지 않게 하려는 것이다.

---

## 8. References

- Overview: `dashboard/design-system/README.md`
- Token SSOT: `dashboard/design-system/tokens/source.ts`
- Codegen driver: `dashboard/design-system/tokens/build.ts`
- Dashboard copy: `dashboard/src/lib/copy.ts`
- TUI Copy / Theme SSOT: `lib/masc_tui/core/say.mli`, `lib/masc_tui/core/theme.mli`
