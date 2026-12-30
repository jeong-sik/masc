import assert from 'node:assert/strict'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { settingsPagePath } from '../src/workspaces/settings/settings-catalog.ts'
import { ROUTE } from '../src/routes/paths.ts'

// A large listing on the built dashboard, with synthetic local paths and
// responses. The HTTP suite publishes to a real temporary Keeper catalog.
function examplePlugins() {
  const plugin = (name, display_name, description, packages) =>
    ({ name, display_name, description, packages, state: 'available', reason: null })
  const folders = (prefix, count) => Array.from({ length: count }, (_, i) => prefix + '-' + (i + 1))
  const plugins = [
    plugin('figma', 'Figma', '디자인을 코드로 옮기고 컴포넌트와 디자인 시스템을 연결합니다.',
      ['design-to-code', 'code-connect', 'component-library', 'prototype', 'design-tokens',
        'figjam', 'export-assets', 'layout', 'icons', 'typography', 'spec', 'slides']),
    plugin('notion', 'Notion', '페이지를 검색하고 회의 내용을 문서로 정리합니다.',
      ['meeting-notes', 'project-wiki', 'research', 'actions']),
    plugin('linear', 'Linear', '이슈를 분류하고 스프린트 계획을 세웁니다.',
      ['sprint-planning', 'triage', 'milestones', 'roadmap', 'issues', 'backlog']),
    plugin('canva', 'Canva', '브랜드 자료로 발표 자료와 소셜 이미지를 만듭니다.', ['presentation', 'social']),
    plugin('atlassian', 'Atlassian', 'Jira 이슈와 Confluence 문서를 함께 조회합니다.', folders('team', 7)),
    plugin('sentry', 'Sentry', '배포 이후 발생한 오류를 조사합니다.', folders('issue', 3)),
    plugin('stripe', 'Stripe', '결제 흐름과 구독 상태를 확인합니다.', folders('billing', 3)),
    plugin('vercel', 'Vercel', '프로젝트의 배포 상태와 로그를 확인합니다.', folders('deploy', 5)),
  ]
  // Search the last package across hundreds of folders without opening each plugin.
  for (let n = 1; n <= 38; n++) {
    const id = 'studio-' + n
    plugins.push(plugin(id, 'Studio ' + n, '팀별 작업 도구', folders(id + '-package', n === 38 ? 21 : 12)))
  }
  plugins.push({ name: 'remote', state: 'remote', packages: [], reason: '외부 저장소의 플러그인입니다.' })
  for (let i = 1; i <= 18; i++) {
    plugins.push({ name: 'tools-' + i, state: 'no_skills', packages: [], reason: '로컬 스킬 폴더가 없습니다.' })
  }
  return plugins
}

// Two plugins publish the same name. Only the first has an alias folder.
// Opening either one must read its own revision, never the other's body.
async function importedCatalog(page) {
  const name = 'supabase-postgres-best-practices'
  const alias = 'supabase-best-practices'
  const entries = [
    ['build-web-apps', alias, name, '쿼리의 실행 계획을 확인합니다.\n\n---\n\n[인덱스 확인](#index)'],
    ['supabase', name, name, '데이터베이스의 인덱스를 검토합니다.'],
    ['figma', 'figma-use', 'figma-use', '디자인 파일을 읽습니다.'],
    ['cloudflare', 'cloudflare', 'cloudflare', '배포 설정을 확인합니다.'],
    ['build-web-apps', 'shadcn-best-practices', 'shadcn', '컴포넌트 구성을 확인합니다.'],
  ].map(([plugin, packageId, name, body], i) => {
    const sourceId = 'market.codex-studio.0.' + plugin
    const contentRevision = String(i + 1).repeat(64)
    const instructions = `\n# ${name}\n\n${body}\n`
    // A Markdown link inside the header is metadata, even on a CRLF file.
    const header = `---\r\nname: ${name}\r\ndescription: "[가져온 스킬](#metadata)"\r\n---\r\n`
    const source = header + instructions
    const reference = { identity: { source_id: sourceId, package_id: packageId, name }, content_revision: contentRevision }
    const surface = {
      __typename: 'SkillInstructionSurface', bodyBytes: Buffer.byteLength(instructions),
      reference: { identity: { sourceId, packageId, name }, contentRevision },
    }
    return { source, reference, surface }
  })
  const reads = []
  const checks = []
  await page.route(url => url.pathname === '/graphql', route => {
    const request = route.request()
    if (graphqlOperation(request.url(), { body: request.postData() }) !== 'SkillsTabQuery') return route.fallback()
    return route.fulfill({ json: { data: { skills: {
      __typename: 'SkillCatalogReady', snapshotRevision: 'a'.repeat(64),
      // Deliberately show the shadowed row first. Its position confers no priority.
      surfaces: entries.map(entry => entry.surface).reverse(),
      shadows: [{ winner: entries[0].surface.reference.identity }],
      rejections: [{ kind: 'DOCUMENT_REJECTED', sourceId: 'team', packageId: 'manual-only',
        diagnostics: ['SKILL.md frontmatter field "disable-model-invocation" must be the boolean false for this import'] }],
    } } } })
  })
  await page.route(url => url.pathname === '/api/v1/skills/editor/read', route => {
    const { reference } = route.request().postDataJSON()
    reads.push(reference)
    const entry = entries.find(item => item.reference.content_revision === reference.content_revision)
    assert.deepEqual(reference, entry.reference)
    return route.fulfill({ json: { status: 'ready', reference, access: 'read_only', source_text: entry.source } })
  })
  await page.route(url => url.pathname === '/api/v1/skills/editor/preview', route => {
    const body = route.request().postDataJSON()
    checks.push(body)
    return route.fulfill({ json: { status: 'valid', preview: { reference: body.reference } } })
  })
  return { entries, reads, checks, alias }
}

