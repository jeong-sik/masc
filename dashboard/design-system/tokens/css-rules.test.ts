import { describe, expect, it } from 'vitest'
import { NO_BORDER, type Shape, rulesFromText, shapeViolations, tokenVar } from './css-rules'

const SHAPE: Shape = [
  [/^(?:height|line-height)$/, [tokenVar('chip-h')]],
  [/^padding$/, ['0', `0 ${tokenVar('chip-pad-x')}`]],
  [/^border-radius$/, [tokenVar('chip-radius')]],
  [/^border$/, NO_BORDER],
  [/^font-family$/, [tokenVar('chip-font-family')]],
  [/^box-shadow$/, [/^inset var\(--card-accent-w\) 0 0 0 var\(--[a-z]+-border\)$/]],
]

describe('stylesheet rule reader', () => {
  it('reads nesting, @layer and @supports, top-level statements, :has() :is() :not(), strings and !important', () => {
    const rules = rulesFromText(
      [
        '@import "x.css";',
        '.kp-pill { height: 30px; &:hover { border-radius: 4px } }',
        '.row > .kp-pill:has(> .icon) { padding: var(--chip-pad-x) }',
        ':is(.kp-pill, .x) { font-family: var(--font-mono) !important }',
        '.kp-pill::before { height: 6px; content: "{;}" }',
        '.kp-pill { background: url("data:image/svg+xml;utf8,<svg/>") }',
        '@media (width < 1px) { .a { .kp-pill { line-height: 1 } } }',
        '.kp-pill { box-shadow: inset var(--card-accent-w) 0 0 0 var(--err-border) }',
        '.kp-pill { box-shadow: 0 0 0 1px var(--line-1) }',
        '.row:not(.kp-pill) { height: 9px }',
        '.kp-pill:not(.x) { height: 8px }',
        '@layer base { .kp-pill { height: 7px } }',
        '@supports (display: grid) { .kp-pill { height: 5px } }',
      ].join('\n'),
      'fixture.css',
    )
    expect(shapeViolations(rules, ['kp-pill'], SHAPE)).toEqual([
      'fixture.css: .kp-pill:hover { border-radius: 4px }',
      'fixture.css: .kp-pill { height: 30px }',
      'fixture.css: .row > .kp-pill:has(> .icon) { padding: var(--chip-pad-x) }',
      'fixture.css: :is(.kp-pill, .x) { font-family: var(--font-mono) }',
      'fixture.css: .a .kp-pill { line-height: 1 }',
      'fixture.css: .kp-pill { box-shadow: 0 0 0 1px var(--line-1) }',
      'fixture.css: .kp-pill:not(.x) { height: 8px }',
      'fixture.css: .kp-pill { height: 7px }',
      'fixture.css: .kp-pill { height: 5px }',
    ])
  })
})
