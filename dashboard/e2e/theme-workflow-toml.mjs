// An isolated operator session. All workflow requests, including apply,
// terminate in this fixture. Nothing touches the host's configuration.
import assert from 'node:assert/strict'
import { parse } from 'smol-toml'
import { resizeDashboard } from './theme-inspection.mjs'

const schedules = [
  { id: 'office-morning-brief', keeper: 'reports', recurrence: { kind: 'cron', expression: '15 8 * * 1', timezone: 'Asia/Seoul' }, urgency: 'normal', has_reply: true, delivery: 'queue' },
  { id: 'office-ledger', keeper: 'ledger', recurrence: { kind: 'daily', hour: 8, minute: 5, second: 0, timezone: 'Asia/Seoul' }, urgency: null, has_reply: false, delivery: 'queue' },
  { id: 'afternoon', keeper: 'reports', recurrence: { kind: 'interval', interval_sec: 900 }, urgency: null, has_reply: false, delivery: 'patchbay' },
]
const original = 'version = 1\n' + schedules.map(s =>
  `\n[[schedules]]\nid = "${s.id}"\nkeeper = "${s.keeper}"\ndelivery = "${s.delivery}"\n` +
  (s.urgency ? `urgency = "${s.urgency}"\n` : '')).join('')
const prepared = `version = 1

[patches]
"office-start" = '''
[patch]
name = "office-start"
enabled = true
${schedules.slice(0, 2).map((s, i) => `
[[cables]]
id = "tick-${i + 1}"
from = "schedule:${s.id}.out.tick"
to = "keeper:${s.keeper}.in.inbox"
wake = "at_tick"
when = "any"
`).join('')}'''
${schedules.slice(0, 2).map(s => `
[[schedules]]
id = "${s.id}"
keeper = "${s.keeper}"
delivery = "patchbay"
`).join('')}`
const target = { installation_id: 'quiz-host', output: 'grade', run_id: 'office', enabled: false, patch_only: false }
const instructions = '제출한 답을 채점 기준과 비교하고 요청한 형식으로 결과를 보내세요.'
const handoff = `version = 1

[patches]
quiz-review = '''
[patch]
name = "quiz-review"
enabled = true
operator_authority = true
[[walks]]
id = "answer"
keeper = "examiner"
instructions = "${instructions}"
tools = []
[[cables]]
id = "request"
from = "addon:office/quiz-host.out.exact:grade"
to = "walk:answer.in.run"
wake = "now"
when = "any"
'''

[[patchbay_outputs]]
installation_id = "quiz-host"
output = "grade"
run_id = "office"
`
const plan = [
  { item: 'patches', save_group: 'patches', name: 'office-start.toml', seen: null, standing: { kind: 'add' } },
  ...schedules.slice(0, 2).map((s, i) => ({
    item: 'schedules', save_group: 'patchbay_wakes', name: s.id, seen: String(i).repeat(64),
    standing: { kind: 'change', diff: `${s.keeper}\n- queue\n+ patchbay · office-start → tick-${i + 1} → at_tick${s.has_reply ? '\n원래 대화에 답장 유지' : ''}` },
  })),
].map(row => ({ ...row, notes: [], changes: [] }))

async function visibleDock(page, action) {
  const primary = page.getByTestId('workflow-' + action)
  await primary.waitFor()
  assert.equal(await page.locator('.wf-panel .wf-dock:visible').count(), 1)
  if (action.startsWith('generate')) {
    assert.equal(await page.getByTestId('workflow-compare').count(), 0)
    assert.ok(await primary.isEnabled())
  }
  if (action !== 'apply') assert.equal(await page.getByTestId('workflow-apply').count(), 0)
  const state = await primary.evaluate(button => {
    const rect = button.getBoundingClientRect()
    const root = document.querySelector('.wf-panel')
    return {
      reachable: button.contains(document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2)),
      inside: rect.bottom <= innerHeight + 1 && rect.right <= innerWidth + 1,
      fits: root.scrollWidth <= root.clientWidth + 1 && root.getBoundingClientRect().right <= innerWidth + 1,
    }
  })
  assert.deepEqual(state, { reachable: true, inside: true, fits: true })
}