export async function checkSkillMarketplaces({ page, origin, size, capture, choose }) {
  const endpoint = '/api/v1/skills/marketplaces'
  const discovered = [
    { provider: 'codex', label: 'openai-curated', path: '/home/operator/.codex/.tmp/plugins' },
    ...['team-workflows', 'claude-plugins-official', 'document-skills', 'design-studio', 'product', 'engineering']
      .map(label => ({ provider: 'claude', label, path: '/home/operator/.claude/plugins/marketplaces/' + label })),
    { provider: 'antigravity', label: '사용자 플러그인', path: '/home/operator/.gemini/config/plugins' },
  ]
  const available = (name, ...packages) => ({ name, packages, state: 'available', reason: null })
  const catalogs = {
    codex: { title: 'openai-curated', plugins: examplePlugins() },
    claude: { title: 'team-workflows', plugins: [available('releases', 'release-notes')] },
    antigravity: { title: 'design', plugins: [available('studio', 'layout', 'palette')] },
  }
  const writes = []
  const previews = []
  let listings = 0
  const resources = []
  page.on('request', request => {
    const url = new URL(request.url())
    if (request.resourceType() === 'script' || request.resourceType() === 'stylesheet') resources.push(url.pathname)
  })
  const revision = () => String(writes.length + 1).repeat(64)
  const registered = new Map()
  await page.route(url => url.pathname === endpoint, route => {
    const request = route.request()
    if (request.method() === 'GET') {
      listings++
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
    const { provider, path } = route.request().postDataJSON()
    previews.push(path)
    if (path === discovered.at(-1).path) {
      return route.fulfill({ json: { title: 'plugins', plugins: [], warnings: [] } })
    }
    return route.fulfill({ json: { warnings: provider === 'antigravity'
      ? [{ entry: 'archive', reason: '매니페스트 JSON 형식이 올바르지 않습니다.' }] : [], ...catalogs[provider] } })
  })
  const imported = await importedCatalog(page)
  await page.goto(origin + '/dashboard/#' + ROUTE.knowledgeSkills)
  const tab = page.getByTestId('knowledge-skills-tab')
  const button = name => tab.getByRole('button', { name, exact: typeof name === 'string' })
  const press = target => size === 'phone' ? target.tap() : target.click()
  const box = name => tab.getByRole('checkbox', { name, exact: true })
  await button('마켓플레이스').waitFor()
  await choose('glass')
  assert.equal(listings, 0)
  assert.deepEqual(previews, [])
  const asset = /\/skill-marketplaces-[^/]+\.(?:js|css)$/
  assert.deepEqual(resources.filter(name => asset.test(name)), [])
  const before = resources.length
  // Lose one split stylesheet on desktop. The editor and view switch must
  // survive, and retry must load the styles and open the same marketplace.
  if (size === 'desktop') {
    await page.route(url => asset.test(url.pathname) && url.pathname.endsWith('.css'),
      route => route.abort('failed'), { times: 1 })
  }
  await press(button('마켓플레이스'))
  if (size === 'desktop') {
    await button('다시 시도').waitFor()
    assert.equal(listings, 0)
    assert.equal(await button('마켓플레이스').getAttribute('aria-pressed'), 'true')
    await press(button('다시 시도'))
  }
  await box('figma').waitFor()
  assert.equal(listings, 1)
  assert(resources.slice(before).some(name => asset.test(name) && name.endsWith('.js')))
  assert.deepEqual(previews, [discovered[0].path])
  console.info('Resources fetched on marketplace open', size, resources.slice(before))
  const visit = async name => {
    const picker = tab.getByRole('combobox', { name: '출처 선택' })
    if (await picker.isVisible()) {
      const value = await picker.locator('option').filter({ hasText: name }).getAttribute('value')
      assert(value)
      await picker.selectOption(value)
    } else {
      await press(tab.locator('.sm-source').filter({ hasText: name }))
    }
  }
  const search = tab.getByRole('searchbox')
  assert.equal(await tab.getByRole('list', { name: '포함된 스킬 폴더' }).count(), 0)
  await search.fill('studio-38-package-21')
  await box('studio-38').waitFor()
  await box('figma').waitFor({ state: 'detached' })
  await search.clear()
  await press(box('figma'))
  await search.fill('sprint-planning')
  await box('figma').waitFor({ state: 'detached' })
  await press(box('linear'))
  await search.clear()
  await box('figma').waitFor()
  assert(await box('linear').isChecked())
  assert(await box('figma').isChecked())
  assert.equal(writes.length, 0)
  const geometry = await tab.evaluate(root => {
    const surface = root.querySelector('.sm-detail')
    const inputs = surface.querySelectorAll('input[type=checkbox]')
    const actions = surface.querySelector('.sm-actions')
    return {
      fits: root.scrollWidth <= root.clientWidth + 1 && surface.scrollWidth <= surface.clientWidth + 1,
      actionsVisible: actions.getBoundingClientRect().bottom <= root.getBoundingClientRect().bottom + 1,
      columns: [...new Set([...inputs].map(el => Math.round(el.getBoundingClientRect().right)))],
    }
  })
  console.info('Skill marketplace layout', size, geometry)
  await capture(page, size + '-skill-marketplaces')
  assert(geometry.fits && geometry.actionsVisible, JSON.stringify(geometry))
  await press(button(/^figma 스킬 폴더/))
  const dialog = page.getByRole('dialog')
  await dialog.getByRole('listitem').first().waitFor()
  await capture(page, size + '-skill-marketplace-packages')
  await dialog.getByRole('searchbox').fill('design-to-code')
  assert.equal(await dialog.getByRole('listitem').count(), 1)
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'detached' })
  await press(button(/^선택\s+2$/))
  assert.equal(await box('notion').count(), 0)
  await press(button(/^linear 스킬 폴더/))
  await press(button('선택 해제'))
  await box('linear').waitFor({ state: 'detached' })
  await page.waitForFunction(() => document.activeElement === document.querySelector('.sm-browser [type="search"]'))
  await press(button(/^연결 가능\s+46$/))
  await press(box('linear'))
  await visit('team-workflows')
  await press(button('계속 편집'))
  assert.deepEqual(previews, [discovered[0].path])
  assert(await box('linear').isChecked())
  await press(button('출처 정보'))
  await tab.getByLabel('출처 ID').fill('codex-studio')
  await press(button('완료'))
  await press(button('스킬 목록'))
  await tab.locator('button[data-skill-key]').first().waitFor()
  await press(button('마켓플레이스'))
  await box('figma').waitFor()
  assert(await box('figma').isChecked() && await box('linear').isChecked())
  await press(button('출처 정보'))
  assert.equal(await tab.getByLabel('출처 ID').inputValue(), 'codex-studio')
  await press(button('완료'))
  await press(button('등록하고 연결'))
  await button('스킬 다시 적용').waitFor()
  assert.deepEqual(writes[0], { action: 'register', id: 'codex-studio',
    provider: 'codex', path: discovered[0].path, expected_revision: '1'.repeat(64), plugins: ['figma', 'linear'] })
  await press(box('figma'))
  await press(button('선택 저장'))
  await button('스킬 다시 적용').waitFor()
  assert.deepEqual(writes[1].plugins, ['linear'])
  await visit('team-workflows')
  await box('releases').waitFor()
  await visit('사용자 플러그인')
  await button('다시 확인').waitFor()
  assert.equal(await button('출처만 등록').count(), 0)
  await capture(page, size + '-skill-marketplace-empty')
  await press(button('직접 등록'))
  await press(button('Antigravity'))
  await tab.getByLabel('MASC 서버의 폴더 경로').fill('/srv/team/design')
  await capture(page, size + '-skill-marketplace-folder')
  await press(button('목록 확인'))
  await press(box('studio'))
  await tab.locator('details.sm-issue summary').click()
  await press(button('등록하고 연결'))
  await button('스킬 다시 적용').waitFor()
  await press(button('출처 정보'))
  await press(button('등록 해제'))
  await button('해제 확인').waitFor()
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'detached' })
  await page.waitForFunction(() => document.activeElement === document.querySelector('.sm-info'))
  assert.equal(writes.length, 3)
  await press(button('출처 정보'))
  await press(button('등록 해제'))
  await press(button('해제 확인'))
  // The removed folder was manual, so the first registered source resumes.
  await box('linear').waitFor()
  assert(await box('linear').isChecked())
  assert.deepEqual([...registered.keys()], ['codex-studio'])
  const holdsFocus = () => tab.evaluate(root => root.contains(document.activeElement))
  assert(await holdsFocus())
  // Reading the sources again removes the button that asked for it.
  const listed = page.waitForResponse(response => new URL(response.url()).pathname === endpoint)
  await press(button('다시 불러오기'))
  await listed
  await box('linear').waitFor()
  assert(await holdsFocus())

  // Reapplying has no draft, while a changed selection has a discard dialog.
  // Both paths remove the conflict banner when the operator reloads.
  const market = tab.getByRole('region', { name: '스킬 마켓플레이스' })
  const active = target => target.evaluate(el => el === document.activeElement)
  const savedCount = writes.length
  for (const edited of [false, true]) {
    if (edited) await press(box('figma'))
    const conflict = Promise.withResolvers()
    await page.route(url => url.pathname === endpoint, async route => {
      const request = route.request()
      assert.equal(request.method(), 'POST')
      assert.equal(request.postDataJSON().action, 'select')
      assert.deepEqual(request.postDataJSON().plugins, edited ? ['linear', 'figma'] : ['linear'])
      await conflict.promise
      await route.fulfill({ status: 409, json: { code: 'revision_conflict', error: 'Changed' } })
    }, { times: 1 })
    try {
      await button(edited ? '선택 저장' : '스킬 다시 적용').press('Enter')
      await button('저장 중…').waitFor()
      assert(await active(market), 'keyboard focus while the editor is disabled')
      await button('마켓플레이스').focus()
    } finally {
      conflict.resolve()
    }
    const retry = tab.getByRole('alert').getByRole('button', { name: '다시 불러오기' })
    await retry.waitFor()
    assert(await active(button('마켓플레이스')), 'keep user focus outside the editor on a late response')
    if (edited) {
      await retry.press('Enter')
      await button('계속 편집').press('Enter')
      await dialog.waitFor({ state: 'detached' })
      assert(await active(retry), 'cancel returns to the conflict banner')
      assert(await box('figma').isChecked())
    }
    const refreshed = page.waitForResponse(r => new URL(r.url()).pathname === endpoint && r.request().method() === 'GET')
    await retry.press('Enter')
    if (edited) await button('변경 버리기').press('Enter')
    await refreshed
    await retry.waitFor({ state: 'detached' })
    await box('linear').waitFor()
    assert(await box('linear').isChecked())
    assert(!await box('figma').isChecked())
    assert.equal(writes.length, savedCount)
    assert(await active(market), edited ? 'keyboard focus after discarding edits' : 'keyboard focus after reapplying')
  }
  await press(button('스킬 목록'))
  const rows = tab.locator('button[data-skill-key]')
  await rows.first().waitFor()
  const rejected = tab.getByTestId('skills-rejected')
  assert.equal(await rejected.locator('li').isVisible(), false)
  await press(rejected.locator('summary'))
  await rejected.getByText('manual-only').waitFor()
  await press(rejected.locator('summary'))
  const filter = tab.getByRole('searchbox', { name: '스킬 이름, 폴더 또는 출처 검색' })
  await filter.fill(imported.alias)
  const [first, second] = imported.entries
  await rows.getByText(second.reference.identity.source_id).waitFor({ state: 'detached' })
  await rows.getByText(first.reference.identity.source_id).waitFor()
  assert.equal(await rows.count(), 1)
  assert.deepEqual(imported.reads, [])
  await press(rows)
  const location = tab.locator('.kn-skill-location')
  await location.getByText(imported.alias, { exact: true }).waitFor()
  await tab.locator('a[href="#index"]').waitFor()
  assert.equal(await tab.locator('a[href="#metadata"]').count(), 0)
  assert(await button('저장').isDisabled())
  await press(button('미리보기 검증'))
  await tab.getByText('검증 통과', { exact: true }).waitFor()
  assert.deepEqual(imported.checks, [{ reference: first.reference, source_text: first.source }])
  await filter.fill('Supabase')
  await rows.getByText(second.reference.identity.source_id).waitFor()
  assert.equal(await rows.count(), 2)
  await filter.blur()
  await tab.locator('.kn-skill-catalog').scrollIntoViewIfNeeded()
  assert(await tab.locator('.rt-skills-split').evaluate(el => el.scrollWidth <= el.clientWidth + 1))
  await capture(page, size + '-skill-imports')
  await filter.fill(second.reference.identity.source_id)
  await rows.getByText(first.reference.identity.source_id).waitFor({ state: 'detached' })
  await press(rows)
  await location.getByText(second.reference.identity.source_id).waitFor()
  await press(button('원문'))
  const editor = tab.getByRole('textbox', { name: 'SKILL.md 원문' })
  assert.equal(await editor.inputValue(), second.source.replaceAll('\r\n', '\n'))
  assert(await editor.evaluate(el => el.readOnly))

  // The winning entry is still reachable when filtered out of the list.
  await press(button('기본 스킬 열기'))
  await location.getByText(first.reference.identity.source_id).waitFor()
  assert.equal(await rows.count(), 2)
  assert.deepEqual(imported.reads, [first.reference, second.reference, first.reference])
  await checkDiscoverySetting({ page, origin, size, capture, press })
}

