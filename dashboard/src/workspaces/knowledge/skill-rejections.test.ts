// @vitest-environment happy-dom
import { cleanup, render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { h } from '../../lib/html'
import { SkillRejections, type SkillRejectionRow } from './skill-rejections'

const show = (rows: readonly SkillRejectionRow[]) => render(h(SkillRejections, { rows })).container

afterEach(cleanup)

describe('Knowledge › Skills the catalog left out', () => {
  it('shows nothing while every Skill is in the list', () => {
    expect(show([]).textContent).toBe('')
  })

  it('names each Skill with what the server said is wrong, or what the kind means', () => {
    const panel = show([
      {
        sourceId: 'workspace', packageId: 'notes', kind: 'DOCUMENT_REJECTED',
        diagnostics: ['SKILL.md name "note" does not match directory "notes"', 'SKILL.md compatibility must not be empty'],
      },
      { sourceId: 'external', packageId: 'notes', kind: 'DOCUMENT_UNREADABLE', diagnostics: [] },
      { sourceId: 'workspace', packageId: null, kind: 'INVALID_PACKAGE_ID', diagnostics: [] },
      { sourceId: 'workspace', packageId: 'newer', kind: 'LICENSE_MISSING' as '%future added value', diagnostics: [] },
    ])
    const details = panel.querySelector('details')!
    expect(details.open).toBe(false)
    details.querySelector('summary')!.click()
    expect(details.open).toBe(true)
    const byLocation = (source: string, folder: string | null) =>
      [...details.querySelectorAll('li')].find(item => {
        const ids = item.querySelectorAll('bdi')
        return ids[0]?.textContent === source && (ids[1]?.textContent ?? null) === folder
      })?.textContent
    expect(byLocation('workspace', 'notes')).toContain('SKILL.md name "note" does not match directory "notes"')
    expect(byLocation('workspace', 'notes')).toContain('SKILL.md compatibility must not be empty')
    expect(byLocation('external', 'notes')).toContain('SKILL.md 파일을 읽지 못했습니다.')
    expect(byLocation('workspace', null)).toContain('폴더 이름이 스킬 이름 규칙에 맞지 않습니다.')
    expect(byLocation('workspace', 'newer')).toContain('알 수 없는 이유입니다.')
  })
})
