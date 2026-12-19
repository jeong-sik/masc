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
  BORDER_COLOR, BORDER_RADIUS, BORDER_WIDTH_OR_STYLE, NO_BORDER, type Shape,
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
const FIELDS: readonly string[] = ['kp-textarea', 'ap-input', 'ap-select', 'ap-textarea']
const FIELD_SHAPE: Shape = [
  [BORDER_RADIUS, [tokenVar('field-radius')]],
  [BORDER_COLOR, [tokenVar('input-border-focus')]],
  [BORDER_WIDTH_OR_STYLE, [`1px solid ${tokenVar('field-border')}`]],
  [/^background(?:-color)?$/, [tokenVar('field-bg'), tokenVar('field-bg-hover'), tokenVar('input-bg-focus')]],
  [/^box-shadow$/, [tokenVar('focus-ring')]],
  ...NOTHING_ELSE,
]

/** The shared ghost button: a tint of the ink, or a tone's fill; its border is a transparent 1px. */
const BUTTONS: readonly string[] = ['btn-ghost']
const BUTTON_SHAPE: Shape = [
  [BORDER_RADIUS, [tokenVar('button-radius')]],
  [BORDER_COLOR, [tokenVar('button-ghost-border')]],
  [BORDER_WIDTH_OR_STYLE, ['1px solid transparent', ...NO_BORDER]],
  [/^background(?:-color)?$/, [
    tokenVar('button-ghost-bg'), tokenVar('button-ghost-bg-hover'), tokenVar('button-ghost-bg-pressed'),
    tokenVar('button-danger-bg'), tokenVar('button-danger-bg-hover'), 'transparent',
  ]],
  [/^box-shadow$/, ['none']],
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
  'ap-cmdk-input', 'ap-field', 'ap-oauth-shot-input', 'cc-select', 'ci-field', 'conn-field',
  'ct-call-input', 'ct-input', 'kgb-assign-input', 'kgb-settings-field', 'kn-draft-block-input',
  'kn-editor-file-input', 'kn-field', 'kn-hearth-select', 'kn-import-panel-input', 'kn-input',
  'kn-search-input', 'kn-select', 'kn-textarea', 'kp-hidden-input', 'kp-input',
  'kp-ma-conv-select', 'kp-ma-runtime-select', 'kpt-compare-select', 'mg-search-input',
  'pb-dsl-select', 'pb-field', 'pb-group-check-field', 'pb-logs-select', 'pb-quiet-input',
  'pb-select', 'pb-wiz-field', 'pb-wiz-input', 'rp-field', 'rset-field', 'set-field-input',
  'set-field-textarea', 'set-unit-select', 'source-payload-field', 'spv-search-input',
  'storage-field', 'u-select', 'up-select', 'wk-field', 'wk-flex-input', 'wk-input', 'wk-select',
  'wk-textarea',
])
const PENDING_FIELDS_COUNT = 48

const RULES = stylesheetRules(resolve(process.cwd(), 'src'))

// On mobile (#60936/#60937), tool calls inside an opened activity group or turn subgroup render
// as hairline-parted rows rather than nested boxes. Keep those exact rules out of INSET_SHAPE and
// lock their declarations separately so no other rule inherits this exemption.
const MOBILE_TOOL_ROW_SELECTOR =
  '.ap-shell[data-mobile="true"] .kp-chat-list :is(.kp-activity-group, .kp-tool-subgroup) .kp-hierarchy-rail > .kp-block-card--tool'
const MOBILE_TOOL_SUBGROUP_ROW_SELECTOR =
  '.ap-shell[data-mobile="true"] .kp-chat-list .kp-tool-subgroup .kp-hierarchy-rail > .kp-block-card--tool'
const MOBILE_TOOL_ROW_SELECTORS: ReadonlySet<string> = new Set([
  MOBILE_TOOL_ROW_SELECTOR,
  `${MOBILE_TOOL_ROW_SELECTOR}:last-child`,
  MOBILE_TOOL_SUBGROUP_ROW_SELECTOR,
])
const MOBILE_TOOL_ROW_SHAPE: Shape = [
  [BORDER_RADIUS, ['0']],
  [BORDER_COLOR, [tokenVar('line-1')]],
  [BORDER_WIDTH_OR_STYLE, ['0 0 1px', '0']],
  [/^background(?:-color)?$/, ['transparent']],
  [/^--subbar-box$/, ['transparent']],
  [/^--subbar-underlay$/, [tokenVar('card-inset-bg')]],
  [/^box-shadow$/, ACCENT],
  ...NOTHING_ELSE,
]
const INSET_BOX_RULES = RULES.filter(
  (rule) => !(rule.file === 'workspaces/keepers/keepers.css' && MOBILE_TOOL_ROW_SELECTORS.has(rule.selector)),
)
const MOBILE_TOOL_ROW_RULES = RULES.filter(
  (rule) => rule.file === 'workspaces/keepers/keepers.css' && MOBILE_TOOL_ROW_SELECTORS.has(rule.selector),
)

const CARD_NAME = /\.([a-z][a-z0-9-]*-card)(?![\w-])/g
const FIELD_NAME = /\.([a-z][a-z0-9-]*-(?:input|textarea|select|field))(?![\w-])/g

