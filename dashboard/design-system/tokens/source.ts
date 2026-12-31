/**
 * MASC Dashboard Design System — Single OKLCH Token Source (SSOT)
 *
 * "Tempered Slate + Surgical Hearth"
 * - Dark default (:root): cool slate surfaces, pale slate primary action,
 *   Steel-Ice focus and selection, Candle Brass domain accent,
 *   5 disjoint status hues (ok 152°, warn 95°, err 24°, info 238°, stalled 310°).
 * - Light theme ([data-theme="light"]): warm paper canvas and raised ivory surfaces.
 * - Static High-Contrast preset ([data-contrast="high"] & @media (prefers-contrast: more)):
 *   APCA Lc >= 90 with zero runtime color conversion (0 culori, 0 raw hex).
 *
 * Run `pnpm --dir dashboard tokens:build` after editing to emit:
 *   - dashboard/src/styles/tokens.generated.css
 *   - dashboard/design-system/tokens/build/tokens.json
 */

export type Tier = 'raw' | 'semantic' | 'role'
export type Kind =
  | 'color'
  | 'dimension'
  | 'typography'
  | 'duration'
  | 'easing'
  | 'shadow'
  | 'number'

export interface TokenBase {
  readonly name: string
  readonly value: string
  readonly tier: Tier
  readonly kind: Kind
  readonly description?: string
}

export interface Theme {
  readonly id: 'dark' | 'light' | 'high-contrast-dark' | 'high-contrast-light'
  readonly selector: string
  readonly media?: string
  readonly mode: 'dark' | 'light'
  readonly tokens: ReadonlyArray<TokenBase>
}

const t = (
  name: string,
  value: string,
  tier: Tier,
  kind: Kind,
  description?: string,
): TokenBase => ({ name, value, tier, kind, description })

const mix = (token: string, pct: number): string =>
  `color-mix(in oklch, var(--${token}) ${pct}%, transparent)`

// Keep the original brass token for consumers of the exported palette. A
// separate token retains the theme's own colour while the user overrides it.
function themeAccent(value: string, description?: string): readonly TokenBase[] {
  return [
    t('theme-accent', value, 'raw', 'color', 'Theme accent before a user override'),
    t('brass-1', value, 'raw', 'color', description),
  ]
}

const KEEPER_HUE_NAMES = [
  'rose', 'clay', 'amber', 'olive', 'moss', 'jade',
  'teal', 'cyan', 'sky', 'iris', 'violet', 'mauve',
] as const

// ─────────────────────────────────────────────────────────────────────────
// Raw tokens — Dark default ("Tempered Slate + Surgical Hearth")
// Zero raw hex; every color is perceptual OKLCH.
// ─────────────────────────────────────────────────────────────────────────

