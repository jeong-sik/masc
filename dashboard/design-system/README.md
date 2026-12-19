# MASC Design System

> **MASC** is a unified operations cockpit (TUI + Web Dashboard) for supervising a fleet of persistent Keeper agents across goals, tasks, memory, knowledge, and multi-LLM runtimes.

---

## SSOT documents

- **[`SPEC.md`](SPEC.md)** — Canonical design system specification covering the single OKLCH token taxonomy (`Raw → Semantic → Role`), theme matrix, 44px mobile touch targets, TUI `Theme.t` crosswalk, ARIA & Pattern Atlas contracts, and the cross-surface KO/EN Copy Glossary.
- **`tokens/source.ts`** — Single source of truth for all dashboard colors, spacing, typography, control heights, radii, motion, z-index, and themes (zero raw hex).
- **`dashboard/src/lib/copy.ts`** & **`lib/masc_tui/core/say.mli`** — Paired KO/EN UI copy SSOT.

새 token, 컴포넌트 패턴, 테마 추가는 `SPEC.md` 갱신이 선행되어야 한다.

---

## Visual foundations ("Tempered Slate + Surgical Hearth")

- **Pure OKLCH, zero raw hex**: Cool Tempered Slate dark surfaces and Warm Archival Paper light surfaces, plus static High-Contrast presets with zero runtime color conversion.
- **Role separation**:
  - **Primary CTA** (`--cta-bg` / `--cta-fg`) for primary actions.
  - **Focus and selection** use `--focus` for the keyboard ring and as the source for selected backgrounds and borders.
  - **Candle Brass** (`--brass-1`, 74°) reserved for domain-active states (Candle economy, live Hearth, staged changes).
  - **5 disjoint status hues** (`ok` 152°, `warn` 95°, `err` 24°, `info` 238°, `stalled` 310°) + neutral `idle`.
  - **12-slot Keeper spectrum** (`--k-1..12`, 30° stride) always paired with 2-letter sigils (`<KeeperBadge>`).
- **4px spacing grid**: `--sp-0` (`2px`) and `--sp-1..6` (`4, 8, 12, 16, 24, 32px`), enforced across stylesheets by `tokens/source.test.ts`.
- **44px mobile touch targets**: While `.ap-shell[data-mobile="true"]` is on the page (`body:has(...)`, so dialogs portaled to body count too), interactive operator controls enforce `--mobile-touch-target-min: 44px` and `touch-action: manipulation`, invariant across density settings. Every button and select in a modal dialog takes the floor, and a button named only by `aria-label` is 44px wide.
- **Reduced motion**: Honors both `@media (prefers-reduced-motion: reduce)` and explicit user preference `:root[data-reduce-motion="on"]`.

---

## Appearance & runtime CSS architecture

- Appearance state (theme preset, accent, contrast, language, UI/chat/code font scale, font family, density, chat layout/measure, reduce motion) is owned by `userPrefs` (`src/lib/user-prefs.ts`, `masc:user-prefs:v1`) and applied via CSS custom properties and `data-*` attributes on `document.documentElement`. See [CSS architecture](../CSS-ARCHITECTURE.md).
- The Appearance panel, command palette and shell shortcuts update the stored preference. The system preset follows the OS theme.
- Runtime CSS loads 8 lean stylesheets from `dashboard/src/main.ts`:
  1. `src/styles/tokens.generated.css` (generated from `tokens/source.ts`)
  2. `src/styles/base.css` (Tailwind v4, local JetBrains Mono, Hangul & flex/grid `min-width: 0` safety, focus & invalid rules)
  3. `src/styles/primitives.css` (KeeperBadge, VirtualList, DataTable, MasterDetail, QuickPeekDrawer, TargetLockedAction, Buttons, PopoverMenu, Disclosure, Attachments, Pattern Atlas primitives)
  4. `src/styles/shell.css` (6-trunk collapsible rail, topbar, fast-path strip, mobile nav, command palette, toasts, 44px mobile contract)
  5. `src/styles/charts.css`
  6. `src/styles/chat.css`
  7. `src/styles/surfaces.css` (Overview, Gate, Logs, Settings, SplitHandle, StructuredPayloadView, KeeperGroupBar, ToolHierarchyView)
  8. `src/styles/user-prefs.css` (OKLCH theme presets, accents, density/typography scale, preference panel layout)

---

## Tone & bilingual copy

- **Terse, diagnostic, factual**: Surface exact IDs, counts, and honest `Observed` states (`없음` / `미보고` / `0`). Never fabricate defaults or hide errors.
- **Bilingual KO/EN parity**: Shared UI chrome, settings categories, feedback states, diff statuses, and prompt block labels live in `SPEC.md` §7, `dashboard/src/lib/copy.ts`, and `lib/masc_tui/core/say.ml`.
- **No emoji in status chrome**: Use width-1 geometric glyphs (`lib/masc_tui/core/glyph.mli`) in TUI and Lucide icons (12–16px, paired with accessible text) or mono badges in Dashboard.

---

## Directory index

```
dashboard/design-system/
├─ README.md                 ← this overview
├─ SPEC.md                   ← canonical specification (tokens, themes, ARIA, Pattern Atlas, copy glossary)
├─ tokens/
│  ├─ source.ts              ← SSOT: raw + semantic + themes
│  ├─ build.ts               ← codegen driver (`pnpm --dir dashboard tokens:build`)
│  ├─ source.test.ts         ← hex-free, duplicate-free, and 4px grid enforcement tests
│  └─ build/tokens.json      ← generated DTCG 2025.10 artifact
├─ headless-core/            ← framework-agnostic FocusScope, KeyboardShortcutManager, LayeredOverlay
└─ headless-react/           ← React hook adapters (`useFocusScope`, `useKeyboardShortcut`, `useLayeredOverlay`)
```

Consuming generated CSS artifact:

- `dashboard/src/styles/tokens.generated.css` (`:root`, theme/high-contrast overrides, Tailwind v4 `@theme inline`)
