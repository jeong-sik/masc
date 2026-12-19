// One chip shape for the dashboard (design-system chip-* tokens).
//
// A chip draws its shape only from the chip tokens: its height, padding, corners, border and
// face. Classes still to move are listed in PENDING; a migration removes a name from PENDING
// and lowers PENDING_CEILING, and a new chip class starts drawn from the tokens.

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

/** Chip classes drawn from the chip tokens. */
const CHIPS: readonly string[] = ['kp-pill', 'pulse-pill', 'kp-status-label']

/** Chip classes that still draw their own shape. */
const PENDING: ReadonlySet<string> = new Set([
  'ap-badge', 'ap-fast-pill', 'ap-feedback-badge', 'ap-mobile-badge', 'ap-otab-badge', 'ap-pill',
  'ap-rail-badge', 'ap-subtab-badge', 'att-audio-badge', 'att-card-badge', 'att-chip',
  'chat-preview-tag', 'conn-oauth-keeper-chip', 'dpv-format-badge', 'hem-format-badge',
  'hst-badge', 'kb-chip', 'kgb-chip', 'kgb-member-pill', 'kn-badge', 'kn-chip', 'kn-doc-tab-badge',
  'kn-draft-export-chip', 'kn-react-pill', 'kn-status-pill', 'kp-addon-chip', 'kp-channel-chip',
  'kp-identity-chip', 'kp-queue-meta-pill', 'kp-queue-more-badge', 'kp-queue-next-tag',
  'kp-shared-badge', 'kp-turn-cache-pill', 'kpt-badge', 'kpt-filter-pill', 'kpt-turn-chip',
  'kst-badge', 'kst-exit-pill', 'kst-status-pill', 'ln-pill', 'masc-badge', 'masc-embed-badge',
  'mg-cat-chip', 'mg-node-badge', 'mg-node-tag', 'pb-cable-tag', 'pb-custom-badge', 'pb-flow-chip',
  'pb-goal-tag', 'pb-lock-tag', 'pb-more-chip', 'pb-pop-badge', 'pb-unsaved-tag', 'pb-wh-badge',
  'pb-wh-proto-chip', 'pb-wh-proto-tag', 'pb-wiz-tunnel-badge', 'pb-wt-pill', 'pb-wt-tag',
  'qo-meta-chip', 'qo-pill', 'qo-wchip', 'rack-wh-chip', 'rack-wh-pill', 'rich-code-badge',
  'rich-synth-badge', 'rp-chip', 'rt-cap-chip', 'sbx-pill', 'set-pill', 'storage-account-pill',
  'storage-keeper-chip', 'udiff-stat-badge', 'up-accent-chip', 'up-preview-chip',
  'uplot-brush-pill', 'uplot-zoom-pill', 'v2-sandbox-keeper-chip', 'v2-sync-pill', 'wk-badge',
  'wk-chip', 'wk-status-pill',
])
const PENDING_CEILING = 82

/**
 * The only values a chip may give its shape. A chip has no border to color, and the `font`
 * shorthand hides which face and size it sets.
 */
const CHIP_SHAPE: Shape = [
  [/^(?:(?:min-|max-)?(?:height|block-size)|line-height)$/, [tokenVar('chip-h')]],
  [/^padding$/, ['0', `0 ${tokenVar('chip-pad-x')}`]],
  [/^padding-(?:inline(?:-start|-end)?|left|right)$/, ['0', tokenVar('chip-pad-x')]],
  [/^padding-(?:block(?:-start|-end)?|top|bottom)$/, ['0']],
  [BORDER_RADIUS, [tokenVar('chip-radius')]],
  [BORDER_COLOR, []],
  [BORDER_WIDTH_OR_STYLE, NO_BORDER],
  [/^font$/, []],
  [/^font-family$/, [tokenVar('chip-font-family')]],
  [/^font-size$/, [tokenVar('chip-font-size')]],
  [/^font-weight$/, [tokenVar('chip-font-weight')]],
]

const RULES = stylesheetRules(resolve(process.cwd(), 'src'))

const CHIP_NAME = /\.((?:[a-z][a-z0-9-]*)?(?:pill|chip|badge|tag))(?![\w-])/g

describe('one chip shape (design-system chip-* tokens)', () => {
  it('names only chip tokens the design system defines', () => {
    const defined = new Set([...source.raw, ...source.semantic].map((t) => t.name))
    expect(shapeTokens(CHIP_SHAPE).filter((name) => !defined.has(name))).toEqual([])
  })

  it('draws every migrated chip only from the chip tokens', () => {
    expect(shapeViolations(RULES, CHIPS, CHIP_SHAPE)).toEqual([])
  })

  it('gives every migrated chip a base rule of its own that takes the chip height and corners', () => {
    expect(missingBaseRules(RULES, CHIPS, 'height', tokenVar('chip-h'))).toEqual([])
    expect(missingBaseRules(RULES, CHIPS, 'border-radius', tokenVar('chip-radius'))).toEqual([])
  })

  it('names every chip class in the stylesheets as migrated or pending, and pending only shrinks', () => {
    const found = classNamesMatching(RULES, CHIP_NAME)
    expect([...found].filter((name) => !CHIPS.includes(name) && !PENDING.has(name)).sort()).toEqual([])
    expect([...PENDING].filter((name) => !found.has(name)).sort()).toEqual([])
    expect(PENDING.size).toBeLessThanOrEqual(PENDING_CEILING)
  })
})