export const raw: ReadonlyArray<TokenBase> = (() => {
  const out: TokenBase[] = []

  // Surfaces — Tempered Slate
  out.push(t('bg-0', 'oklch(0.180 0.020 253)', 'raw', 'color', 'page canvas'))
  out.push(t('bg-1', 'oklch(0.220 0.024 253)', 'raw', 'color', 'topbar / nav rail / card'))
  out.push(t('bg-2', 'oklch(0.255 0.029 253)', 'raw', 'color', 'panel surface'))
  out.push(t('bg-3', 'oklch(0.290 0.033 253)', 'raw', 'color', 'elevated card / popover'))
  out.push(t('bg-4', 'oklch(0.328 0.035 253)', 'raw', 'color', 'hover / pressed control'))

  // Hairlines
  out.push(t('line-1', 'oklch(0.335 0.024 253)', 'raw', 'color', 'default hairline border'))
  out.push(t('line-2', 'oklch(0.415 0.029 253)', 'raw', 'color', 'emphasized border'))
  out.push(t('line-3', 'oklch(0.520 0.031 253)', 'raw', 'color', 'zone divider'))

  // Foreground ink — 4 steps (APCA Lc >= 75 primary, >= 60 secondary)
  out.push(t('fg-1', 'oklch(0.955 0.010 248)', 'raw', 'color', 'primary ink (Lc >= 85)'))
  out.push(t('fg-2', 'oklch(0.830 0.018 248)', 'raw', 'color', 'secondary ink (Lc >= 60)'))
  out.push(t('fg-3', 'oklch(0.710 0.022 248)', 'raw', 'color', 'muted labels'))
  out.push(t('fg-4', 'oklch(0.540 0.020 248)', 'raw', 'color', 'disabled controls, separators'))

  // Primary action
  out.push(t('cta-bg', 'oklch(0.895 0.039 248)', 'raw', 'color', 'primary action fill'))
  out.push(t('cta-fg', 'oklch(0.175 0.022 253)', 'raw', 'color', 'primary action ink'))
  out.push(t('cta-bg-hover', 'oklch(0.945 0.025 248)', 'raw', 'color', 'primary action hover fill'))

  // Steel-Ice focus and selection accent
  out.push(t('focus', 'oklch(0.720 0.110 245)', 'raw', 'color', 'steel-ice :focus-visible ring'))

  // Candle Brass — domain-only accent (Candle economy / live Hearth / active run)
  out.push(...themeAccent('oklch(0.770 0.135 74)', 'Candle Brass domain accent'))
  out.push(t('brass-2', 'oklch(0.735 0.125 72)', 'raw', 'color', 'Candle Brass medium'))
  out.push(t('brass-3', 'oklch(0.560 0.105 70)', 'raw', 'color', 'Candle Brass deep'))

  // Disjoint Status Hues (152° ok, 95° warn, 24° err, 238° info, 310° stalled)
  out.push(t('ok', 'oklch(0.740 0.135 152)', 'raw', 'color', 'healthy / succeeded (152°)'))
  out.push(t('ok-fg', 'oklch(0.810 0.125 152)', 'raw', 'color', 'ok text foreground'))
  out.push(t('warn', 'oklch(0.830 0.150 95)', 'raw', 'color', 'degraded / attention (95°)'))
  out.push(t('warn-fg', 'oklch(0.860 0.140 95)', 'raw', 'color', 'warn text foreground'))
  out.push(t('err', 'oklch(0.670 0.165 24)', 'raw', 'color', 'error / failed (24°)'))
  out.push(t('err-fg', 'oklch(0.745 0.160 24)', 'raw', 'color', 'error text foreground (24°)'))
  out.push(t('info', 'oklch(0.740 0.120 238)', 'raw', 'color', 'informational / pending (238°)'))
  out.push(t('info-fg', 'oklch(0.800 0.110 238)', 'raw', 'color', 'info text foreground'))
  out.push(t('stalled', 'oklch(0.720 0.120 310)', 'raw', 'color', 'stalled / drift (310°)'))
  out.push(t('stalled-fg', 'oklch(0.790 0.110 310)', 'raw', 'color', 'stalled text foreground'))
  out.push(t('idle', 'oklch(0.620 0.008 72)', 'raw', 'color', 'idle / silent'))
  out.push(t('idle-fg', 'oklch(0.730 0.008 72)', 'raw', 'color', 'idle text foreground'))

  // Keeper 12-slot perceptual OKLCH spectrum (30° hue stride, uniform L=0.73 C=0.105)
  for (let i = 1; i <= 12; i++) {
    const hue = (i - 1) * 30
    const label = KEEPER_HUE_NAMES[i - 1]
    out.push(t(`k-${i}`, `oklch(0.730 0.105 ${hue})`, 'raw', 'color', `Keeper slot ${i} · H=${hue}° (${label})`))
  }

  // Typography — zero external webfont downloads on body; local JetBrains Mono for code/numbers
  out.push(t(
    'font-sans',
    'ui-sans-serif, -apple-system, BlinkMacSystemFont, "Pretendard Variable", "Pretendard", "Apple SD Gothic Neo", "Malgun Gothic", system-ui, sans-serif',
    'raw',
    'typography',
  ))
  out.push(t(
    'font-mono',
    '"JetBrains Mono", ui-monospace, "SF Mono", Menlo, Consolas, monospace',
    'raw',
    'typography',
  ))

  for (const px of [10, 11, 12, 13, 14, 16, 20, 28]) {
    out.push(t(`fs-${px}`, `${px}px`, 'raw', 'dimension'))
  }
  out.push(t('font-size-3xs', '10px', 'raw', 'dimension'))
  out.push(t('font-size-2xs', '11px', 'raw', 'dimension'))
  out.push(t('font-size-xs', '12px', 'raw', 'dimension'))
  out.push(t('font-size-sm', '13px', 'raw', 'dimension'))
  out.push(t('font-size-base', '14px', 'raw', 'dimension'))
  out.push(t('font-size-md', '15px', 'raw', 'dimension'))
  out.push(t('font-size-lg', '16px', 'raw', 'dimension'))

  out.push(t('lh-tight', '1.25', 'raw', 'number'))
  out.push(t('lh-body', '1.5', 'raw', 'number', 'Hangul-safe body leading'))
  out.push(t('lh-loose', '1.65', 'raw', 'number'))
  out.push(t('track-tight', '-0.02em', 'raw', 'dimension', 'display & h1 heading letter-spacing'))
  out.push(t('track-heading', '-0.015em', 'raw', 'dimension', 'section & card heading letter-spacing'))
  out.push(t('track-caps', '0.06em', 'raw', 'dimension', 'uppercase mono label letter-spacing'))

  // 4px spacing scale (+ --sp-0 hairline 2px)
  out.push(t('sp-0', '2px', 'raw', 'dimension'))
  out.push(t('sp-1', '4px', 'raw', 'dimension'))
  out.push(t('sp-2', '8px', 'raw', 'dimension'))
  out.push(t('sp-3', '12px', 'raw', 'dimension'))
  out.push(t('sp-4', '16px', 'raw', 'dimension'))
  out.push(t('sp-5', '24px', 'raw', 'dimension'))
  out.push(t('sp-6', '32px', 'raw', 'dimension'))
  out.push(t('grid-unit', '8px', 'raw', 'dimension'))

  // Control heights (density-scalable desktop floors)
  out.push(t('ctrl-h-sm', '26px', 'raw', 'dimension', 'compact control height'))
  out.push(t('ctrl-h-md', '32px', 'raw', 'dimension', 'default control height'))
  out.push(t('ctrl-h-lg', '40px', 'raw', 'dimension', 'prominent control height'))
  out.push(t('chip-h', '22px', 'raw', 'dimension', 'chip height: a short label, a state, a count'))

  // Scroll overflow edge shadow tint
  out.push(t('scroll-shadow', 'oklch(0 0 0 / 0.36)', 'raw', 'color', 'scroll-shadows edge gradient tint'))

  // Radius
  out.push(t('r-0', '2px', 'raw', 'dimension'))
  out.push(t('r-1', '4px', 'raw', 'dimension'))
  out.push(t('r-2', '6px', 'raw', 'dimension'))
  out.push(t('r-3', '10px', 'raw', 'dimension'))
  out.push(t('radius-xs', '2px', 'raw', 'dimension'))
  out.push(t('radius-sm', '4px', 'raw', 'dimension'))
  out.push(t('radius-md', '6px', 'raw', 'dimension'))
  out.push(t('radius-lg', '10px', 'raw', 'dimension'))
  out.push(t('radius-xl', '14px', 'raw', 'dimension', 'large card and pane corners'))
  out.push(t('radius-pill', '999px', 'raw', 'dimension'))
  out.push(t('radius-circle', '50%', 'raw', 'dimension'))

  // Motion
  out.push(t('t-fast', '120ms', 'raw', 'duration'))
  out.push(t('t-med', '200ms', 'raw', 'duration'))
  out.push(t('t-slow', '320ms', 'raw', 'duration'))
  out.push(t('ease', 'cubic-bezier(0.2, 0.7, 0.2, 1)', 'raw', 'easing'))
  out.push(t('ease-out', 'cubic-bezier(0.16, 1, 0.3, 1)', 'raw', 'easing'))
  out.push(t('ease-in', 'cubic-bezier(0.7, 0, 0.84, 0)', 'raw', 'easing'))
  out.push(t('ease-inout', 'cubic-bezier(0.65, 0, 0.35, 1)', 'raw', 'easing'))

  // Z-index layers
  out.push(t('z-base', '1', 'raw', 'number'))
  out.push(t('z-sticky', '20', 'raw', 'number'))
  out.push(t('z-dropdown', '30', 'raw', 'number'))
  out.push(t('z-overlay', '40', 'raw', 'number'))
  out.push(t('z-drawer', '60', 'raw', 'number'))
  out.push(t('z-modal', '80', 'raw', 'number'))
  out.push(t('z-toast', '100', 'raw', 'number'))

  return Object.freeze(out)
})()

