import assert from 'node:assert/strict'
import { ROUTE } from '../src/routes/paths.ts'

// Exercise the real dashboard with local-only fixture catalogs. The HTTP suite
// covers the provider files, persistence and published Keeper Skill identities.
export async function checkSkillMarketplaces({ page, origin, size, capture, choose }) {
  const endpoint = '/api/v1/skills/marketplaces'
  const discovered = [
    { provider: 'codex', label: 'openai-curated', path: '/home/operator/.codex/.tmp/plugins' },
    { provider: 'claude', label: 'team-workflows', path: '/home/operator/.claude/plugins/marketplaces/team-workflows' },
    { provider: 'antigravity', label: '사용자 플러그인', path: '/home/operator/.gemini/config/plugins' },
  ]
  const plugin = (name, ...packages) => ({ name, packages, state: 'available', reason: null })
  const catalogs = {
    codex: { title: 'openai-curated', plugins: [
      plugin('docs', 'read-document', 'write-document'),
      plugin('sheets', 'sheets'), plugin('planning', 'issue-triage', 'sprint-planning'),
      plugin('review', 'review-pr'), plugin('calendar', 'schedule-meeting'),
      { name: 'remote', state: 'remote', packages: [], reason: '외부 저장소의 플러그인입니다.' },
    ] },
    claude: { title: 'team-workflows', plugins: [plugin('releases', 'release-notes')] },
    antigravity: { title: 'design', plugins: [plugin('studio', 'layout', 'palette')] },
  }
  const writes = []
  const revision = () => String(writes.length + 1).repeat(64)
  const registered = new Map()
  await page.route(url => url.pathname === endpoint, route => {
    const request = route.request()
    if (request.method() === 'GET') {
      const items = [...registered.values()]
      return route.fulfill({ json: {
        registered: items, revision: revision(), warnings: [],
        discovered: discovered.filter(d => !items.some(r => r.path === d.path)),
      } })
    }
    const body = request.postDataJSON()
    const { expected_revision, action, id, ...fields } = body
    assert.equal(expected_revision, revision())
    writes.push(body)
    if (action === 'remove') registered.delete(id)
    else registered.set(id, { ...registered.get(id), id, ...fields })
    return route.fulfill({ json: {
      revision: revision(), warnings: [],
      published: { active: fields.plugins?.length ?? 0, shadowed: 0, rejected: 0, unavailable: 0 },
    } })
  })
  await page.route(url => url.pathname === endpoint + '/inspect', route => {
    const { provider } = route.request().postDataJSON()
    return route.fulfill({ json: { warnings: provider === 'antigravity'
      ? [{ entry: 'archive', reason: '매니페스트 JSON 형식이 올바르지 않습니다.' }] : [], ...catalogs[provider] } })
  })
  await page.goto(origin + '/dashboard/#' + ROUTE.knowledgeSkills)
  const tab = page.getByTestId('knowledge-skills-tab')
  const button = name => tab.getByRole('button', { name, exact: typeof name === 'string' })
  const press = target => size === 'phone' ? target.tap() : target.click()
  const box = name => tab.getByRole('checkbox', { name, exact: true })
  await button('마켓플레이스').waitFor()
  await choose('glass')
  await press(button('마켓플레이스'))
  await box('docs').waitFor()
  const visit = async name => {
    const picker = tab.getByRole('combobox', { name: '출처 선택' })
    if (await picker.isVisible()) {
      const value = await picker.locator('option').filter({ hasText: name }).getAttribute('value')
      assert(value)
      await picker.selectOption(value)
    } else {
      await press(tab.getByRole('button').filter({ hasText: name }))
    }
  }
  await visit('team-workflows')
  await box('releases').waitFor()
  await visit('openai-curated')
  await press(box('docs'))
  const search = tab.getByRole('searchbox')
  await search.fill('sprint-planning')
  await press(box('planning'))
  await search.clear()
  assert(await box('docs').isChecked())
  assert.equal(await box('remote').count(), 0)
  assert.equal(writes.length, 0)
  await press(tab.locator('.sm-packages summary').first())
  const geometry = await tab.evaluate(root => {
    const surface = root.querySelector('.sm-detail')
    const inputs = surface.querySelectorAll('input[type=checkbox]')
    return {
      fits: root.scrollWidth <= root.clientWidth + 1 && surface.scrollWidth <= surface.clientWidth + 1,
      columns: [...new Set([...inputs].map(el => Math.round(el.getBoundingClientRect().left)))],
    }
  })
  assert(geometry.fits && geometry.columns.length === 1, JSON.stringify(geometry))
  console.info('Skill marketplace layout', size, geometry)
  await capture(page, size + '-skill-marketplaces')
  await press(button('등록하고 연결'))
  await button('스킬 다시 적용').waitFor()
  assert.deepEqual(writes[0], { action: 'register', id: 'codex-openai-curated',
    provider: 'codex', path: discovered[0].path, expected_revision: '1'.repeat(64), plugins: ['docs', 'planning'] })
  await press(box('docs'))
  await press(button('선택 저장'))
  await button('스킬 다시 적용').waitFor()
  assert.deepEqual(writes[1].plugins, ['planning'])
  await press(button('직접 등록'))
  await press(button('Antigravity'))
  await tab.getByLabel('MASC 서버의 폴더 경로').fill('/srv/team/design')
  await press(button('목록 확인'))
  await press(box('studio'))
  await press(tab.locator('.sm-warnings summary'))
  await capture(page, size + '-skill-marketplace-folder')
  await press(button('등록하고 연결'))
  await button('스킬 다시 적용').waitFor()
  assert.deepEqual(writes[2], { action: 'register', id: 'antigravity-design',
    provider: 'antigravity', path: '/srv/team/design', expected_revision: '3'.repeat(64), plugins: ['studio'] })
  await press(button('등록 해제'))
  assert.equal(writes.length, 3)
  await press(button('해제 확인'))
  await box('planning').waitFor()
  assert(await box('planning').isChecked())
  assert.deepEqual([...registered.keys()], ['codex-openai-curated'])
  await press(button('스킬 목록'))
  await tab.locator('button[data-skill-key]').first().waitFor()
}
