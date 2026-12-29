import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { parse as parseToml } from 'smol-toml'
import { isUuid } from '../src/lib/uuid.ts'
import { ROUTE } from '../src/routes/paths.ts'
import { parseGraphqlRequest } from '../src/test-support/graphql-request.ts'
import { laneAddonsRelayData } from '../src/test-support/lane-addons-graphql.ts'
import { gqlScheduleRequestFromRest, gqlScheduledAutomationPageData } from '../src/test-support/gate-graphql.ts'
import { makeAccount, makeJob, makeOrder, makeService, makeSettings, makeStep } from '../src/test-support/model-settings.ts'
import { waitForColours } from './theme-inspection.mjs'

const addons = '/api/v1/lane-addons/'
const declaration = addons + 'declaration'
const modelSave = '/api/v1/runtime/models'
const scheduleSave = '/api/v1/tools/masc_schedule_lane_act_create'
const installation = 'morning-room'
const job = installation + '/palette'
const instance = 'studio-worker'
const group = 'gallery'
const brief = '새벽 바다의 짙은 남색에 여름 햇빛처럼 따뜻한 강조색을 더해 주세요.'
const steps = [{ service: 'example', model: 'summer' }, { service: 'example', model: 'spring' }]

// Use the carried package's names, permissions and model output, without launching its worker.
function studioPackage() {
  const path = new URL('../../addons/theme-studio/lane.toml', import.meta.url)
  const manifest = parseToml(readFileSync(path, 'utf8'))
  const { id, revision, title, ui_category, runtime, contributions, world } = manifest
  const { schema, description } = world.exact_outputs.palette
  return {
    id, revision, title, ui_category, runtime, contributions, exported_tools: [], action_tool: world.actions.tool,
    outputs: world.outputs, refresh_policy: 'every_hint', model_access: 'disabled',
    exact_outputs: { palette: { description, schema: JSON.parse(readFileSync(new URL(schema, path), 'utf8')), request_schema: false } },
    presentation: JSON.parse(manifest.interface.presentation), binding_schema: JSON.parse(manifest.interface.binding_schema),
  }
}

function observations(palettes, sequence) {
  const at = Date.now() / 1000
  const row = (lane, subject, title, fields, observed_at) => ({
    id: `${instance}/${sequence}/${lane}/${subject}`, lane_id: instance + '/' + lane, subject_id: subject,
    title, fields, observed_at, kind: 'value', actor: null, clock: null, evidence: [], related_ids: [],
  })
  return [
    row('themes/status', 'studio', '최근 작업', {
      state: palettes.length ? 'published' : 'idle', reason: null, pending: 0, total: palettes.length, next_before: null,
    }, at),
    ...palettes.map((palette, index) => row('themes/palettes', palette.id, palette.name, { palette }, at - index)),
  ]
}

function snapshot(pkg, file, rows, sequence) {
  const configuration = { directory: 'preview', complete: true, issues: [], declarations: [] }
  if (!file) return laneAddonsRelayData({ configuration })
  const { installation_id: id, source_path, source_revision, desired_revision, binding, enabled, run_id } = file
  const common = {
    title: pkg.title, run_id, package: pkg, binding, visibility: { kind: 'operator' },
    instance_id: enabled ? instance : null,
  }
  configuration.declarations.push({
    ...common, id, source_path, source_revision, desired_revision, enabled, ui_category: pkg.ui_category,
    applied_revision: enabled ? desired_revision : null,
    application: enabled ? { kind: 'applied', instance_id: instance } : { kind: 'inactive' },
  })
  if (!enabled) return laneAddonsRelayData({ configuration })
  const worker = {
    ...common, addon_id: pkg.id, revision: pkg.revision, incarnation: instance, configuration: { id, revision: desired_revision },
    phase: { kind: 'attached' }, runtime_presence: 'live', stopping: false, observation_seq: sequence, rows_count: rows.length,
    action_schema: { properties: { action: {
      title: '팔레트 만들기', type: 'object', additionalProperties: false, required: ['kind', 'brief'],
      properties: { kind: { type: 'string', const: 'compose' }, brief: { type: 'string', title: '원하는 분위기', minLength: 1, maxLength: 400 } },
    } } },
  }
  return laneAddonsRelayData({ configuration, instances: [worker], rows,
    coverage: [{ source_id: instance, incarnation: instance, complete: true }] })
}