// ─────────────────────────────────────────────────────────────────────────
// Semantic & Component Role tokens — var() and perceptual color mixes
// ─────────────────────────────────────────────────────────────────────────

export const semantic: ReadonlyArray<TokenBase> = (() => {
  const out: TokenBase[] = []

  // Status soft tints & borders (OKLCH color-mix, 0 raw hex)
  for (const name of ['ok', 'warn', 'err', 'info', 'stalled', 'idle', 'brass'] as const) {
    const base = name === 'brass' ? 'brass-1' : name
    out.push(t(`${name}-soft`, mix(base, 14), 'semantic', 'color'))
    out.push(t(`${name}-border`, mix(base, 36), 'semantic', 'color'))
    if (name === 'brass') {
      out.push(t('brass-fg', 'var(--brass-1)', 'semantic', 'color'))
    }
  }

  // Keeper 12-slot soft-tinted chips (16% bg / 35% border per #29 V3)
  for (let i = 1; i <= 12; i++) {
    out.push(t(`k-${i}-soft`, mix(`k-${i}`, 16), 'semantic', 'color'))
    out.push(t(`k-${i}-border`, mix(`k-${i}`, 35), 'semantic', 'color'))
    out.push(t(`kp${i}`, `var(--k-${i})`, 'role', 'color'))
    out.push(t(`kp${i}-soft`, `var(--k-${i}-soft)`, 'role', 'color'))
    out.push(t(`kp${i}-border`, `var(--k-${i}-border)`, 'role', 'color'))
    out.push(t(`color-keeper-${i}`, `var(--k-${i})`, 'role', 'color'))
  }

  // Surface / Ink / Border semantic roles
  out.push(t('color-bg-page', 'var(--bg-0)', 'role', 'color'))
  out.push(t('color-bg-surface', 'var(--bg-1)', 'role', 'color'))
  out.push(t('color-bg-panel-alt', 'var(--bg-2)', 'role', 'color'))
  out.push(t('color-bg-elevated', 'var(--bg-3)', 'role', 'color'))
  out.push(t('color-bg-hover', 'var(--bg-4)', 'role', 'color'))

  out.push(t('color-fg-primary', 'var(--fg-1)', 'role', 'color'))
  out.push(t('color-fg-secondary', 'var(--fg-2)', 'role', 'color'))
  out.push(t('color-fg-muted', 'var(--fg-3)', 'role', 'color'))
  out.push(t('color-fg-disabled', 'var(--fg-4)', 'role', 'color'))

  out.push(t('line-quiet', mix('line-1', 50), 'semantic', 'color', 'whisper-quiet structural divider and container hairline'))
  out.push(t('color-border-subtle', 'var(--line-1)', 'role', 'color'))
  out.push(t('color-border-default', 'var(--line-1)', 'role', 'color'))
  out.push(t('color-border-strong', 'var(--line-2)', 'role', 'color'))
  out.push(t('color-border-divider', 'var(--line-3)', 'role', 'color'))

  out.push(t('color-accent-fg', 'var(--brass-1)', 'role', 'color'))
  out.push(t('color-fg-accent', 'var(--brass-1)', 'role', 'color'))
  out.push(t('color-accent-fg-dim', 'var(--brass-3)', 'role', 'color'))
  out.push(t('color-accent-brass', 'var(--brass-1)', 'role', 'color'))
  out.push(t('color-accent-soft', 'var(--brass-soft)', 'role', 'color'))
  out.push(t('color-focus-ring', 'var(--focus)', 'role', 'color'))

  // Chip: one shape for every chip, tag and badge. No border; a tone is a soft fill
  // (--<tone>-soft) with its foreground (--<tone>-fg). A chip a phone taps keeps
  // its 44px hit area on the control around it, not on the chip.
  out.push(t('chip-radius', 'var(--radius-md)', 'role', 'dimension', 'chip corners'))
  out.push(t('chip-pad-x', 'var(--sp-2)', 'role', 'dimension', 'chip inline padding'))
  out.push(t('chip-gap', 'var(--sp-1)', 'role', 'dimension', 'gap between a chip icon and its words'))
  out.push(t('chip-font-family', 'var(--font-sans)', 'role', 'typography', 'chip face: Korean words read in the sans face'))
  out.push(t('chip-font-size', 'var(--fs-12)', 'role', 'dimension', 'chip text size'))
  out.push(t('chip-font-weight', '500', 'role', 'number', 'chip text weight'))
  out.push(t('chip-bg', mix('fg-1', 10), 'role', 'color', 'a chip without a tone: a tint of the ink over the surface beneath, so a hovered or raised row keeps it visible'))
  out.push(t('chip-fg', 'var(--fg-2)', 'role', 'color', 'a chip without a tone'))

  // Card and field: no visible border. A card is set off by its own fill; a box inside a card
  // and an input field lay a tint of the ink over whatever lies beneath, so they differ from
  // their parent by the same step in every theme. A tone is a soft fill, or a line on the card's
  // leading edge where the card already has a fill of its own. The border stays 1px and
  // transparent: high-contrast themes give it a colour, forced-colours mode draws it, and a
  // state (focus, an invalid value) can colour it.
  out.push(t('card-radius', 'var(--radius-lg)', 'role', 'dimension', 'card corners'))
  out.push(t('card-inset-radius', 'var(--radius-md)', 'role', 'dimension', 'corners of a box inside a card'))
  out.push(t('card-inset-bg', mix('fg-1', 4), 'role', 'color', 'a box inside a card: a tint of the ink over the card'))
  out.push(t('card-accent-w', '3px', 'role', 'dimension', 'the tone line on a card leading edge'))
  out.push(t('card-border', 'transparent', 'role', 'color', 'card and inner box border; a high-contrast theme colours it'))
  out.push(t('card-bg', 'var(--bg-2)', 'role', 'color', 'a card on the page'))
  out.push(t('card-bg-quiet', 'var(--bg-1)', 'role', 'color', 'a card that steps back: tool output, an activity group'))
  out.push(t('card-bg-raised', 'var(--bg-3)', 'role', 'color', "a card that steps forward: the person's own message"))
  out.push(t('field-radius', 'var(--radius-lg)', 'role', 'dimension', 'input field corners'))
  out.push(t('field-bg', mix('fg-1', 6), 'role', 'color', 'an input field: a tint of the ink over the surface beneath'))
  out.push(t('field-border', 'transparent', 'role', 'color', 'input field border; a high-contrast theme colours it'))
  out.push(t('input-edge-border', mix('fg-1', 38), 'role', 'color', 'resting edge of shared empty inputs, selects and textareas (>= 3:1 WCAG 1.4.11 on dark bg-0/bg-1/bg-2)'))
  out.push(t('field-bg-hover', mix('fg-1', 10), 'role', 'color', 'an input field under the pointer'))
  out.push(t('enter-duration', 'var(--t-fast)', 'semantic', 'duration', 'overlay & dialog enter transition duration'))
  out.push(t('enter-easing', 'var(--ease-out)', 'semantic', 'easing', 'overlay & dialog enter transition curve'))

  out.push(t('color-status-ok', 'var(--ok)', 'role', 'color'))
  out.push(t('color-status-warn', 'var(--warn)', 'role', 'color'))
  out.push(t('color-status-err', 'var(--err-fg)', 'role', 'color'))
  out.push(t('color-status-info', 'var(--info)', 'role', 'color'))
  out.push(t('color-status-idle', 'var(--idle)', 'role', 'color'))
  out.push(t('color-status-stalled', 'var(--stalled)', 'role', 'color'))
  out.push(t('color-status-added', 'var(--ok)', 'role', 'color'))
  out.push(t('color-status-modified', 'var(--warn)', 'role', 'color'))
  out.push(t('color-status-deleted', 'var(--err-fg)', 'role', 'color'))

  // Compat alpha helpers via OKLCH color-mix (keeps existing Tailwind arbitrary classes working)
  out.push(t('color-ok', 'var(--ok)', 'role', 'color'))
  out.push(t('color-warn', 'var(--warn)', 'role', 'color'))
  out.push(t('color-err', 'var(--err-fg)', 'role', 'color'))
  out.push(t('color-info', 'var(--info)', 'role', 'color'))
  out.push(t('color-ok-soft', 'var(--ok-soft)', 'role', 'color'))
  out.push(t('color-warn-soft', 'var(--warn-soft)', 'role', 'color'))
  out.push(t('color-err-soft', 'var(--err-soft)', 'role', 'color'))
  out.push(t('color-info-soft', 'var(--info-soft)', 'role', 'color'))
  out.push(t('color-info-fg', 'var(--info-fg)', 'role', 'color'))
  out.push(t('color-info-border', 'var(--info-border)', 'role', 'color'))
  out.push(t('color-brass-fg', 'var(--brass-1)', 'role', 'color'))
  out.push(t('color-brass-soft', 'var(--brass-soft)', 'role', 'color'))
  out.push(t('color-brass-border', 'var(--brass-border)', 'role', 'color'))
  out.push(t('color-text-body', 'var(--fg-2)', 'role', 'color'))
  out.push(t('color-text-muted', 'var(--fg-3)', 'role', 'color'))
  out.push(t('color-text-dim', 'var(--fg-3)', 'role', 'color'))

  out.push(t('ok-10', mix('ok', 10), 'role', 'color'))
  out.push(t('ok-20', mix('ok', 20), 'role', 'color'))
  out.push(t('warn-10', mix('warn', 10), 'role', 'color'))
  out.push(t('warn-14', mix('warn', 14), 'role', 'color'))
  out.push(t('warn-24', mix('warn', 24), 'role', 'color'))
  out.push(t('bad-10', mix('err', 10), 'role', 'color'))
  out.push(t('bad-20', mix('err', 20), 'role', 'color'))
  out.push(t('bad-30', mix('err', 30), 'role', 'color'))
  out.push(t('bad-light', 'var(--err-fg)', 'role', 'color'))
  out.push(t('warn-bright', 'var(--warn)', 'role', 'color'))
  out.push(t('accent-12', mix('brass-1', 12), 'role', 'color'))
  out.push(t('accent-20', mix('brass-1', 20), 'role', 'color'))
  out.push(t('accent-30', mix('brass-1', 30), 'role', 'color'))
  out.push(t('white-4', mix('fg-1', 4), 'role', 'color'))
  out.push(t('white-6', mix('fg-1', 6), 'role', 'color'))
  out.push(t('white-8', mix('fg-1', 8), 'role', 'color'))

  // Mix in OKLab so a warm canvas keeps a blue accent blue.
  out.push(t('selection-bg', 'color-mix(in oklab, var(--focus) 15%, var(--bg-1))', 'role', 'color'))
  out.push(t('selection-bg-inactive', 'color-mix(in oklab, var(--selection-bg) 65%, var(--bg-1))', 'role', 'color'))
  out.push(t('selection-border', 'color-mix(in oklab, var(--focus) 42%, var(--line-1))', 'role', 'color'))

  // Interactive component slots
  out.push(t('button-primary-bg', 'var(--cta-bg)', 'role', 'color'))
  out.push(t('button-primary-fg', 'var(--cta-fg)', 'role', 'color'))
  out.push(t('button-primary-border', 'transparent', 'role', 'color'))
  out.push(t('button-primary-bg-hover', 'var(--cta-bg-hover)', 'role', 'color'))
  out.push(t('button-primary-bg-pressed', 'color-mix(in oklch, var(--cta-bg) 88%, var(--bg-0))', 'role', 'color'))

  // Buttons draw no outline: each border token is transparent and keeps the 1px the button's
  // height counts on. A button shows by its fill; a ghost button is a tint of the ink.
  out.push(t('button-radius', 'var(--radius-lg)', 'role', 'dimension', 'button corners'))
  out.push(t('button-ghost-bg', mix('fg-1', 6), 'role', 'color'))
  out.push(t('button-ghost-fg', 'var(--fg-1)', 'role', 'color'))
  out.push(t('button-ghost-border', 'transparent', 'role', 'color'))
  out.push(t('button-ghost-bg-hover', mix('fg-1', 10), 'role', 'color'))
  // Pressed lays the focus colour over the surface, as rest and hover lay the ink, so it stays
  // apart from both on any panel (the opaque selection-bg matched a ghost button on bg-2).
  out.push(t('button-ghost-bg-pressed', mix('focus', 24), 'role', 'color', 'a ghost button that is on: pressed, active, expanded'))

  out.push(t('button-danger-bg', 'var(--err-soft)', 'role', 'color'))
  out.push(t('button-danger-fg', 'var(--err-fg)', 'role', 'color'))
  out.push(t('button-danger-border', 'transparent', 'role', 'color'))
  out.push(t('button-danger-bg-hover', 'var(--bad-20)', 'role', 'color'))
  out.push(t('button-danger-bg-pressed', mix('err', 23), 'role', 'color'))

  out.push(t('button-ok-bg', 'var(--ok-soft)', 'role', 'color'))
  out.push(t('button-ok-fg', 'var(--ok-fg)', 'role', 'color'))
  out.push(t('button-ok-border', 'transparent', 'role', 'color'))
  out.push(t('button-ok-bg-hover', 'var(--ok-20)', 'role', 'color'))
  out.push(t('button-ok-bg-pressed', mix('ok', 28), 'role', 'color'))

  out.push(t('button-warn-bg', 'var(--warn-soft)', 'role', 'color'))
  out.push(t('button-warn-fg', 'var(--warn-fg)', 'role', 'color'))
  out.push(t('button-warn-border', 'transparent', 'role', 'color'))
  out.push(t('button-warn-bg-hover', 'var(--warn-24)', 'role', 'color'))
  out.push(t('button-warn-bg-pressed', mix('warn', 30), 'role', 'color'))

  out.push(t('button-subtle-bg', 'transparent', 'role', 'color'))
  out.push(t('button-subtle-fg', 'var(--fg-3)', 'role', 'color'))
  out.push(t('button-subtle-border', 'transparent', 'role', 'color'))
  out.push(t('button-subtle-bg-hover', 'var(--white-6)', 'role', 'color'))
  out.push(t('button-subtle-bg-pressed', 'var(--white-8)', 'role', 'color'))

  out.push(t('input-bg', 'var(--bg-1)', 'role', 'color'))
  out.push(t('input-fg', 'var(--fg-1)', 'role', 'color'))
  out.push(t('input-border', 'var(--line-1)', 'role', 'color'))
  out.push(t('input-bg-hover', 'var(--bg-2)', 'role', 'color'))
  out.push(t('input-bg-focus', 'var(--bg-0)', 'role', 'color'))
  out.push(t('input-placeholder', 'var(--fg-3)', 'role', 'color'))
  out.push(t('input-border-focus', 'var(--focus)', 'role', 'color'))

  out.push(t('dialog-panel-bg', 'var(--bg-2)', 'role', 'color'))
  out.push(t('dialog-panel-border', 'var(--line-2)', 'role', 'color'))
  out.push(t('dialog-overlay-bg', 'oklch(0 0 0 / 0.56)', 'role', 'color'))
  out.push(t('toast-bg', 'var(--bg-3)', 'role', 'color'))
  out.push(t('toast-fg', 'var(--fg-1)', 'role', 'color'))
  out.push(t('toast-border', 'var(--line-2)', 'role', 'color'))

  out.push(t('focus-ring', '0 0 0 1px var(--focus), 0 0 0 3px color-mix(in oklch, var(--focus) 28%, transparent)', 'role', 'shadow'))
  out.push(t('focus-ring-err', '0 0 0 1px var(--err-fg), 0 0 0 3px color-mix(in oklch, var(--err-fg) 30%, transparent)', 'role', 'shadow'))
  out.push(t('shadow-1', '0 1px 2px oklch(0 0 0 / 0.28), 0 1px 3px oklch(0 0 0 / 0.20), inset 0 1px 0 oklch(1 0 0 / 0.05)', 'role', 'shadow'))
  out.push(t('shadow-2', '0 2px 4px oklch(0 0 0 / 0.24), 0 8px 20px oklch(0 0 0 / 0.42), inset 0 1px 0 oklch(1 0 0 / 0.06)', 'role', 'shadow'))
  out.push(t('shadow-3', '0 4px 10px oklch(0 0 0 / 0.30), 0 18px 44px oklch(0 0 0 / 0.54), inset 0 1px 0 oklch(1 0 0 / 0.07)', 'role', 'shadow'))

  // Mobile operator controls keep a 44px minimum touch target
  out.push(t('mobile-touch-target-min', '44px', 'role', 'dimension', 'minimum hit target for mobile operator controls'))

  return Object.freeze(out)
})()

