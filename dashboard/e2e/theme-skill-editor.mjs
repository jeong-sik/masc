import assert from 'node:assert/strict'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'

const name = 'daily-check'
const identity = { source_id: 'project-agents', package_id: name, name }
const document = body => `---\nname: ${name}\ndescription: 아침 업무 점검\n---\n\n${body}\n`
const sources = [
  document('어제 남은 할 일을 읽습니다.'),
  document('어제 남은 할 일을 먼저 확인합니다.\n담당자별로 나눠 적습니다.'),
  document('어제 남은 할 일을 먼저 확인합니다.\n담당자와 마감일을 적습니다.'),
  document('이전 원문과 보관본을 먼저 비교합니다.'),
]
const versions = ['a1', 'b2', 'c3', 'd4'].map(pair => pair.repeat(32))

/** The list as it stands after the given number of saves. */
export const skillCatalog = saves => ({ skills: {
  __typename: 'SkillCatalogReady', snapshotRevision: versions[saves], shadows: [], rejections: [],
  surfaces: [{
    __typename: 'SkillInstructionSurface', bodyBytes: Buffer.byteLength(sources[saves]),
    reference: {
      identity: { sourceId: identity.source_id, packageId: name, name },
      contentRevision: versions[saves],
    },
  }],
} })

// A refused write cannot advance the editor or the deliberately lagging list.
export async function checkSkillEditor(page, main, screenshot, wait) {
  const reference = index => ({ identity, content_revision: versions[index] })
  const history = index => `.masc/skill-history/${versions[index]}.md`
  const reads = []
  const writes = []
  let published = 0
  let archiveMismatch = false
  let refusedRequest = null
  const graph = url => url.pathname === '/graphql'
  const view = url => url.pathname === '/api/v1/skills/editor/read'
  const edit = url => url.pathname === '/api/v1/skills/editor/save'
  const catalog = route => {
    const request = route.request()
    if (graphqlOperation(request.url(), { body: request.postData() }) !== 'SkillsTabQuery') return route.fallback()
    return route.fulfill({ json: { data: skillCatalog(Math.max(0, published - 1)) } })
  }
  const read = route => {
    reads.push(route.request().postDataJSON())
    return route.fulfill({ json: {
      status: 'ready', reference: reference(0), access: 'read_write', source_text: sources[0],
    } })
  }
  const save = route => {
    writes.push(route.request().postDataJSON())
    if (archiveMismatch) {
      refusedRequest = route.request()
      return route.fulfill({ status: 500, json: {
        ok: false, code: 'previous_body_not_saved', reason: 'archive_mismatch',
        error: 'The archived text does not match its revision.',
      } })
    }
    const before = published++
    return route.fulfill({ json: {
      status: 'saved_and_published', previous_body_root: 'workspace',
      previous_body_path: history(before), previous_content_revision: versions[before],
      preview: { reference: reference(before + 1) },
    } })
  }

  await page.route(graph, catalog)
  await page.route(view, read)
  await page.route(edit, save)
  try {
    const panel = main.getByTestId('knowledge-skills-tab')
    await panel.locator('button[data-skill-key]').filter({ hasText: name }).click(wait)
    await panel.getByRole('button', { name: '원문', exact: true }).click(wait)
    const editor = panel.getByRole('textbox', { name: 'SKILL.md 원문' })
    const submit = panel.getByRole('button', { name: '저장', exact: true })
    assert.equal(await editor.inputValue(wait), sources[0])
    for (const index of [0, 1]) {
      await editor.fill(sources[index + 1], wait)
      await submit.click(wait)
      const kept = panel.getByText(history(index), { exact: true })
      await kept.waitFor(wait)
      assert.equal(await editor.inputValue(wait), sources[index + 1])
      assert.deepEqual(writes[index], { reference: reference(index), source_text: sources[index + 1] })
      if (index === 0) {
        await kept.evaluate(node => node.parentElement.scrollIntoView({ block: 'center' }))
        assert(await kept.evaluate(node => node.parentElement.scrollWidth <= node.parentElement.clientWidth))
        assert(await submit.evaluate(button => {
          const { x, y, width, height } = button.getBoundingClientRect()
          return button.contains(button.ownerDocument.elementFromPoint(x + width / 2, y + height / 2))
        }), 'the save result must not cover the next save')
        await screenshot('-skill')
      }
    }
    assert.deepEqual(reads, [{ reference: reference(0) }])
    assert.equal(writes.length, 2)
    const unsaved = sources[3]
    archiveMismatch = true
    await editor.fill(unsaved, wait)
    await submit.click(wait)
    const refusal = panel.getByRole('alert').filter({ hasText: '두 파일을 그대로' })
    await refusal.waitFor(wait)
    assert.deepEqual(writes[2], { reference: reference(2), source_text: unsaved })
    const rejected = await refusedRequest.response()
    assert.equal(rejected.status(), 500)
    assert.equal((await rejected.json()).code, 'previous_body_not_saved')
    assert.equal(await editor.inputValue(wait), unsaved)
    assert(await submit.isEnabled())
    await refusal.scrollIntoViewIfNeeded(wait)
    await screenshot('-skill-refused')
    archiveMismatch = false
    await submit.click(wait)
    await panel.getByText(history(2), { exact: true }).waitFor(wait)
    assert.equal(writes.length, 4)
    assert.deepEqual(writes[3], writes[2])
    assert.equal(await editor.inputValue(wait), unsaved)
    assert.equal(await refusal.count(), 0)
    return rejected
  } finally {
    await page.unroute(graph, catalog)
    await page.unroute(view, read)
    await page.unroute(edit, save)
  }
}
