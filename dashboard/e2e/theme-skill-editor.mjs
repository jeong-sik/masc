import assert from 'node:assert/strict'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'

// Keep the catalog one write behind while the editor receives both saves.
export async function checkSkillEditor(page, main, screenshot, wait) {
  const name = 'daily-check'
  const identity = { source_id: 'project-agents', package_id: name, name }
  const document = body => `---\nname: ${name}\ndescription: 아침 업무 점검\n---\n\n${body}\n`
  const sources = [
    document('어제 남은 할 일을 읽습니다.'),
    document('어제 남은 할 일을 먼저 확인합니다.\n담당자별로 나눠 적습니다.'),
    document('어제 남은 할 일을 먼저 확인합니다.\n담당자와 마감일을 적습니다.'),
  ]
  const versions = ['a1', 'b2', 'c3'].map(pair => pair.repeat(32))
  const reference = index => ({ identity, content_revision: versions[index] })
  const history = index => `.masc/skill-history/${versions[index]}.md`
  const reads = []
  const writes = []
  const graph = url => url.pathname === '/graphql'
  const view = url => url.pathname === '/api/v1/skills/editor/read'
  const edit = url => url.pathname === '/api/v1/skills/editor/save'
  const catalog = route => {
    const request = route.request()
    if (graphqlOperation(request.url(), { body: request.postData() }) !== 'ToolsTabSkillsQuery') return route.fallback()
    const index = Math.max(0, writes.length - 1)
    return route.fulfill({ json: { data: { skills: {
      __typename: 'SkillCatalogReady', snapshotRevision: versions[index], rejections: [],
      surfaces: [{
        __typename: 'SkillInstructionSurface', bodyBytes: Buffer.byteLength(sources[index]),
        reference: {
          identity: { sourceId: identity.source_id, packageId: name, name },
          contentRevision: versions[index],
        },
      }],
    } } } })
  }
  const read = route => {
    reads.push(route.request().postDataJSON())
    return route.fulfill({ json: {
      status: 'ready', reference: reference(0), access: 'read_write', source_text: sources[0],
    } })
  }
  const save = route => {
    const before = writes.length
    writes.push(route.request().postDataJSON())
    return route.fulfill({ json: {
      status: 'saved_and_published', previous_body_root: 'workspace',
      previous_body_path: history(before), previous_content_revision: versions[before],
      preview: { profile: { reference: reference(before + 1) }, diagnostics: [] },
    } })
  }

  await page.route(graph, catalog)
  await page.route(view, read)
  await page.route(edit, save)
  try {
    const panel = main.getByTestId('runtime-tools-tab')
    await panel.getByRole('tab', { name: '스킬', exact: true }).click(wait)
    await panel.locator('button[data-skill-key]').filter({ hasText: name }).click(wait)
    await panel.getByRole('button', { name: '원문', exact: true }).click(wait)
    const editor = panel.getByRole('textbox', { name: 'SKILL.md 원문' })
    assert.equal(await editor.inputValue(wait), sources[0])
    for (const index of [0, 1]) {
      await editor.fill(sources[index + 1], wait)
      await panel.getByRole('button', { name: '저장', exact: true }).click(wait)
      const kept = panel.getByText(history(index), { exact: true })
      await kept.waitFor(wait)
      assert.equal(await editor.inputValue(wait), sources[index + 1])
      assert.deepEqual(writes[index], { reference: reference(index), source_text: sources[index + 1] })
      if (index === 0) {
        await kept.evaluate(node => node.parentElement.scrollIntoView({ block: 'center' }))
        assert(await kept.evaluate(node => node.parentElement.scrollWidth <= node.parentElement.clientWidth))
        await screenshot('-skill')
      }
    }
    assert.deepEqual(reads, [{ reference: reference(0) }])
    assert.equal(writes.length, 2)
  } finally {
    await page.unroute(graph, catalog)
    await page.unroute(view, read)
    await page.unroute(edit, save)
  }
}