// ─────────────────────────────────────────────────────────────────────────
// Themes: Warm Archival Paper (light) + Static High-Contrast (dark & light)
// ─────────────────────────────────────────────────────────────────────────

const lightTokens: ReadonlyArray<TokenBase> = (() => {
  const out: TokenBase[] = [
    t('bg-0', 'oklch(0.968 0.007 75)', 'raw', 'color', 'Warm Archival Paper canvas'),
    t('bg-1', 'oklch(0.992 0.003 75)', 'raw', 'color', 'topbar / nav rail / card'),
    t('bg-2', 'oklch(0.948 0.009 75)', 'raw', 'color', 'panel surface'),
    t('bg-3', 'oklch(0.920 0.011 75)', 'raw', 'color', 'elevated card'),
    t('bg-4', 'oklch(0.884 0.014 75)', 'raw', 'color', 'hover / pressed control'),
    t('line-1', 'oklch(0.840 0.010 75)', 'raw', 'color'),
    t('line-2', 'oklch(0.760 0.012 75)', 'raw', 'color'),
    t('line-3', 'oklch(0.670 0.014 75)', 'raw', 'color'),
    // The light surfaces do not step one way (bg-1 is lighter than the page, bg-2 darker), so
    // cards take the ink over the page: every card is darker than the page, in the dark order.
    t('card-bg', mix('fg-1', 6), 'role', 'color'),
    t('card-bg-quiet', mix('fg-1', 4), 'role', 'color'),
    t('card-bg-raised', mix('fg-1', 9), 'role', 'color'),
    t('input-edge-border', mix('fg-1', 48), 'role', 'color', 'resting edge of shared empty inputs, selects and textareas (>= 3:1 WCAG 1.4.11 on light bg-0/bg-1/bg-2)'),
    t('fg-1', 'oklch(0.200 0.010 70)', 'raw', 'color', 'primary archival ink'),
    t('fg-2', 'oklch(0.340 0.010 70)', 'raw', 'color'),
    t('fg-3', 'oklch(0.425 0.009 70)', 'raw', 'color', 'AA-safe muted labels on warm archival paper'),
    t('fg-4', 'oklch(0.475 0.008 70)', 'raw', 'color', 'AA-safe subtle glyphs & separators'),
    t('cta-bg', 'oklch(0.315 0.050 248)', 'raw', 'color'),
    t('cta-fg', 'oklch(0.987 0.003 248)', 'raw', 'color'),
    t('cta-bg-hover', 'oklch(0.395 0.064 248)', 'raw', 'color'),
    t('button-primary-bg-pressed', 'color-mix(in oklch, var(--cta-bg) 80%, var(--fg-1))', 'role', 'color'),
    t('focus', 'oklch(0.470 0.140 245)', 'raw', 'color'),
    ...themeAccent('oklch(0.435 0.125 74)', 'AA-safe burnished brass on archival paper'),
    t('brass-2', 'oklch(0.400 0.115 72)', 'raw', 'color'),
    t('brass-3', 'oklch(0.360 0.100 70)', 'raw', 'color'),
    t('ok', 'oklch(0.425 0.130 152)', 'raw', 'color'),
    t('ok-fg', 'oklch(0.380 0.130 152)', 'raw', 'color'),
    t('warn', 'oklch(0.470 0.145 88)', 'raw', 'color'),
    t('warn-fg', 'oklch(0.425 0.140 86)', 'raw', 'color'),
    t('err', 'oklch(0.490 0.175 24)', 'raw', 'color'),
    t('err-fg', 'oklch(0.440 0.175 24)', 'raw', 'color'),
    t('info', 'oklch(0.460 0.135 238)', 'raw', 'color'),
    t('info-fg', 'oklch(0.415 0.135 238)', 'raw', 'color'),
    t('stalled', 'oklch(0.460 0.130 310)', 'raw', 'color'),
    t('stalled-fg', 'oklch(0.415 0.135 310)', 'raw', 'color'),
    t('idle', 'oklch(0.455 0.008 72)', 'raw', 'color'),
    t('idle-fg', 'oklch(0.420 0.008 72)', 'raw', 'color'),
    t('scroll-shadow', 'oklch(0.200 0.010 70 / 0.14)', 'raw', 'color'),
    t('shadow-1', '0 1px 2px oklch(0.200 0.010 70 / 0.08), 0 1px 3px oklch(0.200 0.010 70 / 0.06), inset 0 1px 0 oklch(1 0 0 / 0.65)', 'role', 'shadow'),
    t('shadow-2', '0 2px 4px oklch(0.200 0.010 70 / 0.08), 0 8px 20px oklch(0.200 0.010 70 / 0.12), inset 0 1px 0 oklch(1 0 0 / 0.72)', 'role', 'shadow'),
    t('shadow-3', '0 4px 10px oklch(0.200 0.010 70 / 0.10), 0 18px 44px oklch(0.200 0.010 70 / 0.18), inset 0 1px 0 oklch(1 0 0 / 0.80)', 'role', 'shadow'),
  ]
  for (let i = 1; i <= 12; i++) {
    const hue = (i - 1) * 30
    out.push(t(`k-${i}`, `oklch(0.430 0.115 ${hue})`, 'raw', 'color'))
  }
  return Object.freeze(out)
})()