function sample(notify) {
  const pkg = studioPackage()
  const manifest_path = `preview/${pkg.id}/lane.toml`
  const impact = { complete: true, items: [{ kind: 'output', effect: 'provided', name: 'themes', detail: null }] }
  const order = makeOrder('coast', steps.map(step => makeStep(step.service, step.model)))
  let settings = makeSettings({ services: [makeService('example', [makeAccount('a', 0)])],
    defaultOrder: order.name, orders: [order], jobs: [makeJob(job, [], { lacks: 'TABLE' })] })
  const writes = []
  const schedules = []
  let file = null
  let sequence = 1
  let rows = observations([], sequence)
  const handle = async route => {
    const request = route.request()
    const url = new URL(request.url())
    const path = url.pathname
    const reply = json => route.fulfill({ json })
    if (path === '/graphql') {
      const read = parseGraphqlRequest(request.url(), { body: request.postData() })
      if (read?.op === 'LaneAddonsRelayQuery') return reply(snapshot(pkg, file, rows, sequence))
      if (read?.op === 'modelsScreenQuery') return reply({ data: { modelSettings: settings } })
      if (read?.op === 'ScheduledAutomationPageQuery' && read.vars.payloadTarget === 'lane:' + installation) {
        return reply({ data: gqlScheduledAutomationPageData(schedules, {
          activeOnlySelector: read.vars.activeOnly, payloadTargetSelector: read.vars.payloadTarget,
        }) })
      }
      return route.fallback()
    }
    if (request.method() === 'GET') {
      if (path === addons + 'webhooks') return reply({ complete: true, declarations: [] })
      if (path === addons + 'package-catalog') return reply({ root: 'preview', entries: [{
        kind: 'package', manifest_path, id: pkg.id, title: pkg.title, carried: pkg.id, revision: pkg.revision,
        description: pkg.presentation.description,
      }] })
      if (path === addons + 'package-preview' && url.searchParams.get('manifest_path') === manifest_path) {
        return reply({ manifest_path, execution_revision: 'build', package: pkg, execution: { kind: pkg.runtime }, impact })
      }
      if (file && path === declaration && url.searchParams.get('source_path') === file.source_path) return reply(file)
      if (file && path === addons + 'impact' && url.searchParams.get('installation_id') === installation) {
        return reply({ ...impact, installation_id: installation,
          source_revision: file.source_revision, desired_revision: file.desired_revision })
      }
      return route.fallback()
    }
    if (request.method() !== 'POST') {
      writes.push({ path, method: request.method() })
      return route.fulfill({ status: 405, json: { error: 'Expected POST' } })
    }
    const body = request.postDataJSON()
    if (path === addons + 'subscriptions' && body.operation === 'inspect') {
      return reply({ source_revision: null, subscriptions: [], reader_states: [] })
    }
    if (path === declaration && body.mode === 'create' && !file) {
      const spec = parseToml(body.source_text)
      writes.push({ path, body: { ...body, source_text: structuredClone(spec) } })
      file = {
        file_name: body.file_name, source_path: 'preview/' + body.file_name, source_text: body.source_text,
        installation_id: spec.id, run_id: spec.run_id, binding: spec.binding, enabled: true, webhook_ports: [],
        source_revision: 'first', desired_revision: 'applied', validation: { valid: true, messages: [] },
      }
      return reply({ write: { state: 'created', durability: 'durable' }, document: file })
    }
    writes.push({ path, body })
    if (path === modelSave) {
      settings = { ...settings, revision: 'r2', jobs: body.changes.map(change => makeJob(change.job,
        change.steps.map(step => makeStep(step.service, step.model)),
        { enabled: change.enabled, answersNow: order.answersNow })) }
      return reply({ revision: settings.revision, undo: null, warnings: [], keys_left: [] })
    }
    if (path === scheduleSave) {
      const due = new Date()
      due.setUTCHours(body.recurrence_hour, body.recurrence_minute, body.recurrence_second, 0)
      if (due.getTime() <= Date.now()) due.setUTCDate(due.getUTCDate() + 1)
      schedules.push(gqlScheduleRequestFromRest({
        schedule_id: body.schedule_id, schedule_instance_id: 'first-request', status: 'scheduled',
        requested_by: { kind: 'human_operator', id: 'example' },
        next_due_at_iso: due.toISOString(), due_at_iso: due.toISOString(), next_due_at: due.getTime() / 1000,
        recurrence_kind: body.recurrence_kind, recurrence: { kind: body.recurrence_kind,
          timezone: body.recurrence_timezone, hour: body.recurrence_hour, minute: body.recurrence_minute, second: body.recurrence_second },
        payload_target: 'lane:' + body.installation_id, payload: { kind: 'masc.lane_act', body },
      }))
      return route.fulfill({ status: 201, json: { ok: true, data: { schedule_id: body.schedule_id } } })
    }
    return route.fulfill({ status: 400, json: { error: 'Unexpected write to the preview' } })
  }
  return {
    handle, writes,
    publish(palettes) {
      assert(file?.enabled)
      rows = observations(palettes, ++sequence)
      notify({ dataset: 'lane_addons', instance_id: instance })
    },
    disable() {
      assert(file?.enabled)
      file = { ...file, enabled: false, source_revision: 'off', source_text: 'enabled = false\n' + file.source_text }
      notify({ dataset: 'lane_addon_declarations' })
    },
  }
}

