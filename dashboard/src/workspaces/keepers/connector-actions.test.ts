// @vitest-environment jsdom
import { afterEach, describe, expect, it } from 'vitest'
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { ConnectorOutput } from './connector-result-cards'
import { connectorResult } from './connector-results'

function read(tool: string, payload: unknown) {
  const result = connectorResult(tool, JSON.stringify({ structuredContent: payload }))
  if (!result) throw new Error('Missing ' + tool)
  return render(html`<${ConnectorOutput} result=${result}>Original<//>`)
}

const steps = [
  { name: 'Prepare', number: 1, status: 'completed', conclusion: 'success' },
  { name: 'Build', number: 3, status: 'completed', conclusion: 'failure' },
  { name: 'Publish', number: 6, status: 'completed', conclusion: 'skipped' },
]
const run = { id: 123, name: 'Release', run_number: 8, status: 'completed', conclusion: 'failure' }
const href = 'https://github.com/team/exhibit/actions/runs/123'
const job = { id: 90, run_id: 123, name: 'Bundle', status: 'completed', conclusion: 'failure', steps }

describe('Recorded workflow results', () => {
  afterEach(cleanup)

  it('reads compact run, job and step payloads without turning API handles into links or synthesizing durations', () => {
    const view = read('github_fetch_commit_workflow_runs', { workflow_runs: [{
      ...run, jobs_url: 'https://api.github.com/jobs', logs_url: 'private', workflow_id: 4,
    }] })
    expect(view.getByText('실행 번호 8')).toBeTruthy()
    expect(view.queryByRole('link')).toBeNull()
    expect(view.container.textContent).not.toMatch(/private|소요 시간/)
    view.unmount()
    const jobs = read('github_fetch_workflow_run_jobs', { jobs: [job] })
    const list = within(jobs.getByRole('list', { name: '작업 단계' }))
    expect(list.getByText('Build')).toBeTruthy()
    expect(list.queryByText('Prepare')).toBeNull()
    fireEvent.click(jobs.getByRole('button', { name: '전체 3단계 보기' }))
    expect(list.getAllByRole('listitem').map(row => row.querySelector('bdi')?.textContent)).toEqual(['Prepare', 'Build', 'Publish'])
    expect(list.getByText('6')).toBeTruthy()
    expect(list.getByText('skipped')).toBeTruthy()
    jobs.unmount()
    const flat = read('github_fetch_workflow_job_steps', { steps })
    fireEvent.click(flat.getByRole('radio', { name: '차트' }))
    fireEvent.click(flat.getByRole('button', { name: /failure.*1건 표로 보기/ }))
    expect(flat.getByRole('table').textContent).toContain('Build')
  })

  it('verifies the browser URL, separates rerun actor from author and ignores updated_at when computing duration', () => {
    const view = read('github_list_workflow_runs', { workflow_runs: [
      { ...run, html_url: href, triggering_actor: { login: 'Mina', avatar_url: 'https://avatars.githubusercontent.com/u/1' },
        actor: { login: 'Other' }, head_sha: 'a'.repeat(40), run_attempt: 2, run_started_at: '2026-12-14T01:10:00Z',
        updated_at: '2026-12-14T01:12:00Z' },
      { ...run, name: 'Staging', html_url: href + '9', status: 'queued', conclusion: null },
    ] })
    expect(view.getByText('실행자')).toBeTruthy()
    expect(view.getByText('Mina')).toBeTruthy()
    expect(view.queryByText('Other')).toBeNull()
    expect(view.queryByText('소요 시간')).toBeNull()
    expect(view.container.querySelector('img')).toBeNull()
    expect(view.getByRole('link', { name: 'Release' }).getAttribute('href')).toBe(href)
    expect(view.queryByRole('link', { name: 'Staging' })).toBeNull()
    expect(view.getByText('aaaaaaaa')).toBeTruthy()
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    expect(view.getByText('a'.repeat(40))).toBeTruthy()
  })

  it('keeps UTC, zeros, reversed intervals and malformed step data distinct', () => {
    const view = read('github_fetch_workflow_job_steps', { steps: [
      { ...steps[0], started_at: '2026-12-14T10:13:04+09:00', completed_at: '2026-12-14T01:14:08Z' },
      { ...steps[1], started_at: '2026-12-14T01:14:08Z', completed_at: '2026-12-14T01:14:08Z' },
      { ...steps[2], started_at: '2026-12-14T01:14:08Z', completed_at: '2026-12-14T01:12:08Z' },
    ] })
    expect(view.getByText('1분 4초')).toBeTruthy()
    expect(view.getByText('0초')).toBeTruthy()
    expect(view.getAllByText('소요 시간')).toHaveLength(2)
    expect(connectorResult('github_fetch_workflow_run_jobs', JSON.stringify({ jobs: [{ ...job, steps: [null] }] }))).toBeNull()
  })

  it('sorts elapsed time numerically and offset timestamps chronologically while keeping the recorded values', () => {
    const view = read('github_list_workflow_runs', { workflow_runs: [
      { ...run, name: 'Long', run_started_at: '2026-12-14T10:00:00+09:00', completed_at: '2026-12-14T10:01:04+09:00',
        updated_at: '2026-12-14T10:02:00+09:00' },
      { ...run, id: 124, name: 'Short', run_started_at: '2026-12-14T02:00:00Z', completed_at: '2026-12-14T02:00:59Z',
        updated_at: '2026-12-14T02:02:00Z' },
    ] })
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    const table = within(view.getByRole('table'))
    const sorted = (label: string) => {
      const button = table.getByText(label).closest('button')!
      fireEvent.click(button)
      if (button.closest('th')?.getAttribute('aria-sort') === 'descending') fireEvent.click(button)
      return table.getAllByRole('row').slice(1).map(row => within(row).getAllByRole('cell')[0]?.textContent)
    }
    expect.soft(sorted('소요 시간')).toEqual(['Short', 'Long'])
    for (const field of ['시작', '종료', '날짜']) expect.soft(sorted(field)).toEqual(['Long', 'Short'])
    expect(table.getByText('1분 4초')).toBeTruthy()
    expect(table.getByText('2026-12-14T10:02:00+09:00')).toBeTruthy()
  })

  it('keeps pending runs after measured elapsed times even in descending order', () => {
    const start = '2026-12-14T01:00:00Z'
    const view = read('github_list_workflow_runs', { workflow_runs: [
      { ...run, name: 'Queued', status: 'queued', conclusion: null },
      { ...run, id: 124, name: 'Zero', run_started_at: start, completed_at: start },
      { ...run, id: 125, name: 'Long', run_started_at: start, completed_at: '2026-12-14T01:00:09Z' },
    ] })
    fireEvent.click(view.getByRole('radio', { name: '표' }))
    const table = within(view.getByRole('table'))
    const button = table.getByText('소요 시간').closest('button')!
    for (let i = 0; i < 2; i++) {
      fireEvent.click(button)
      const descending = button.closest('th')?.getAttribute('aria-sort') === 'descending'
      const names = table.getAllByRole('row').slice(1).map(row => within(row).getAllByRole('cell')[0]?.textContent)
      expect(names).toEqual(descending ? ['Long', 'Zero', 'Queued'] : ['Zero', 'Long', 'Queued'])
    }
  })

  it('keeps Sentry users and teams with the same name distinct across cards, assignee groups and filtered rows', () => {
    const issue = (id: string, type: string, owner: string) =>
      ({ id, title: 'Delay', assignedTo: { type, name: 'Studio', id: owner } })
    const view = read('sentry_search_issues', { issues: [
      issue('A', 'team', 'internal-a'), issue('B', 'user', 'internal-a'),
      issue('C', 'user', 'internal-b'), issue('D', 'user', 'internal-a'),
    ] })
    fireEvent.click(view.getByRole('button', { name: /나머지 .*건 보기/ }))
    expect(view.getByText('Studio · 팀')).toBeTruthy()
    expect(view.getAllByText('Studio · 개인 1')).toHaveLength(2)
    expect(view.getByText('Studio · 개인 2')).toBeTruthy()
    expect(view.container.innerHTML).not.toContain('internal-')
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    fireEvent.change(view.getByRole('combobox'), { target: { value: 'assignee' } })
    const groups = within(view.getByRole('group', { name: '담당자별 건수' }))
    expect(groups.getAllByRole('button')).toHaveLength(3)
    fireEvent.click(groups.getByRole('button', { name: /Studio · 개인 1.*2건/ }))
    const table = within(view.getByRole('table'))
    expect(table.getAllByText('Studio · 개인 1')).toHaveLength(2)
    expect(table.getByText('B · Delay')).toBeTruthy()
    expect(table.getByText('D · Delay')).toBeTruthy()
    expect(view.container.innerHTML).not.toContain('internal-')
  })

  it('keeps a selected Sentry owner across reordering and distinct from an actual same-label team', () => {
    const issue = (id: string, type: string, name: string) =>
      ({ id, title: 'Delay', assignedTo: { type, name, id: 'internal-' + id } })
    const first = issue('A', 'user', 'Studio')
    const second = issue('B', 'user', 'Studio')
    const team = issue('C', 'team', 'Studio · 개인 1')
    const card = (issues: typeof first[]) => {
      const result = connectorResult('sentry_search_issues', JSON.stringify({ issues }))
      return html`<${ConnectorOutput} result=${result} />`
    }
    const view = render(card([first, second, team]))
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    fireEvent.change(view.getByRole('combobox'), { target: { value: 'assignee' } })
    const groups = within(view.getByRole('group', { name: '담당자별 건수' }))
    expect.soft(groups.getAllByRole('button')).toHaveLength(3)
    fireEvent.click(groups.getByRole('button', { name: /Studio · 개인 2.*1건/ }))
    expect(within(view.getByRole('table')).getByText('B · Delay')).toBeTruthy()
    view.rerender(card([second, first, team]))
    const table = within(view.getByRole('table'))
    expect(table.queryByText('B · Delay')).toBeTruthy()
    expect(table.queryByText('A · Delay')).toBeNull()
    expect(view.container.innerHTML).not.toContain('internal-')
  })

  it('follows the same Sentry owner after a new namesake renumbers the chart labels', () => {
    const card = (ids: string[]) => {
      const issues = ids.map(id => ({ id, title: 'Delay', assignedTo: { type: 'user', name: 'Studio', id: 'internal-' + id } }))
      const result = connectorResult('sentry_search_issues', JSON.stringify({ issues }))
      expect(JSON.stringify(result)).not.toContain('internal-')
      return html`<${ConnectorOutput} result=${result} />`
    }
    const view = render(card(['A', 'B']))
    fireEvent.click(view.getByRole('radio', { name: '차트' }))
    const owner = view.getByRole('button', { name: /Studio · 개인 2.*1건/ })
    owner.focus()
    fireEvent.click(owner)
    expect(document.activeElement).toBe(view.getByRole('button', { name: '필터 해제' }))
    view.rerender(card(['A', 'B', '0']))
    const table = within(view.getByRole('table'))
    expect(table.getByText('B · Delay')).toBeTruthy()
    expect(table.queryByText('A · Delay')).toBeNull()
    expect(table.getByText('Studio · 개인 3')).toBeTruthy()
    expect(view.getByText('“Studio · 개인 3”')).toBeTruthy()
    expect(view.container.innerHTML).not.toContain('internal-')
    view.rerender(card(['A', 'C', '0']))
    expect(view.queryByText(/· Delay/)).toBeNull()
    view.rerender(card([]))
    expect(view.getByText('검색 결과가 없습니다.')).toBeTruthy()
    const outside = document.body.appendChild(document.createElement('button'))
    try {
      outside.focus()
      view.rerender(card(['C']))
      expect(document.activeElement).toBe(outside)
    } finally { outside.remove() }
    expect(view.queryByText('C · Delay')).toBeNull()
    expect(view.container.innerHTML).not.toContain('internal-')
    fireEvent.click(view.getByRole('button', { name: '필터 해제' }))
    expect(document.activeElement).toBe(view.getByText('C · Delay').closest('section.connector-results'))
  })

  it('moves through Sentry samples without conflating a zero point with a lifetime or affected user count', () => {
    const view = read('sentry_get_issue_details', {
      id: 'e', title: 'Slow', assignedTo: { name: 'Studio', type: 'team' }, count: '78', userCount: 21,
      stats: { '24h': [[3600, 4], [7200, 0], [10800, 7]] },
    })
    const slider = view.getByRole('slider', { name: '발생 시각 선택' })
    expect(slider.getAttribute('aria-valuetext')).toContain('03:00:00 UTC · 7건')
    fireEvent.change(slider, { target: { value: '1' } })
    expect(slider.getAttribute('aria-valuetext')).toContain('02:00:00 UTC · 0건')
    expect(view.getByText('Studio')).toBeTruthy()
    expect(view.getByText('건수 78')).toBeTruthy()
    expect(view.getByText('사용자 수 21')).toBeTruthy()
  })

  it('checks job links against the recorded repository and run, retaining the job on a mismatch', () => {
    const html_url = href + '/job/90'
    const payload = JSON.stringify({ jobs: [{ ...job, html_url }] })
    for (const [request, linked] of [
      [{ owner: 'Team', repo: 'exhibit', run_id: 123 }, true],
      [JSON.stringify({ repo_full_name: 'team/exhibit', run_id: 123 }), true],
      [{ owner: 'other', repo: 'exhibit', run_id: 123 }, false],
      [{ repo_full_name: 'other/exhibit', run_id: 123 }, false],
      [{ repository_full_name: 'team/exhibit', run_id: 321 }, false],
    ] as const) {
      const result = connectorResult('github_fetch_workflow_run_jobs', payload, request)
      expect(result).toMatchObject({ kind: 'list', items: [{ title: 'Bundle', href: linked ? html_url : null }] })
    }
  })

  it('preserves subsecond log precision even when two events share a minute', () => {
    const times = ['2026-12-14T01:02:04.003Z', '2026-12-14T01:02:57.010Z']
    const view = read('datadog_search_logs', { data: times.map(timestamp =>
      ({ attributes: { message: 'read', service: 'api', timestamp } })) })
    for (const time of times) expect(view.getByText(time)).toBeTruthy()
  })

  it('keeps Datadog tags scoped to operational labels on both log shapes', () => {
    const log = { message: 'lost', tags: ['env:stage', 'version:v2', 'env:stage', 'unlisted:private', 'region:KR'] }
    for (const raw of [{ logs: [{ content: log }] }, { data: [{ attributes: log }] }]) {
      const view = read('datadog_search_logs', raw)
      expect(view.getByText('stage')).toBeTruthy()
      expect(view.getByText('버전 v2')).toBeTruthy()
      expect(view.getByText('KR')).toBeTruthy()
      expect(view.container.textContent).not.toContain('private')
      view.unmount()
    }
  })
})
