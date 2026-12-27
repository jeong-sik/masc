// A real installation in the gallery's local rack. No production endpoint accepts a request here.
import assert from 'node:assert/strict'
import { ROUTE, entityPath } from '../src/routes/paths.ts'
import {
  controls, coverage, instance, options, progress, run, schema,
} from '../src/workspaces/runtime/addon-workshop.test-fixture.ts'

const suggestion = '화살표로 첫 그림에서 바람이 불어오는 방향을 보여 주세요.'
const workshop = { ...progress, journal: { ...progress.journal, suggested: true } }

export function workshopRack() {
  const worker = {
    ...instance, configuration: { id: instance.instance_id, revision: 'sample' }, action_schema: schema, binding: { sources: [] }, visibility: { kind: 'shared' },
    package: {
      outputs: {}, exported_tools: [], contributions: ['observe', 'act'],
      refresh_policy: 'every_hint', model_access: 'disabled',
    },
  }
  const rows = [options, { ...run, fields: { ...run.fields, workshop } }].map(row => ({
    ...row, id: row.lane_id, observed_at: Date.now() / 1000,
  }))
  return { worker, rows, coverage }
}

export function readJournal(body) {
  const { tool, arguments: args } = body.arguments ?? {}
  if (body.instance_id !== instance.instance_id || body.expected_incarnation !== instance.incarnation ||
      tool !== 'workshop_journal_v1' || args?.operation !== 'inspect' ||
      args.run !== run.subject_id || args.expected_seq !== controls.sequence) return null
  return Response.json({ status: 'confirmed', result: {
    ...progress.journal, run: args.run, attempts: [{ attempt: 1, suggestion, rounds: [], sessions: [] }],
  } })
}

async function checkEditor(control, size, field) {
  await control.scrollIntoViewIfNeeded()
  const geometry = await control.evaluate(input => {
    const pane = input.closest('.md-detail')
    if (!pane) throw new Error('Expected an editor in the detail pane')
    const box = input.getBoundingClientRect()
    const bounds = pane.getBoundingClientRect()
    // Computed widths can be nonzero even for style:none. Log the visible
    // borders for the gallery alongside the actual interaction checks.
    const frames = []
    const painted = (style, edge) => !['none', 'hidden'].includes(style[edge + 'Style'])
      && parseFloat(style[edge + 'Width']) > 0 && style[edge + 'Color'] !== 'rgba(0, 0, 0, 0)'
    for (let node = input; node; node = node.parentElement) {
      const style = getComputedStyle(node)
      if (painted(style, 'outline') || ['Top', 'Right', 'Bottom', 'Left'].every(side => painted(style, 'border' + side))) {
        frames.push(node.classList[0] || node.localName)
      }
      if (node === pane) break
    }
    return {
      frames, focused: input === document.activeElement,
      reachable: document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2) === input,
      contained: box.left >= bounds.left && box.right <= bounds.right,
      editorWidth: Math.round(box.width), paneWidth: Math.round(bounds.width),
    }
  })
  console.info('workshop geometry', size, field, JSON.stringify(geometry))
  assert(geometry.focused && geometry.contained && geometry.reachable, 'The active editor must be reachable inside its pane')
}

export async function checkWorkshop({ page, size, capture }) {
  const writes = []
  const observe = request => {
    if (request.method() === 'POST' && new URL(request.url()).pathname === '/api/v1/lane-addons/actions') {
      writes.push(request.url())
    }
  }
  page.on('request', observe)
  try {
    await page.evaluate(path => { location.hash = path }, entityPath(ROUTE.lanesAddons, instance.instance_id))
    const panel = page.getByTestId('addon-workshop')
    const question = panel.getByLabel('그림 질문')
    await question.fill('새가 날개를 접으면 공기는 어떻게 흐를까요?')
    await checkEditor(question, size, 'question')
    await panel.getByRole('button', { name: '기획안 먼저 보기' }).click()
    const impact = page.getByTestId('addon-impact')
    const logs = page.getByTestId('addon-installation-logs')
    assert(!await impact.isVisible() && !await logs.isVisible(), 'Installation details precede the question')
    await capture(page, size + '-workshop-question')
    await panel.getByText(/독자·설명 목표/).click()
    await panel.getByLabel(/표현 예시로 시작/).selectOption('bird')
    const audience = panel.getByLabel(/누가 읽을까요/)
    await audience.fill('처음 관찰하는 사람')
    await panel.getByRole('button', { name: /의뢰 내용 확인/ }).click()
    const confirmation = panel.getByRole('region', { name: '의뢰 확인' })
    await confirmation.getByText('처음 관찰하는 사람').waitFor()
    const consent = confirmation.getByRole('button', { name: /동의하고 의뢰/ })
    await consent.scrollIntoViewIfNeeded()
    assert(await consent.isEnabled())
    await capture(page, size + '-workshop-confirm')
    await confirmation.getByRole('button', { name: '돌아가서 수정' }).click()
    assert.equal(await audience.inputValue(), '처음 관찰하는 사람')
    await panel.getByRole('button', { name: /진행 상황/ }).click()
    await panel.locator('.lw-journal summary').click()
    await panel.getByRole('button', { name: '제안으로 수정 요청 쓰기' }).click()
    const editor = panel.getByRole('region', { name: '수정 요청' }).getByRole('textbox')
    assert.equal(await editor.inputValue(), suggestion)
    await editor.fill('첫 장면에 바람 방향을 표시해 주세요.')
    await checkEditor(editor, size, 'revision')
    await panel.locator('.lw-action .btn-primary').scrollIntoViewIfNeeded()
    assert(await panel.evaluate(el => el.scrollWidth <= el.clientWidth + 1), 'Workshop is wider than its pane')
    await capture(page, size + '-workshop-revision')
    await panel.getByRole('button', { name: /연결과 설정/ }).click()
    await impact.waitFor()
    await logs.waitFor()
    assert.equal(await editor.inputValue(), '첫 장면에 바람 방향을 표시해 주세요.')
    assert.deepEqual(writes, [], 'Editing must not submit a request')
  } finally {
    page.off('request', observe)
  }
}
