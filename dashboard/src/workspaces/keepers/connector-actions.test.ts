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
