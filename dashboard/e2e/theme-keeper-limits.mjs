import assert from 'node:assert/strict'
import { observerHeaders } from '../fixtures/observer/headers.ts'
import { keeperPath, ROUTE } from '../src/routes/paths.ts'

const keeper = 'dawn'
const target = `keeper:${keeper}`
const before = 'original-settings'
const after = 'modified-settings'
const table = 'keeper'
const memory = 'docker_memory'
const pids = 'docker_pids_limit'
const files = 'docker_nofile_limit'
const tmp = 'docker_tmpfs_size'
const keyOf = key => ({ table, key, full_key: `${table}.${key}` })

function field(key, current_value, min) {
  const inherited = current_value === null
  return {
    ...keyOf(key), current_value, default_value: null, shipped_value: null,
    provenance: inherited ? 'default' : 'keeper',
    value_state: inherited ? 'inherited' : 'written_unshipped',
    reload_scope: 'next_turn', secret: false, writable: true, description: '',
    ...(min === undefined ? { type: 'string' } : {
      type: 'integer', unit: 'count', range: { kind: 'integer', min_inclusive: min, max_inclusive: null },
    }),
  }
}

function schema(saved) {
  const fields = [
    field(memory, saved ? null : '512m'), field(pids, saved ? 96 : 128, 32),
    field(files, 4096, 1024), field(tmp, '64m'),
  ]
  return {
    keeper, target, file_exists: true, file_sha256: saved ? after : before,
    categories: [{ id: 'sandbox_infra', title: 'Docker', field_count: fields.length, fields }],
  }
}

const reply = (route, data) => route.fulfill({
  json: { schema_version: 1, instance_id: observerHeaders['x-masc-sse-instance-id'], generated_at_unix: Date.now() / 1000, data },
})

export async function checkKeeperLimits(page, screenshot, wait) {
  const reads = url => url.pathname === '/api/v1/config/schema' && url.searchParams.get('target') === target
  const writes = url => url.pathname === '/api/v1/config/patch'
  const submitted = []
  const read = route => reply(route, schema(submitted.length > 0))
  const write = route => {
    const request = route.request()
    submitted.push({ method: request.method(), body: request.postDataJSON() })
    return reply(route, {
      target, applied: true, changed: true, dry_run: false, before_sha256: before, new_sha256: after,
      snapshot_id: 'limits', reload_scope: 'next_turn', unified_diff: '-docker_memory = "512m"\n-docker_pids_limit = 128\n+docker_pids_limit = 96',
      validation_warnings: [],
    })
  }
  await page.route(reads, read)
  await page.route(writes, write)
  try {
    await page.evaluate(path => { location.hash = path }, keeperPath(keeper, 'config') + '?section=sandbox')
    const panel = page.locator('[data-keeper-tab="config"]')
    const input = key => panel.locator(`[data-field-key="${keyOf(key).full_key}"] input`)
    const save = panel.getByTestId('settings-save-bar').getByRole('button', { name: '저장', exact: true })
    await input(memory).fill('', wait)
    await input(pids).fill('31', wait)
    await panel.locator('input[aria-invalid=true]').waitFor(wait)
    assert(await save.isDisabled(wait))
    await input(pids).fill('31.99999999999999999', wait)
    assert(await save.isDisabled(wait))
    await input(pids).fill('96', wait)
    await input(memory).evaluate(el => el.closest('[data-field-key]').scrollIntoView({ block: 'start' }))
    assert.equal(await input(memory).inputValue(wait), '')
    assert(await save.isEnabled(wait))
    await screenshot('-docker-limits')
    await save.click(wait)
    await panel.locator(`[data-revision="${after.slice(0, 8)}"]`).waitFor(wait)
    assert.deepEqual(submitted, [{ method: 'POST', body: {
      target, expected_sha256: before, dry_run: false, changes: [
        { op: 'remove', ...keyOf(memory) }, { op: 'set_int', ...keyOf(pids), value: 96 },
      ],
    } }])
    assert.deepEqual(await Promise.all([memory, pids, files, tmp].map(key => input(key).inputValue(wait))),
      ['', '96', '4096', '64m'])
    // The phone replaces the dashboard header with the Keeper's own navigation.
    // Leave the detail using its back link before restoring the dashboard theme.
    if (await page.locator('.ap-shell').getAttribute('data-mobile') === 'true') {
      await page.locator('[data-keeper-detail-nav]').getByRole('link', { name: 'Keeper 목록', exact: true }).tap(wait)
      await page.locator(`[data-keeper-pane=list] .kp-roster-row[data-keeper="${keeper}"]`).waitFor(wait)
      assert.equal(await page.evaluate(() => location.hash), '#' + ROUTE.keepers)
    }
  } finally {
    await page.unroute(reads, read)
    await page.unroute(writes, write)
  }
}