const highContrastDarkTokens: ReadonlyArray<TokenBase> = (() => {
  const out: TokenBase[] = [
    t('bg-0', 'oklch(0.080 0.000 0)', 'raw', 'color', 'HC dark canvas (APCA Lc >= 90)'),
    t('bg-1', 'oklch(0.115 0.000 0)', 'raw', 'color'),
    t('bg-2', 'oklch(0.145 0.000 0)', 'raw', 'color'),
    t('bg-3', 'oklch(0.180 0.000 0)', 'raw', 'color'),
    t('bg-4', 'oklch(0.220 0.000 0)', 'raw', 'color'),
    t('line-1', 'oklch(0.580 0.004 70)', 'raw', 'color'),
    t('line-2', 'oklch(0.740 0.004 70)', 'raw', 'color'),
    t('line-quiet', 'var(--line-1)', 'semantic', 'color'),
    t('selection-border', 'color-mix(in oklab, var(--focus) 78%, var(--line-1))', 'role', 'color'),
    t('card-border', 'var(--line-2)', 'role', 'color'),
    t('field-border', 'var(--line-2)', 'role', 'color'),
    t('input-edge-border', 'var(--line-2)', 'role', 'color'),
    t('button-ghost-border', 'var(--line-2)', 'role', 'color'),
    t('button-danger-border', 'var(--err-border)', 'role', 'color'),
    t('button-ok-border', 'var(--ok-border)', 'role', 'color'),
    t('button-warn-border', 'var(--warn-border)', 'role', 'color'),
    t('line-3', 'oklch(0.860 0.004 70)', 'raw', 'color'),
    t('fg-1', 'oklch(0.990 0.000 0)', 'raw', 'color'),
    t('fg-2', 'oklch(0.915 0.004 75)', 'raw', 'color'),
    t('fg-3', 'oklch(0.820 0.004 75)', 'raw', 'color'),
    t('fg-4', 'oklch(0.670 0.004 72)', 'raw', 'color'),
    t('cta-bg', 'oklch(0.985 0.000 0)', 'raw', 'color'),
    t('cta-fg', 'oklch(0.080 0.000 0)', 'raw', 'color'),
    t('cta-bg-hover', 'oklch(0.935 0.000 0)', 'raw', 'color'),
    t('button-primary-bg-pressed', 'color-mix(in oklch, var(--cta-bg) 88%, var(--bg-0))', 'role', 'color'),
    t('focus', 'oklch(0.840 0.140 245)', 'raw', 'color'),
    ...themeAccent('oklch(0.860 0.150 74)'),
    t('brass-3', 'oklch(0.680 0.115 70)', 'raw', 'color'),
    t('ok', 'oklch(0.830 0.150 152)', 'raw', 'color'),
    t('ok-fg', 'oklch(0.890 0.140 152)', 'raw', 'color'),
    t('warn', 'oklch(0.900 0.160 95)', 'raw', 'color'),
    t('warn-fg', 'oklch(0.930 0.150 95)', 'raw', 'color'),
    t('err', 'oklch(0.770 0.175 24)', 'raw', 'color'),
    t('err-fg', 'oklch(0.830 0.170 24)', 'raw', 'color'),
    t('info', 'oklch(0.830 0.135 238)', 'raw', 'color'),
    t('info-fg', 'oklch(0.880 0.125 238)', 'raw', 'color'),
    t('stalled', 'oklch(0.820 0.140 310)', 'raw', 'color'),
    t('stalled-fg', 'oklch(0.880 0.130 310)', 'raw', 'color'),
    t('scroll-shadow', 'oklch(0 0 0 / 0.55)', 'raw', 'color'),
    t('shadow-1', '0 1px 2px oklch(0 0 0 / 0.45)', 'role', 'shadow'),
    t('shadow-2', '0 6px 18px oklch(0 0 0 / 0.58)', 'role', 'shadow'),
    t('shadow-3', '0 16px 40px oklch(0 0 0 / 0.72)', 'role', 'shadow'),
  ]
  for (let i = 1; i <= 12; i++) {
    const hue = (i - 1) * 30
    out.push(t(`k-${i}`, `oklch(0.820 0.105 ${hue})`, 'raw', 'color'))
  }
  return Object.freeze(out)
})()

