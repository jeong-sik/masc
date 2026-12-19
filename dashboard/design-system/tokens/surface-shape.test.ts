// One card shape and one input-field shape for the dashboard (design-system card-* and field-*).
//
// A card shows no border: its own fill (--card-fill, one of the card-bg tokens) sets it off. A box
// inside a card and an input field lay a tint of the ink over what lies beneath (card-inset-bg,
// field-bg), so they differ from their parent by the same step in every theme. A tone is a soft
// fill, or a line on the leading edge. The border is 1px of card-border or field-border, which is
// transparent except in the high-contrast themes. Classes still to move are listed in the PENDING
// sets; each count is pinned, so a migration lowers it and nothing new joins it.

import { resolve } from 'node:path'
import { describe, expect, it } from 'vitest'
import {
  BORDER_COLOR, BORDER_RADIUS, BORDER_WIDTH_OR_STYLE, type Shape,
  classNamesMatching, missingBaseRules, shapeTokens, shapeViolations, stylesheetRules, tokenVar,
} from './css-rules'
import { source } from './source'

// Keeps every stylesheet on this file's module graph, so a CSS-only change
// selects this test under `vitest related`; the body reads the text from disk.
import.meta.glob('../../src/**/*.css', { eager: true })

const TONES = ['err', 'warn', 'ok', 'info', 'brass'] as const
/** A tone line on a card's leading edge. */
const ACCENT: readonly string[] = TONES.map((tone) => `inset ${tokenVar('card-accent-w')} 0 0 0 ${tokenVar(`${tone}-border`)}`)
/** A tone's soft fill. */
const SOFT: readonly string[] = TONES.map((tone) => tokenVar(`${tone}-soft`))
/** A card's own fill, set on the card and read by what paints over it (a sticky bar). */
const CARD_FILL = 'card-fill'
const NOTHING_ELSE: Shape = [
  [/^outline(?:-[a-z]+)?$/, ['none', '0']],
  [/^border-image(?:-[a-z]+)?$/, []],
]

/** Cards: set off by their own fill. */
const CARDS: readonly string[] = ['kp-msg', 'kp-activity-group', 'kp-live-turn-card', 'kp-waiting-group']
const CARD_SHAPE: Shape = [
  [BORDER_RADIUS, [tokenVar('card-radius')]],
  [BORDER_COLOR, []],
  [BORDER_WIDTH_OR_STYLE, [`1px solid ${tokenVar('card-border')}`]],
  [/^background(?:-color)?$/, [tokenVar(CARD_FILL)]],
  [/^--card-fill$/, [tokenVar('card-bg'), tokenVar('card-bg-quiet'), tokenVar('card-bg-raised'), ...SOFT]],
  [/^box-shadow$/, ACCENT],
  ...NOTHING_ELSE,
]

/** Boxes inside a card: the ink tint over the card, or a tone. */
const INSETS: readonly string[] = [
  'kp-block-card', 'kp-block-card--tool', 'kp-block-card--memory', 'kp-block-card--auto',
  'kp-block-card--delegate', 'kp-block-pre', 'kp-tool-subgroup',
]
const INSET_BASES: readonly string[] = ['kp-block-card', 'kp-block-pre', 'kp-tool-subgroup']
const INSET_SHAPE: Shape = [
  [BORDER_RADIUS, [tokenVar('card-inset-radius')]],
  [BORDER_COLOR, []],
  [BORDER_WIDTH_OR_STYLE, [`1px solid ${tokenVar('card-border')}`]],
  [/^background(?:-color)?$/, [tokenVar('card-inset-bg'), ...SOFT]],
  [/^box-shadow$/, ACCENT],
  ...NOTHING_ELSE,
]

/** Input fields: the ink tint over the surface beneath; focus colours the border and shows the ring. */
const FIELDS: readonly string[] = ['kp-textarea']
const FIELD_SHAPE: Shape = [
  [BORDER_RADIUS, [tokenVar('field-radius')]],
  [BORDER_COLOR, [tokenVar('input-border-focus')]],
  [BORDER_WIDTH_OR_STYLE, [`1px solid ${tokenVar('field-border')}`]],
  [/^background(?:-color)?$/, [tokenVar('field-bg'), tokenVar('input-bg-focus')]],
  [/^box-shadow$/, [tokenVar('focus-ring')]],
  ...NOTHING_ELSE,
]

/** Card classes that still draw their own shape. */
const PENDING_CARDS: ReadonlySet<string> = new Set([
  'ap-card', 'ap-inc-card', 'ap-qpeek-card', 'att-card', 'att-video-card', 'att-youtube-card',
  'capprove-card', 'conn-oauth-card', 'ctool-card', 'dpv-card', 'hem-state-card', 'hst-card',
  'kgb-chip-card', 'kn-conflict-card', 'kn-draft-conflict-card', 'kp-card', 'kp-config-card',
  'kp-schedule-card', 'kpt-card', 'kpt-diff-card', 'ln-spot-card', 'masc-card', 'masc-embed-card',
  'media-hotspot-card', 'mg-diff-card', 'pb-keeper-card', 'pb-sig-card', 'pb-stage-card',
  'pb-strip-card', 'pb-walk-card', 'pb-wiz-card', 'pulse-card', 'qo-card', 'rich-code-card',
  'set-change-card', 'set-field-card', 'storage-preset-card', 'up-preview-card',
  'wk-ask-choice-card', 'wka-card',
])
const PENDING_CARDS_COUNT = 40

