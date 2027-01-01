import assert from 'node:assert/strict'
import { test } from 'node:test'
import { start } from './program.ts'

test('the board has every element with what it lies in, and only measured boxes and visual properties leave the engine', async t => {
  const { hello, drawn, told, ask } = await start(t)
  await hello()
  const page = { mark: 'e1', tag: 'main', x: 10, y: 12, w: 220, h: 120, words: '', fill: '#11233d' }
  const letters = {
    mark: 'e4', within: 'e3', tag: 'i', x: 40.5, y: 22, w: 20.2, h: 18,
    reads: 'VS', words: 'VS', ink: '#b6c8df', family: 'system-ui', size: 16, weight: 800,
  }
  const bare = (within: string) => ({ attributes: {}, bare: { within } })
  const kept = {
    names: {},
    nodes: [page, { ...page, mark: 'sibling', w: 100 }, { ...letters, mark: 'e2', within: 'e1', tag: 'h1', words: '', reads: '' }, letters],
    built: { places: { e2: { part: 'teams', given: { private: 'leave this here' } } } },
    worn: {
      rules: [],
      looks: { e3: bare('e2'), e4: { dress: 0, attributes: { href: 'https://example.org' } } },
      dresses: [{ style: { 'font-style': 'italic', 'background-image': 'url(hidden)' } }],
    },
  }
  const facts = await drawn.put(JSON.stringify(kept))
  const { elements } = await told({ ask: 'measured', facts })
  // The letters stand in a box that has no size, and that one in the heading.
  assert.deepEqual(elements.map(({ mark, around }) => [mark, around === undefined ? undefined : elements[around]?.mark]),
    [['e1', undefined], ['sibling', undefined], ['e2', 'e1'], ['e4', 'e2']])
  const [main, , teams, vs] = elements
  assert.equal(main?.fill, '#11233d')
  assert.equal(teams?.part, 'teams')
  assert.ok(!teams.font)
  assert.deepEqual(vs, {
    mark: 'e4', tag: 'i', label: 'VS', around: 2, x: 40.5, y: 22, width: 20.2, height: 18,
    font: { family: 'system-ui', size: 16, weight: 800, style: 'italic', ink: '#b6c8df' },
  })
  assert.deepEqual(await told({ ask: 'place', facts, x: 50, y: 30 }), { mark: 'e4', say: 'i "VS"' })
  // Whoever picks the group around it hears of the group, in the same words, and where the board has it.
  for (const [mark, say] of [['e4', 'i "VS"'], ['e1', 'main']] as const) {
    const box = elements.find(one => one.mark === mark)
    assert.ok(box)
    const { x, y, width, height } = box
    assert.deepEqual(await told({ ask: 'named', facts, mark }), { say, x, y, width, height })
  }
  const nobody = await ask({ ask: 'named', facts, mark: 'e9' })
  assert.ok('no' in nobody && nobody.no.why === 'no_place')
  // Nobody could follow these outwards.
  const looks = { e5: bare('e6'), e6: bare('e5') }
  for (const broken of [
    { ...kept, nodes: [{ ...letters, within: 'e4' }] },
    { ...kept, nodes: [letters, page], worn: { ...kept.worn, looks: { e3: bare('e1') } } },
    { ...kept, nodes: [{ ...letters, within: 'e5' }], worn: { ...kept.worn, looks } },
  ]) {
    const bad = await ask({ ask: 'measured', facts: await drawn.put(JSON.stringify(broken)) })
    assert.ok('no' in bad && bad.no.why === 'unreadable')
  }
})