export async function checkWorkflowToml({ page, origin, size, capture }) {
  const base = '/api/v1/settings/workflow/'
  const requests = []
  await page.route(url => url.origin === origin && url.pathname.startsWith(base), route => {
    const request = route.request()
    const action = new URL(request.url()).pathname.slice(base.length)
    const body = request.postDataJSON()
    requests.push({ action, body })
    const answer = {
      export: { toml: original, schedules, omitted: 0, lock_warnings: [] },
      draft: { toml: prepared },
      'output-options': { unreadable: 1, outputs: [
        { installation_id: 'broadcast', run_id: 'studio', output: 'check', enabled: true, patch_only: true },
        { ...target, output: 'author', enabled: true }, target,
      ], keepers: ['examiner'] },
      'output-draft': { toml: handoff },
      preview: { rows: plan, patches: [{ name: 'office-start.toml', enabled: true, operator_authority: false, cables: 2 }] },
      apply: { rows: plan.map(({ name, item }, i) => ({ name, item, outcome: { kind: i === 2 ? 'conflict' : 'written' } })) },
    }[action]
    if (request.method() !== 'POST' || !answer) return route.abort()
    return route.fulfill({ json: { ok: true, ...answer } })
  })
  const action = name => page.getByTestId('workflow-' + name)
  await page.goto(origin + '/dashboard/#/settings?section=workflow')
  await action('panel').waitFor()
  assert.equal(requests.length, 0)
  await action('load').click()
  await page.getByText('현재 서버에서 불러온 설정', { exact: true }).waitFor()
  assert.equal(await action('text').inputValue(), original)
  await action('compose').click()
  const composer = action('composer')
  await composer.getByRole('searchbox').fill('office')
  await composer.getByRole('checkbox', { name: '보이는 2개 선택' }).check()
  await composer.getByLabel('새 패치 ID').fill('office-start')
  const mode = composer.getByRole('combobox')
  assert.ok(await mode.locator('option[value="carry"]').isDisabled())
  await mode.selectOption('at_tick')
  await composer.evaluate(el => el.scrollIntoView({ block: 'center' }))
  await visibleDock(page, 'generate')
  await capture(page, size + '-workflow-selection')
  await action('generate').click()
  await composer.waitFor({ state: 'hidden' })
  assert.deepEqual(requests.at(-1).body, { patch: 'office-start', wake: 'at_tick',
    schedules: schedules.slice(0, 2).map(({ id, keeper }) => ({ id, keeper })) })
  const source = await action('text').inputValue()
  const doc = parse(source)
  assert.equal(parse(doc.patches['office-start']).cables.length, 2)
  assert.equal(doc.schedules.length, 2)
  await visibleDock(page, 'compare')
  await capture(page, size + '-workflow-file')
  await action('compare').click()
  await action('all').waitFor()
  await page.getByText('저장 후 켜짐 · 연결 2개', { exact: true }).waitFor()
  assert.ok(await action('apply').isDisabled())
  await action('all').check()
  await action('text').fill(source + '\n# reviewed')
  await visibleDock(page, 'compare')
  assert.equal(await action('apply').count(), 0)
  await action('compare').click()
  await action('all').check()
  await visibleDock(page, 'apply')
  await capture(page, size + '-workflow-review')
  if (size === 'phone') {
    await resizeDashboard(page, { width: 320, height: 720 })
    await visibleDock(page, 'apply')
    await capture(page, 'phone-workflow-narrow')
  }
  await action('apply').click()
  await action('result').waitFor()
  assert.equal(await action('apply').count(), 0)
  assert.equal(await page.locator('[data-outcome="conflict"]').count(), 1)
  assert.equal(await page.locator('[data-outcome="written"]').count(), 2)
  assert.deepEqual(requests.map(r => r.action), ['export', 'export', 'draft', 'preview', 'preview', 'apply'])
  assert.deepEqual(requests.at(-1).body, {
    toml: source + '\n# reviewed', selected: plan.map(({ item, name, seen }) => ({ item, name, seen })),
  })
  await visibleDock(page, 'compare')
  await capture(page, size + '-workflow-outcome')

  await action('output').click()
  const outputs = action('output-form')
  await outputs.getByText(/소유자를 확인할 수 없는 출력 1개/).waitFor()
  await outputs.getByRole('radio', { name: /broadcast.*패치 전용/ }).check()
  await outputs.getByText(/모델 표가 요청을 막고 있습니다/).waitFor()
  await capture(page, size + '-workflow-policy')
  await outputs.getByRole('radio', { name: /grade/ }).check()
  await outputs.getByLabel('새 패치 ID').fill('quiz-review')
  await outputs.getByLabel('실행 지시').fill(instructions)
  assert.ok(await action('generate-output').isDisabled())
  await outputs.getByLabel('실행 담당 Keeper').selectOption('examiner')
  await outputs.getByRole('status').filter({ hasText: 'quiz-host · grade → examiner' }).waitFor()
  await outputs.getByLabel('실행 지시').focus()
  await visibleDock(page, 'generate-output')
  await outputs.evaluate(el => el.scrollIntoView({ block: 'end' }))
  await visibleDock(page, 'generate-output')
  await capture(page, size + '-workflow-output')
  await action('generate-output').click()
  const replace = page.getByRole('button', { name: '새 내용으로 교체' })
  await replace.waitFor()
  assert.equal(await action('text').inputValue(), source + '\n# reviewed')
  await replace.click()
  await outputs.waitFor({ state: 'hidden' })
  assert.equal(parse(parse(await action('text').inputValue()).patches['quiz-review']).walks[0].keeper, 'examiner')
  assert.deepEqual(requests.at(-1), {
    action: 'output-draft', body: { ...target, patch: 'quiz-review', keeper: 'examiner', instructions },
  })
  assert.equal(requests.filter(row => row.action === 'apply').length, 1)
  assert.equal(await action('apply').count(), 0)
  await visibleDock(page, 'compare')
  await action('output').click()
  await outputs.getByRole('button', { name: '닫기' }).click()
  await page.waitForFunction(() => document.activeElement?.getAttribute('data-testid') === 'workflow-output')
  assert.equal(await action('text').inputValue(), handoff)
}