describe('one card and one field shape (design-system card-* and field-* tokens)', () => {
  it('names only tokens the design system defines', () => {
    const defined = new Set([...source.raw, ...source.semantic].map((t) => t.name))
    const named = [CARD_SHAPE, INSET_SHAPE, FIELD_SHAPE, BUTTON_SHAPE].flatMap(shapeTokens)
    expect(named.filter((name) => name !== CARD_FILL && !defined.has(name))).toEqual([])
  })

  it('colours the card, field and ghost button borders in each high-contrast theme', () => {
    const contrast = source.themes.filter((theme) => theme.id.startsWith('high-contrast-'))
    expect(contrast.length).toBe(2)
    for (const theme of contrast) {
      const value = (name: string): string | undefined => theme.tokens.find((t) => t.name === name)?.value
      expect([theme.id, value('card-border'), value('field-border'), value('button-ghost-border')])
        .toEqual([theme.id, tokenVar('line-2'), tokenVar('line-2'), tokenVar('line-2')])
    }
  })

  it('draws every migrated card, inner box and field only from its tokens', () => {
    expect([
      ...shapeViolations(RULES, CARDS, CARD_SHAPE),
      ...shapeViolations(INSET_BOX_RULES, INSETS, INSET_SHAPE),
      ...shapeViolations(MOBILE_TOOL_ROW_RULES, ['kp-block-card--tool'], MOBILE_TOOL_ROW_SHAPE),
      ...shapeViolations(RULES, FIELDS, FIELD_SHAPE),
      ...shapeViolations(RULES, BUTTONS, BUTTON_SHAPE),
    ]).toEqual([])
    expect(MOBILE_TOOL_ROW_RULES.map((rule) => rule.selector).sort()).toEqual([...MOBILE_TOOL_ROW_SELECTORS].sort())
  })

  it('keeps every button border token transparent, so a button shows by its fill', () => {
    const borders = source.semantic.filter((t) => /^button-[a-z]+-border$/.test(t.name))
    expect(borders.length).toBeGreaterThan(0)
    expect(borders.filter((t) => t.value !== 'transparent').map((t) => `${t.name}: ${t.value}`)).toEqual([])
  })

  it('gives every migrated base class a rule of its own that takes its corners and fill', () => {
    expect([
      ...missingBaseRules(RULES, CARDS, 'border-radius', tokenVar('card-radius')),
      ...missingBaseRules(RULES, CARDS, 'background', tokenVar(CARD_FILL)),
      ...missingBaseRules(RULES, INSET_BASES, 'border-radius', tokenVar('card-inset-radius')),
      ...missingBaseRules(RULES, INSET_BASES, 'background', tokenVar('card-inset-bg')),
      ...missingBaseRules(RULES, FIELDS, 'border-radius', tokenVar('field-radius')),
      ...missingBaseRules(RULES, ['kp-textarea', 'ap-input'], 'background', tokenVar('field-bg')),
      // A select draws its chevron as a background image, so its fill is the colour alone.
      ...missingBaseRules(RULES, ['ap-select', 'ap-textarea'], 'background-color', tokenVar('field-bg')),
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

  it('matches the mobile sticky tool subbar layers across inset-box and hairline-row paths', () => {
    expect(missingBaseRules(RULES, ['kp-activity-single'], '--card-fill', 'transparent')).toEqual([])
    expect(missingBaseRules(RULES, ['kp-activity-group'], '--card-fill', tokenVar('card-bg-quiet'))).toEqual([])
    expect(missingBaseRules(RULES, ['kp-msg'], '--card-fill', tokenVar('card-bg'))).toEqual([])
    expect(missingBaseRules(RULES, ['kp-tool-subgroup'], '--subbar-underlay', tokenVar('card-inset-bg'))).toEqual([])
    expect(missingBaseRules(
      RULES,
      ['kp-block-card', 'kp-msg', 'kp-activity-group', 'kp-activity-single', 'kp-live-turn-card', 'kp-waiting-group'],
      '--subbar-underlay',
      'transparent',
    )).toEqual([])

    const declarationsFor = (selector: string, property: string): string[] =>
      MOBILE_TOOL_ROW_RULES
        .filter((rule) => rule.selector === selector)
        .flatMap((rule) => rule.declarations.filter(([p]) => p === property).map(([, v]) => v))
    expect(declarationsFor(MOBILE_TOOL_ROW_SELECTOR, '--subbar-box')).toEqual(['transparent'])
    expect(declarationsFor(MOBILE_TOOL_SUBGROUP_ROW_SELECTOR, '--subbar-underlay')).toEqual([tokenVar('card-inset-bg')])

    const subbarRules = RULES.filter(
      (rule) => rule.selector === '.ap-shell[data-mobile="true"] .kp-chat-list .kp-block-subbar',
    )
    const backgrounds = subbarRules.flatMap((rule) =>
      rule.declarations
        .filter(([property]) => property === 'background' || property === 'background-color')
        .map(([, value]) => value.replace(/\s+/g, ' ').trim()),
    )
    expect(backgrounds).toEqual([
      [
        `linear-gradient(var(--subbar-box, ${tokenVar('card-inset-bg')}), var(--subbar-box, ${tokenVar('card-inset-bg')}))`,
        `linear-gradient(var(--subbar-underlay, transparent), var(--subbar-underlay, transparent))`,
        `linear-gradient(var(--card-fill, ${tokenVar('card-bg')}), var(--card-fill, ${tokenVar('card-bg')}))`,
        tokenVar('bg-0'),
      ].join(', '),
    ])
  })
})