/** Input-field classes (and their wrappers) that still draw their own shape. */
const PENDING_FIELDS: ReadonlySet<string> = new Set([
  'ap-cmdk-input', 'ap-field', 'ap-input', 'ap-oauth-shot-input', 'ap-select', 'ap-textarea',
  'cc-select', 'ci-field', 'conn-field', 'ct-call-input', 'ct-input', 'kgb-assign-input',
  'kgb-settings-field', 'kn-draft-block-input', 'kn-editor-file-input', 'kn-field',
  'kn-hearth-select', 'kn-import-panel-input', 'kn-input', 'kn-search-input', 'kn-select',
  'kn-textarea', 'kp-hidden-input', 'kp-input', 'kp-ma-conv-select', 'kp-ma-runtime-select',
  'kpt-compare-select', 'mg-search-input', 'pb-dsl-select', 'pb-field', 'pb-group-check-field',
  'pb-logs-select', 'pb-quiet-input', 'pb-select', 'pb-wiz-field', 'pb-wiz-input', 'rp-field',
  'rset-field', 'set-field-input', 'set-field-textarea', 'set-unit-select', 'source-payload-field',
  'spv-search-input', 'storage-field', 'u-select', 'up-select', 'wk-field', 'wk-flex-input',
  'wk-input', 'wk-select', 'wk-textarea',
])
const PENDING_FIELDS_COUNT = 51

const RULES = stylesheetRules(resolve(process.cwd(), 'src'))

const CARD_NAME = /\.([a-z][a-z0-9-]*-card)(?![\w-])/g
const FIELD_NAME = /\.([a-z][a-z0-9-]*-(?:input|textarea|select|field))(?![\w-])/g

describe('one card and one field shape (design-system card-* and field-* tokens)', () => {
  it('names only tokens the design system defines', () => {
    const defined = new Set([...source.raw, ...source.semantic].map((t) => t.name))
    const named = [CARD_SHAPE, INSET_SHAPE, FIELD_SHAPE].flatMap(shapeTokens)
    expect(named.filter((name) => name !== CARD_FILL && !defined.has(name))).toEqual([])
  })

  it('colours the card and field borders in each high-contrast theme', () => {
    const contrast = source.themes.filter((theme) => theme.id.startsWith('high-contrast-'))
    expect(contrast.length).toBe(2)
    for (const theme of contrast) {
      const value = (name: string): string | undefined => theme.tokens.find((t) => t.name === name)?.value
      expect([theme.id, value('card-border'), value('field-border')]).toEqual([theme.id, tokenVar('line-2'), tokenVar('line-2')])
    }
  })

  it('draws every migrated card, inner box and field only from its tokens', () => {
    expect([
      ...shapeViolations(RULES, CARDS, CARD_SHAPE),
      ...shapeViolations(RULES, INSETS, INSET_SHAPE),
      ...shapeViolations(RULES, FIELDS, FIELD_SHAPE),
    ]).toEqual([])
  })

  it('gives every migrated base class a rule of its own that takes its corners and fill', () => {
    expect([
      ...missingBaseRules(RULES, CARDS, 'border-radius', tokenVar('card-radius')),
      ...missingBaseRules(RULES, CARDS, 'background', tokenVar(CARD_FILL)),
      ...missingBaseRules(RULES, INSET_BASES, 'border-radius', tokenVar('card-inset-radius')),
      ...missingBaseRules(RULES, INSET_BASES, 'background', tokenVar('card-inset-bg')),
      ...missingBaseRules(RULES, FIELDS, 'border-radius', tokenVar('field-radius')),
      ...missingBaseRules(RULES, FIELDS, 'background', tokenVar('field-bg')),
    ]).toEqual([])
  })

  it('names every card and field class as migrated or pending, and pins how many are pending', () => {
    const cards = classNamesMatching(RULES, CARD_NAME)
    const migratedCards = new Set([...CARDS, ...INSETS])
    expect([...cards].filter((n) => !migratedCards.has(n) && !PENDING_CARDS.has(n)).sort()).toEqual([])
    expect([...PENDING_CARDS].filter((n) => !cards.has(n)).sort()).toEqual([])
    expect(PENDING_CARDS.size).toBe(PENDING_CARDS_COUNT)

    const fields = classNamesMatching(RULES, FIELD_NAME)
    expect([...fields].filter((n) => !FIELDS.includes(n) && !PENDING_FIELDS.has(n)).sort()).toEqual([])
    expect([...PENDING_FIELDS].filter((n) => !fields.has(n)).sort()).toEqual([])
    expect(PENDING_FIELDS.size).toBe(PENDING_FIELDS_COUNT)
  })
})
