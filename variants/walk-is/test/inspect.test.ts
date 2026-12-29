import assert from 'node:assert/strict'
import { test } from 'node:test'
import { start } from './program.ts'

test('the board and a pin agree, and only measured parents and visual properties leave the engine', async t => {
  const { hello, drawn, told, ask } = await start(t)
  await hello()
  const page = { mark: 'e1', tag: 'main', x: 10, y: 12, w: 220, h: 120, words: '', fill: '#11233d' }
  const letters = {
    mark: 'e4', within: 'e3', tag: 'i', x: 40.5, y: 22, w: 20.2, h: 18,
    reads: 'VS', words: 'VS', ink: '#b6c8df', family: 'system-ui', size: 16, weight: 800,
  }
  const kept = {
    nodes: [page, { ...page, mark: 'sibling', w: 100 }, { ...letters, mark: 'e2', within: 'e1', tag: 'h1', words: '', reads: '' }, letters],
    built: { places: { e2: { part: 'teams', given: { private: 'leave this here' } } } },
    worn: {
      looks: { e3: { bare: { within: 'e2' } }, e4: { dress: 0, attributes: { href: 'https://example.org' } } },
      dresses: [{ style: { 'font-style': 'italic', 'background-image': 'url(hidden)' } }],
    },
  }
  const point = { facts: await drawn.put(JSON.stringify(kept)), x: 50, y: 30 }
  const { path } = await told({ ask: 'inspect', ...point })
  assert.deepEqual(path.map(node => node.mark), ['e1', 'e2', 'e4'])
  assert.equal(path[0]?.fill, '#11233d')
  assert.equal(path[1]?.part, 'teams')
  assert.ok(!path[1]?.font)
  assert.deepEqual(path[2], {
    mark: 'e4', tag: 'i', label: 'VS', x: 40.5, y: 22, width: 20.2, height: 18,
    font: { family: 'system-ui', size: 16, weight: 800, style: 'italic', ink: '#b6c8df' },
  })
  assert.deepEqual(await told({ ask: 'place', ...point }), { mark: 'e4', say: 'i "VS"' })
  // Whoever picks the group around it hears of the group, in the same words, and where the board has it.
  for (const [mark, say] of [['e4', 'i "VS"'], ['e1', 'main']] as const) {
    const box = path.find(one => one.mark === mark)
    assert.ok(box)
    const { x, y, width, height } = box
    assert.deepEqual(await told({ ask: 'named', facts: point.facts, mark }), { say, x, y, width, height })
  }
  const nobody = await ask({ ask: 'named', facts: point.facts, mark: 'e9' })
  assert.ok('no' in nobody && nobody.no.why === 'no_place')
  assert.deepEqual(await told({ ask: 'inspect', ...point, x: 0 }), { path: [] })
  const loop = { ...kept, nodes: [{ ...letters, within: 'e4' }] }
  const bad = await ask({ ask: 'inspect', ...point, facts: await drawn.put(JSON.stringify(loop)) })
  assert.ok('no' in bad && bad.no.why === 'unreadable')
})