// An operator can switch an existing explicit list to deferred discovery.
// Keep the change in the fixture and check the value sent to the server.
async function checkDiscoverySetting({ page, origin, size, capture, press }) {
  let value = 'names'
  const before = 'a'.repeat(64)
  const after = 'b'.repeat(64)
  let instance
  const patches = []
  await page.route(url => url.pathname === '/api/v1/config/schema', async route => {
    const schema = await (await route.fetch()).json()
    instance = schema.instance_id
    schema.data.file_sha256 = value === 'names' ? before : after
    schema.data.categories.push({
      id: 'skills', title: 'Skills', field_count: 1, fields: [{
        table: 'skills', key: 'available-list', full_key: 'skills.available-list', type: 'enum',
        current_value: value, default_value: 'deferred', shipped_value: 'deferred',
        provenance: 'project', value_state: value === 'names' ? 'written_unlike_shipped' : 'written_as_shipped',
        reload_scope: 'hot_reload', secret: false, writable: true,
        enum_values: ['deferred', 'names', 'names-and-descriptions'],
      }],
    })
    return route.fulfill({ json: schema })
  })
  await page.route(url => url.pathname === '/api/v1/config/patch', route => {
    const patch = route.request().postDataJSON()
    patches.push(patch)
    if (!patch.dry_run) value = patch.changes[0].value
    return route.fulfill({ json: {
      schema_version: 1, instance_id: instance, generated_at_unix: Date.now() / 1000,
      data: {
        applied: !patch.dry_run, dry_run: patch.dry_run, target: 'runtime', changed: true,
        before_sha256: before, new_sha256: after, snapshot_id: patch.dry_run ? null : 'saved-skills',
        reload_scope: 'hot_reload', unified_diff: '-available-list = "names"\n+available-list = "deferred"',
      },
    } })
  })
  const address = origin + '/dashboard/#' + settingsPagePath('memory', 'skills')
  await page.goto(address)
  const select = page.locator('[data-field-key="skills.available-list"] select')
  await select.waitFor()
  assert.equal(await select.inputValue(), 'names')
  await select.selectOption('deferred')
  const save = page.getByTestId('settings-save-bar')
  await press(save.getByRole('button', { name: '바뀌는 것 보기' }))
  await save.getByRole('button', { name: '바뀌는 것 접기' }).waitFor()
  await select.scrollIntoViewIfNeeded()
  await capture(page, size + '-skill-discovery')
  await press(save.getByRole('button', { name: '저장', exact: true }))
  await page.getByTestId('settings-apply-receipt').waitFor()
  assert.deepEqual(patches.map(p => p.dry_run), [true, false])
  for (const patch of patches) {
    assert.equal(patch.target, 'runtime')
    assert.equal(patch.expected_sha256, before)
    assert.equal(patch.changes.length, 1)
    const { op, table, key, value } = patch.changes[0]
    assert.deepEqual([op, table, key, value], ['set_string', 'skills', 'available-list', 'deferred'])
  }
  await page.reload()
  await select.waitFor()
  assert.equal(await select.inputValue(), 'deferred')
}