const highContrastLightTokens: ReadonlyArray<TokenBase> = (() => {
  const out: TokenBase[] = [
    t('bg-0', 'oklch(0.995 0.000 0)', 'raw', 'color', 'HC light canvas (APCA Lc >= 90)'),
    t('bg-1', 'oklch(0.975 0.000 0)', 'raw', 'color'),
    t('bg-2', 'oklch(0.950 0.000 0)', 'raw', 'color'),
    t('bg-3', 'oklch(0.915 0.000 0)', 'raw', 'color'),
    t('bg-4', 'oklch(0.875 0.000 0)', 'raw', 'color'),
    t('line-1', 'oklch(0.450 0.004 70)', 'raw', 'color'),
    t('line-2', 'oklch(0.280 0.004 70)', 'raw', 'color'),
    t('line-quiet', 'var(--line-1)', 'semantic', 'color'),
    t('selection-border', 'color-mix(in oklab, var(--focus) 78%, var(--line-1))', 'role', 'color'),
    t('card-border', 'var(--line-2)', 'role', 'color'),
    t('field-border', 'var(--line-2)', 'role', 'color'),
    t('input-edge-border', 'var(--line-2)', 'role', 'color'),
    t('button-ghost-border', 'var(--line-2)', 'role', 'color'),
    t('button-danger-border', 'var(--err-border)', 'role', 'color'),
    t('button-ok-border', 'var(--ok-border)', 'role', 'color'),
    t('button-warn-border', 'var(--warn-border)', 'role', 'color'),
    t('line-3', 'oklch(0.160 0.004 70)', 'raw', 'color'),
    t('fg-1', 'oklch(0.100 0.000 0)', 'raw', 'color'),
    t('fg-2', 'oklch(0.200 0.004 70)', 'raw', 'color'),
    t('fg-3', 'oklch(0.320 0.004 70)', 'raw', 'color'),
    t('fg-4', 'oklch(0.460 0.004 70)', 'raw', 'color'),
    t('cta-bg', 'oklch(0.100 0.000 0)', 'raw', 'color'),
    t('cta-fg', 'oklch(0.995 0.000 0)', 'raw', 'color'),
    t('cta-bg-hover', 'oklch(0.200 0.000 0)', 'raw', 'color'),
    t('button-primary-bg-pressed', 'color-mix(in oklch, var(--cta-bg) 74%, var(--bg-0))', 'role', 'color'),
    t('focus', 'oklch(0.400 0.165 245)', 'raw', 'color'),
    ...themeAccent('oklch(0.430 0.145 74)'),
    t('brass-3', 'oklch(0.320 0.100 70)', 'raw', 'color'),
    t('ok', 'oklch(0.380 0.145 152)', 'raw', 'color'),
    t('ok-fg', 'oklch(0.320 0.145 152)', 'raw', 'color'),
    t('warn', 'oklch(0.450 0.155 88)', 'raw', 'color'),
    t('warn-fg', 'oklch(0.380 0.150 86)', 'raw', 'color'),
    t('err', 'oklch(0.420 0.180 24)', 'raw', 'color'),
    t('err-fg', 'oklch(0.360 0.185 24)', 'raw', 'color'),
    t('info', 'oklch(0.390 0.145 238)', 'raw', 'color'),
    t('info-fg', 'oklch(0.330 0.150 238)', 'raw', 'color'),
    t('stalled', 'oklch(0.390 0.145 310)', 'raw', 'color'),
    t('stalled-fg', 'oklch(0.330 0.150 310)', 'raw', 'color'),
    t('scroll-shadow', 'oklch(0.100 0.000 0 / 0.24)', 'raw', 'color'),
    t('shadow-1', '0 1px 2px oklch(0.100 0.000 0 / 0.16)', 'role', 'shadow'),
    t('shadow-2', '0 6px 18px oklch(0.100 0.000 0 / 0.22)', 'role', 'shadow'),
    t('shadow-3', '0 16px 40px oklch(0.100 0.000 0 / 0.30)', 'role', 'shadow'),
  ]
  for (let i = 1; i <= 12; i++) {
    const hue = (i - 1) * 30
    out.push(t(`k-${i}`, `oklch(0.350 0.115 ${hue})`, 'raw', 'color'))
  }
  return Object.freeze(out)
})()

export const themes: ReadonlyArray<Theme> = Object.freeze([
  {
    id: 'light',
    selector: '[data-theme="light"]',
    mode: 'light',
    tokens: lightTokens,
  },
  {
    id: 'high-contrast-dark',
    selector: ':root[data-contrast="high"]',
    media: '(prefers-contrast: more)',
    mode: 'dark',
    tokens: highContrastDarkTokens,
  },
  {
    id: 'high-contrast-light',
    selector: '[data-theme="light"][data-contrast="high"]',
    media: '(prefers-contrast: more)',
    mode: 'light',
    tokens: highContrastLightTokens,
  },
])

export interface TokenSource {
  readonly raw: ReadonlyArray<TokenBase>
  readonly semantic: ReadonlyArray<TokenBase>
  readonly themes: ReadonlyArray<Theme>
}

export const source: TokenSource = Object.freeze({
  raw,
  semantic,
  themes,
})
