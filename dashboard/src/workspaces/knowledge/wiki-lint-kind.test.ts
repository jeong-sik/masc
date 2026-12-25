import { describe, expect, it } from 'vitest'
import { wikiLintCountLabel, wikiLintCountTone, wikiLintKindLabel, wikiLintKindTone } from './wiki-lint-kind'

describe('wiki lint names', () => {
  it('names an unknown kind or count by its wire name', () => {
    expect(wikiLintKindLabel('kind_from_a_newer_server')).toBe('kind_from_a_newer_server')
    expect(wikiLintCountLabel('toString')).toBe('toString')
  })

  it('classifies informational diagnostics and candidates separately from warnings', () => {
    expect(wikiLintKindTone('unsupported_link')).toBe('info')
    expect(wikiLintKindTone('orphan_unconfirmed')).toBe('info')
    expect(wikiLintCountTone('orphan_unconfirmed')).toBe('info')
    expect(wikiLintCountTone('duplicate_title_candidates')).toBe('info')
    expect(wikiLintKindTone('broken_link')).toBe('warn')
    expect(wikiLintCountTone('orphan')).toBe('warn')
    expect(wikiLintKindTone('kind_from_a_newer_server')).toBe('warn')
  })
})
