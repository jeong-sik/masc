// @vitest-environment happy-dom
import { cleanup, render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { h } from '../../lib/html'
import { SkillRejections, type SkillRejectionRow } from './skill-rejections'

const show = (rows: readonly SkillRejectionRow[]) => render(h(SkillRejections, { rows })).container

afterEach(cleanup)

describe('Observability › Skills the catalog left out', () => {
  it('shows nothing while every Skill is in the list', () => {
    expect(show([]).textContent).toBe('')
  })

  it('names each Skill with what the server said is wrong, or what the kind means', () => {
    const items = [...show([
      {
        sourceId: 'workspace', packageId: 'notes', kind: 'DOCUMENT_REJECTED',
        diagnostics: ['SKILL.md name "note" does not match directory "notes"', 'SKILL.md compatibility must not be empty'],
      },
      { sourceId: 'workspace', packageId: 'locked', kind: 'DOCUMENT_UNREADABLE', diagnostics: [] },
      { sourceId: 'workspace', packageId: null, kind: 'INVALID_PACKAGE_ID', diagnostics: [] },
      { sourceId: 'workspace', packageId: 'newer', kind: 'LICENSE_MISSING' as '%future added value', diagnostics: [] },
    ]).querySelectorAll('li')].map((item) => item.textContent)
    expect(items).toEqual([
      'notes · SKILL.md name "note" does not match directory "notes" · SKILL.md compatibility must not be empty',
      'locked · SKILL.md 파일을 읽지 못했습니다.',
      'workspace · 폴더 이름이 스킬 이름 규칙에 맞지 않습니다.',
      'newer · 알 수 없는 이유입니다. 페이지를 새로고침하세요.',
    ])
  })
})
