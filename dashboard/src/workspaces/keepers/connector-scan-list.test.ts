// @vitest-environment jsdom
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { subjectKey, type FeedSubject } from './connector-feed-model'
import { Subjects } from './connector-feed-parts'
import type { ConnectorItem } from './connector-model'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'
import { isScannableList, statusVisual } from './connector-scan-list'

const site = 'https://studio.atlassian.net'
const profile = 'https://avatar-management--avatars.us-west-2.prod.public.atl-paas.net/u/1'

function decodeList(tool: string, payload: unknown, input?: unknown) {
  const result = connectorResult(tool, JSON.stringify(payload), input)
  if (result?.kind !== 'list') throw new Error('expected list result for ' + tool)
  return result
}

describe('Connector 1-line scan rows and Feed subjects', () => {
  afterEach(cleanup)

  it('renders 11-item Jira JQL search as 8 scan rows with pagination, status filtering, inline detail, portraits, and mode switches', () => {
    const jiraRow = (
      key: string,
      summary: string,
      type: string,
      status: string,
      cat: string,
      extra: Record<string, unknown> = {},
    ) => ({
      key,
      webUrl: `${site}/browse/${key}`,
      fields: {
        summary,
        issuetype: { name: type },
        status: { name: status, statusCategory: { key: cat } },
        assignee: { displayName: '션', avatarUrls: { '48x48': profile } },
        priority: { name: 'High' },
        updated: '2026-12-28T09:00:00Z',
        ...extra,
      },
    })
    const issues = [
      jiraRow('PK-44879', '[BE][Chatbot] planner 모델 교체', '개선', 'Closed', 'done'),
      jiraRow('PK-44811', '가짜 PDF 변환 워커 정체', 'Bug', 'Closed', 'done', {
        priority: { name: 'Highest' },
        labels: ['worker', 'pdf'],
        description: { type: 'doc', content: [{ type: 'paragraph', content: [{ type: 'text', text: '매직 바이트 사전 검사' }] }] },
        comment: {
          total: 3,
          comments: [{ author: { displayName: '션' }, body: '단위 테스트 추가 완료' }],
        },
      }),
      jiraRow('PK-44674', '추천 칩 BE 응답 제공', '개선', 'Closed', 'done'),
      jiraRow('PK-44642', 'Kage 이관 키 보정', 'Task', 'Closed', 'done'),
      jiraRow('PK-44610', '1월 시즌 키워드 반영', 'Story', 'Closed', 'done'),
      jiraRow('PK-44599', '신규 모델 레지스트리 등록', '개선', 'Closed', 'done'),
      jiraRow('PK-44549', '입소서류 요청 삭제 후 500 수정', 'Bug', 'Closed', 'done'),
      jiraRow('PK-42444', '입소서류 1회용 토큰 강화', '보안', 'Closed', 'done'),
      jiraRow('PK-43222', '방과후학교 총 교육 시간 표시', 'Task', 'Resolved', 'done'),
      jiraRow('PK-44666', '교사 출퇴근 태그 프로모션 팝업', 'Story', 'In Progress', 'indeterminate'),
      jiraRow('PK-44890', '메시지 API v1_2 권한 경계 정리', 'Task', 'Open', 'new'),
    ]
    const result = decodeList('atlassian_searchJiraIssuesUsingJql', { issues })
    const view = render(html`<${ConnectorOutput} result=${result} inTimeline=${true}><pre>원문</pre><//>`)

    // Defaults to scan mode with 8 rows, aligned breakdown tones, and focus-preserving expansion.
    expect(view.getByRole('radio', { name: '목록' }).getAttribute('aria-checked')).toBe('true')
    expect(view.container.querySelectorAll('.cr-scan-item')).toHaveLength(8)
    const breakdownTone = (status: string) =>
      view.getByRole('button', { name: new RegExp(`“${status}” \\d+건 표로 보기`) }).getAttribute('data-tone')
    expect(breakdownTone('Closed')).toBe('ok')
    expect(breakdownTone('Resolved')).toBe('ok')
    expect(breakdownTone('In Progress')).toBe('active')
    expect(breakdownTone('Open')).toBe('quiet')
    fireEvent.click(view.getByRole('button', { name: '나머지 3건 보기' }))
    expect(view.container.querySelectorAll('.cr-scan-item')).toHaveLength(11)
    expect(document.activeElement?.getAttribute('aria-label')).toContain('PK-43222')
    fireEvent.click(view.getByRole('button', { name: '접기' }))
    expect(view.container.querySelectorAll('.cr-scan-item')).toHaveLength(8)
    expect(document.activeElement?.textContent).toBe('나머지 3건 보기')
    fireEvent.click(view.getByRole('button', { name: '나머지 3건 보기' }))
    expect(view.container.querySelectorAll('.cr-scan-item')).toHaveLength(11)

    // Monospace code separation, no redundant scope pill on single-project list, and stripped title prefix.
    const firstRow = view.container.querySelector('.cr-scan-item')!
    expect(firstRow.querySelector('.cr-scan-code')?.textContent).toBe('PK-44879')
    expect(firstRow.querySelector('.cr-scan-scope')).toBeNull()
    expect(firstRow.querySelector('.cr-scan-title')?.textContent).toBe('[BE][Chatbot] planner 모델 교체')

    // Distinct issue type marks.
    const types = new Set([...view.container.querySelectorAll('.cr-scan-type')].map(el => el.getAttribute('data-type')))
    expect(types.has('bug')).toBe(true)
    expect(types.has('task')).toBe(true)
    expect(types.has('story')).toBe(true)
    expect(types.has('default')).toBe(true)

    // Distinct status pills with no dropdown chevrons.
    const pills = [...view.container.querySelectorAll<HTMLElement>('.cr-status-pill')]
    const pillCat = (label: string) => pills.find(el => el.textContent?.trim() === label)?.getAttribute('data-cat')
    expect(pillCat('Closed')).toBe('done')
    expect(pillCat('Resolved')).toBe('done')
    expect(pillCat('In Progress')).toBe('progress')
    expect(pillCat('Open')).toBe('open')
    for (const pill of pills) {
      expect(pill.querySelector('[data-icon], svg')).toBeTruthy()
      expect(pill.querySelector('[data-icon*="Chevron"], .lucide-chevron-down')).toBeNull()
      expect(pill.textContent).not.toMatch(/[⌄▾]/)
    }

    // Status pill filters in-place and clear restores all items.
    fireEvent.click(view.getAllByRole('button', { name: 'Closed' })[0]!)
    expect(view.container.querySelector('.cr-scan-filter')?.textContent).toContain('상태 · “Closed” · 8건')
    expect(view.container.querySelectorAll('.cr-scan-item')).toHaveLength(8)
    fireEvent.click(view.getByRole('button', { name: '필터 해제' }))
    expect(view.container.querySelectorAll('.cr-scan-item')).toHaveLength(8)

    // Row toggle opens inline ADF body, metadata, Jira comments, tags, and external link.
    fireEvent.click(view.getByRole('button', { name: /PK-44811 .* 여기서 보기/ }))
    const detail = view.container.querySelector<HTMLElement>('.cr-scan-detail')!
    expect(within(detail).getByText('매직 바이트 사전 검사')).toBeTruthy()
    expect(detail.querySelector('dl')?.textContent).toContain('Highest')
    expect(within(detail).getByRole('region', { name: '이슈 댓글' }).textContent).toContain('단위 테스트 추가 완료')
    expect(within(detail).getByRole('region', { name: '이슈 댓글' }).textContent).toContain('전체 3개 중')
    expect(within(detail).getByText('worker')).toBeTruthy()
    expect(within(detail).getByRole('link', { name: /Atlassian에서 열기/ }).getAttribute('href'))
      .toBe(`${site}/browse/PK-44811`)

    // Opt-in portrait photo toggle works cleanly inside scan rows.
    expect(view.container.querySelector('img.cr-avatar')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '프로필 사진 보기' }))
    const avatarImg = view.container.querySelector<HTMLImageElement>('img.cr-avatar')
    expect(avatarImg?.src).toBe(profile)
    expect(avatarImg?.getAttribute('referrerpolicy')).toBe('no-referrer')
    fireEvent.click(view.getByRole('button', { name: '사진 숨기기' }))
    expect(view.container.querySelector('img.cr-avatar')).toBeNull()

    // Mode switching to cards, table (with semantic status pills), chart, and back to scan works.
    fireEvent.click(view.getByRole('radio', { name: '카드' }))
    expect(view.container.querySelector('.ca-row')).toBeTruthy()
    expect(view.container.querySelector('.cr-scan-card')).toBeNull()
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    const table = view.getByRole('table')
    const tableCats = new Set([...table.querySelectorAll('.cr-status-pill')].map(el => el.getAttribute('data-cat')))
    expect(tableCats).toEqual(new Set(['done', 'progress', 'open']))
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    expect(view.container.querySelector('.connector-bars')).toBeTruthy()
    fireEvent.click(view.getByRole('radio', { name: '목록' }))
    expect(view.container.querySelector('.cr-scan-card')).toBeTruthy()
  })

  it('keeps Jira labels separate from workflow state through grouping and filtering', () => {
    const issue = (id: number, name: string, key?: string) => ({
      key: 'PK-' + id, fields: { summary: 'item ' + id,
        status: { name, statusCategory: { key, name: 'Done' } } },
    })
    const result = decodeList('atlassian_searchJiraIssuesUsingJql', { issues: [
      issue(1, 'QA', 'done'), issue(2, 'QA', 'indeterminate'), issue(3, 'Review', 'indeterminate'),
      issue(4, '검토', 'indeterminate'), issue(5, '자체 검수', 'indeterminate'), issue(6, 'Closed', 'new'),
      issue(7, 'Approved'), issue(8, 'Done', 'custom'),
    ] })
    const view = render(html`<${ConnectorOutput} result=${result} inTimeline=${true}><pre>원문</pre><//>`)
    const states = () => [...view.container.querySelectorAll('.cr-status-pill')].map(pill => pill.getAttribute('data-cat'))
    expect(states()).toEqual(['done', 'progress', 'progress', 'progress', 'progress', 'open', 'unknown', 'unknown'])
    expect(view.getByRole('button', { name: 'Approved' }).getAttribute('aria-description')).toBe('Jira 분류 미확인')
    const mixed = view.getByRole('button', { name: '“QA” 2건 표로 보기' })
    expect(mixed.getAttribute('data-tone')).toBe('quiet')
    expect(view.getByRole('button', { name: '“Review” 1건 표로 보기' }).getAttribute('data-tone')).toBe('active')
    fireEvent.click(mixed)
    expect(view.getByRole('table')).toBeTruthy()
    expect(states().sort()).toEqual(['done', 'progress'])
  })

  it('keeps GitHub issue details with their repository across reorder and status filtering', () => {
    const first = {
      number: 12, title: 'First repository', state: 'open',
      html_url: 'https://github.com/example/first/issues/12',
    }
    const second = {
      number: 12, title: 'Second repository', state: 'closed',
      html_url: 'https://github.com/example/second/issues/12',
    }
    const output = (items: readonly (typeof first)[]) => {
      const result = decodeList('github_search_issues', { items })
      return html`<${ConnectorOutput} result=${result} inTimeline=${true}><pre>원문</pre><//>`
    }
    const view = render(output([first, second]))
    expect([...view.container.querySelectorAll('.cr-scan-scope')].map(el => el.textContent))
      .toEqual(['example/first', 'example/second'])
    expect(view.getByRole('button', { name: /example\/first · #12 · First repository.*여기서 보기/ })).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: /First repository.*여기서 보기/ }))
    view.rerender(output([second, first]))
    expect(view.getByRole('button', { name: /First repository.*접기/ }).getAttribute('aria-expanded')).toBe('true')
    expect(view.getByRole('link', { name: /First repository.*GitHub에서 열기/ }).getAttribute('href'))
      .toBe(first.html_url)
    expect(view.getByRole('button', { name: /Second repository.*여기서 보기/ }).getAttribute('aria-expanded')).toBe('false')

    // Filtering keeps the repository scope badge visible and moves the second issue into the first slot.
    view.rerender(output([first, second]))
    fireEvent.click(view.getByRole('button', { name: 'closed' }))
    expect(view.queryByRole('button', { name: /First repository/ })).toBeNull()
    expect(view.container.querySelector('.cr-scan-scope')?.textContent).toBe('example/second')
    expect(view.getByRole('button', { name: /Second repository.*여기서 보기/ }).getAttribute('aria-expanded')).toBe('false')
    expect(view.queryByRole('link', { name: /GitHub에서 열기/ })).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '필터 해제' }))
    expect(view.container.querySelectorAll('.cr-scan-item')).toHaveLength(2)
    expect(view.container.querySelector('.cr-scan-detail')).toBeNull()
  })

  it('renders GitHub multi-PR lists with diff stats, status pills, inline branch details, and card switch', () => {
    const prs = [
      {
        number: 64186, title: 'refactor: extract python programs', state: 'closed', merged: true,
        additions: 1298, deletions: 1204, head: { ref: 'refactor/files' }, base: { ref: 'main' },
        html_url: 'https://github.com/jeong-sik/masc/pull/64186', user: { login: 'jeong-sik' },
      },
      {
        number: 64245, title: 'fix(board): keep reader address', state: 'open', draft: true,
        additions: 84, deletions: 12, head: { ref: 'fix/board' }, base: { ref: 'main' },
        html_url: 'https://github.com/jeong-sik/masc/pull/64245', user: { login: 'jeong-sik' },
      },
      {
        number: 64072, title: 'feat(settings): saved setups page', state: 'open',
        additions: 289, deletions: 194, head: { ref: 'feat/settings' }, base: { ref: 'main' },
        html_url: 'https://github.com/jeong-sik/masc/pull/64072', user: { login: 'jeong-sik' },
      },
      {
        number: 64099, title: 'chore: superseded experiment', state: 'closed', merged: false,
        additions: 12, deletions: 8, head: { ref: 'chore/old' }, base: { ref: 'main' },
        html_url: 'https://github.com/jeong-sik/masc/pull/64099', user: { login: 'jeong-sik' },
      },
    ]
    const result = decodeList('github_list_pull_requests', prs)
    const view = render(html`<${ConnectorOutput} result=${result} inTimeline=${true}><pre>원문</pre><//>`)

    expect(view.getByText('#64186')).toBeTruthy()
    expect(view.container.querySelector('.cr-scan-scope')).toBeNull()
    expect(view.getByText('+1298')).toBeTruthy()
    expect(view.getByText('−1204')).toBeTruthy()
    const pills = [...view.container.querySelectorAll<HTMLElement>('.cr-status-pill')]
    expect(pills.map(p => [p.textContent?.trim(), p.getAttribute('data-cat')])).toEqual([
      ['merged', 'merged'],
      ['draft', 'open'],
      ['open', 'open'],
      ['closed', 'closed'],
    ])
    expect(pills[3]!.querySelector('[data-icon="CircleX"], svg')).toBeTruthy()

    fireEvent.click(view.getByRole('radio', { name: '표' }))
    const tableClosed = [...view.getByRole('table').querySelectorAll<HTMLElement>('.cr-status-pill')]
      .find(el => el.textContent?.trim() === 'closed')
    expect(tableClosed?.getAttribute('data-cat')).toBe('closed')
    expect(tableClosed?.getAttribute('title')).toBe('closed')
    fireEvent.click(view.getByRole('radio', { name: '목록' }))

    fireEvent.click(view.getByRole('button', { name: /#64186 .* 여기서 보기/ }))
    const detail = view.container.querySelector<HTMLElement>('.cr-scan-detail')!
    expect(within(detail).getByText('refactor/files')).toBeTruthy()
    expect(within(detail).getByText('main')).toBeTruthy()
    expect(within(detail).getByRole('link', { name: /GitHub에서 열기/ }).getAttribute('href'))
      .toBe('https://github.com/jeong-sik/masc/pull/64186')

    fireEvent.click(view.getByRole('radio', { name: '카드' }))
    expect(view.container.querySelector('.connector-row')).toBeTruthy()
  })

  it('keeps single-item getJiraIssue as a full AtlassianCard with upgraded type and status visuals', () => {
    const result = decodeList('atlassian_getJiraIssue', {
      key: 'PK-44811',
      webUrl: `${site}/browse/PK-44811`,
      fields: {
        summary: '가짜 PDF 변환 워커 정체',
        issuetype: { name: 'Bug' },
        status: { name: 'Resolved', statusCategory: { key: 'indeterminate' } },
      },
    })
    const view = render(html`<${ConnectorOutput} result=${result} inTimeline=${true}><pre>원문</pre><//>`)

    expect(view.container.querySelector('.cr-scan-card')).toBeNull()
    expect(view.container.querySelector('.ca-row')).toBeTruthy()
    expect(view.container.querySelector('.ca-symbol')?.getAttribute('data-issue-type')).toBe('bug')
    const status = view.container.querySelector('.ca-status')
    expect(status?.getAttribute('data-category')).toBe('progress')
    expect(status?.getAttribute('aria-description')).toBe('Jira 분류 · 진행 중')
  })

  it('defaults chat multi-issue results to scan rows with bare-key fallbacks and classifies edge statuses', () => {
    const result = decodeList('atlassian_searchJiraIssuesUsingJql', {
      issues: [
        { key: 'PK-1', fields: { duedate: '2026-12-31', status: { name: 'Resolved', statusCategory: { key: 'indeterminate' } } } },
        { key: 'PK-2', fields: {} },
      ],
    })
    const view = render(html`<${ConnectorOutput} result=${result} inChat=${true}><pre>원문</pre><//>`)
    const titles = [...view.container.querySelectorAll('.cr-scan-title')].map(el => el.textContent)
    expect(titles).toEqual(['기한 2026-12-31', 'PK-2'])
    expect(view.container.querySelector('.cr-status-pill')?.getAttribute('data-cat')).toBe('progress')

    const warnItem: ConnectorItem = { kind: 'pull_request', code: '#1', title: '#1 · PR', href: null, metadata: { status: 'changes_requested' } }
    expect(statusVisual(warnItem).category).toBe('warn')
    expect(isScannableList([warnItem])).toBe(false)
    expect(isScannableList([warnItem, { ...warnItem, comment: { body: { format: 'markdown', text: 'note' } } }])).toBe(false)
  })

  it('renders Feed subjects with ServiceMark, monospace ref, count pill, click handling, and keyboard focus', () => {
    const subjects: FeedSubject[] = [
      { providerId: 'atlassian', label: 'Jira 이슈', reference: 'PK-44811', opaque: false, url: `${site}/browse/PK-44811` },
      { providerId: 'github', label: 'GitHub PR', reference: '#64186', opaque: false, url: 'https://github.com/jeong-sik/masc/pull/64186' },
      { providerId: 'atlassian', label: 'Jira 이슈', reference: 'PK-43222', opaque: false, url: `${site}/browse/PK-43222` },
      { providerId: 'atlassian', label: 'Jira 이슈', reference: 'PK-44890', opaque: false, url: `${site}/browse/PK-44890` },
    ]
    const counts = new Map<string, number>([
      [subjectKey(subjects[0]!), 4],
      [subjectKey(subjects[1]!), 2],
    ])
    const onOpen = vi.fn()
    const view = render(html`<${Subjects} subjects=${subjects} counts=${counts} onOpen=${onOpen} />`)

    expect(view.container.querySelectorAll('.cf-subjects .identity-mark')).toHaveLength(3)
    expect(view.container.querySelector('.cf-subject-ref')?.textContent).toBe('PK-44811')
    expect(view.container.querySelector('.cf-subject-count')?.textContent).toBe('글 4개')

    fireEvent.click(view.getByRole('button', { name: /PK-44811/ }))
    expect(onOpen).toHaveBeenCalledWith(subjectKey(subjects[0]!))

    fireEvent.click(view.getByRole('button', { name: /1개 더 보기/ }))
    expect(document.activeElement?.textContent).toContain('PK-44890')
  })
})