async function show(page, capture, name, frame, focus) {
  await waitForColours(frame)
  await focus.evaluate(async node => {
    await document.fonts.ready
    node.scrollIntoView({ block: 'center', behavior: 'instant' })
  })
  const layout = await frame.evaluate(node => {
    const pane = node.closest('.md-detail').getBoundingClientRect()
    const clipped = [...node.querySelectorAll('input, select, button, textarea')].filter(control => {
      if (control.closest('details:not([open])')) return false
      const box = control.getBoundingClientRect()
      return box.width > 0 && (box.left < Math.max(0, pane.left) || box.right > Math.min(innerWidth, pane.right))
    }).map(control => control.getAttribute('aria-label') ?? control.tagName)
    return { width: innerWidth, overflow: node.scrollWidth - node.clientWidth, clipped }
  })
  console.info(name, layout)
  assert(layout.overflow <= 0 && !layout.clipped.length, name + ' must fit inside the installation pane')
  await capture(page, name)
}

/** Keep all three writes in this page. Its observer and preview routes live through gallery selection. */
export async function checkStudioSetup({ page, origin, size, capture, notify }) {
  const { handle, writes, publish, disable } = sample(notify)
  await page.route(url => url.origin === origin && (url.pathname === '/graphql' || url.pathname.startsWith(addons)
    || url.pathname.startsWith(modelSave) || url.pathname.startsWith('/api/v1/tools/')), handle)
  await Promise.all([
    page.waitForResponse(response => new URL(response.url()).pathname === '/api/v1/auth/events' && response.ok()),
    page.goto(origin + '/dashboard/#' + ROUTE.lanesAddons),
  ])
  await page.getByRole('button', { name: '패키지 탐색' }).click()
  await page.getByRole('button', { name: '미리보기', exact: true }).click()
  const register = page.getByTestId('addon-preview-create-declaration')
  await register.waitFor()
  assert.equal(await page.getByRole('button', { name: '등록 없이 실행' }).count(), 0)
  await register.click()
  const form = page.getByTestId('addon-create-declaration-panel')
  // Switching back to the carried Studio must not grant it a custom
  // observer's source. The saved Studio declaration is inspected below.
  const kind = form.getByLabel('패키지 지정 방식')
  await kind.selectOption('manifest_path')
  await form.getByLabel('매니페스트 경로').fill('/packages/review-join/lane.toml')
  await form.getByTestId('addon-create-runs-on-host').check()
  await form.getByLabel('설치 id', { exact: true }).fill('joint-review')
  await form.getByLabel('묶음 run_id').fill('contracts')
  await form.getByLabel('스냅샷 파일 연결').check()
  await form.getByLabel('스냅샷 소스 ID').fill('contracts')
  const path = form.getByLabel('서버의 스냅샷 경로')
  await path.fill('/exports/contracts/current-register.json')
  const observer = parseToml(await form.getByTestId('addon-create-declaration-toml').inputValue())
  assert.equal(observer.enabled, false)
  assert.deepEqual(structuredClone(observer.binding.sources), [
    { kind: 'snapshot_file', source_id: 'contracts', path: '/exports/contracts/current-register.json' },
  ])
  await show(page, capture, size + '-snapshot-register', form, path)
  await kind.selectOption('package')
  await form.getByLabel('설치 id', { exact: true }).fill(installation)
  await form.getByLabel('묶음 run_id').fill(group)
  const create = form.getByTestId('addon-create-declaration-submit')
  await show(page, capture, size + '-palette-register', form, form.getByLabel('설치 id', { exact: true }))
  assert.deepEqual(writes, [])
  await create.click()
  const models = page.getByRole('region', { name: '팔레트 만들기' })
  const connect = models.getByRole('button', { name: job + ' 모델 연결' })
  await connect.waitFor()
  assert(await connect.isDisabled())
  const spec = { id: installation, run_id: group, package: 'theme-studio', operator_authority: true,
    binding: { sources: [], records: [] } }
  const installed = { path: declaration, body: { mode: 'create', file_name: installation + '.toml', source_text: spec } }
  assert.deepEqual(writes, [installed])
  await models.getByRole('combobox', { name: '복사할 모델 순서' }).selectOption('coast')
  await models.getByText('example / spring', { exact: true }).waitFor()
  await show(page, capture, size + '-palette-model', models, connect)
  assert.deepEqual(writes, [installed])
  await connect.click()
  await models.getByRole('link', { name: /morning-room\/palette/ }).waitFor()
  await models.getByText('example / summer → example / spring', { exact: true }).waitFor()
  const connected = { path: modelSave, body: { expected_revision: 'r1',
    changes: [{ change: 'set_job', job, enabled: true, steps }] } }
  assert.deepEqual(writes, [installed, connected])

  const schedule = page.getByTestId('addon-schedules-card')
  await schedule.getByTestId('addon-schedules-empty').waitFor()
  await schedule.getByRole('button', { name: '팔레트 예약하기' }).click()
  const editor = schedule.getByTestId('addon-schedule-form')
  const save = editor.getByRole('button', { name: '예약 등록' })
  assert(await save.isDisabled())
  await editor.getByLabel('팔레트 설명').fill(brief)
  await editor.getByRole('button', { name: '매일', exact: true }).click()
  await editor.getByLabel('시간대').selectOption('UTC')
  await show(page, capture, size + '-palette-timetable', editor, editor.locator('.wk-when'))
  assert.deepEqual(writes, [installed, connected])
  await save.click()
  const saved = schedule.getByTestId('addon-schedule-row')
  await saved.waitFor()
  const scheduleId = await saved.getAttribute('data-schedule-id')
  assert(isUuid(scheduleId), 'Keep the client-generated schedule id on the stored row')
  const edit = saved.getByRole('button', { name: scheduleId + ' 수정' })
  await edit.waitFor()
  await saved.getByText(brief, { exact: true }).waitFor()
  await show(page, capture, size + '-palette-saved', saved, saved)
  await edit.click()
  assert.equal(await editor.getByLabel('팔레트 설명').inputValue(), brief)
  assert.equal(await editor.getByLabel('시간대').inputValue(), 'UTC')
  await editor.getByRole('button', { name: '매일', exact: true, pressed: true }).waitFor()
  await editor.getByRole('button', { name: '닫기', exact: true }).click()
  const scheduled = { path: scheduleSave, body: {
    schedule_id: scheduleId, installation_id: installation, action: { kind: 'compose', brief },
    recurrence_kind: 'daily', recurrence_timezone: 'UTC', recurrence_hour: 9, recurrence_minute: 0, recurrence_second: 0,
  } }
  const checkWrites = () => assert.deepEqual(writes, [installed, connected, scheduled])
  checkWrites()
  return {
    publish(palettes) {
      checkWrites()
      publish(palettes)
    },
    disable() {
      checkWrites()
      disable()
    },
  }
}
