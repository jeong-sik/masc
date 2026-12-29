/** Cross the real Dashboard TOML / OCaml parser boundary without installing
 * a patch. Synthetic Keepers are named by intended route position, so the
 * expected receivers come from the recipe, independently of the cable graph. */
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { exampleOutput, recipePorts } from '../../src/workspaces/lanes/patchbay-recipes.test-fixture'
import { events, recipes, type Recipe, type Signal } from '../../src/workspaces/lanes/recipes/catalog'
import { canSplit, compose, newRoute, scopedSignals, type Route } from '../../src/workspaces/lanes/recipes/wiring'

const suggested = new Set(recipes.flatMap(r => r.wires.map(([signal]) => signal)))
const remaining = (Object.keys(exampleOutput) as Signal[]).filter(signal => !suggested.has(signal))
const custom: Recipe = {
  id: 'additional', title: '추가 연결 시험', area: '시험', when: '추가 사건', parts: [], steps: [],
  stop: '가상 명단', proof: '추가 연결의 수신자', wires: remaining.map(signal => [signal, events[signal]]),
}
const address = (position: number) => 'receiver-' + (position + 1)
const size = Math.max(remaining.length, ...recipes.map(r => r.wires.length))
const ports = recipePorts(Array.from({ length: size }, (_, i) => address(i)))

function scenario(recipe: Recipe) {
  const id = 'recipe-' + recipe.id
  const routes = recipe.wires.map(([signal, role], index) => ({
    ...newRoute(index, role, signal, ports), target: 'keeper:' + address(index), excludeActor: false,
  }))
  const signals = [...new Set(recipe.wires.map(([signal]) => signal))]
  assert.ok(signals.length > 0, id)
  const split = signals.includes('pass') && signals.includes('reject')
  assert.equal(canSplit(routes, ports), split, id)
  const draft = compose({
    recipe, id, ports, routes, base: null, taken: [], panels: [], panel: null, isAdmin: false, goal: 'pilot', split,
  })
  if (!draft.ok) throw new Error(id + ' · ' + draft.reason)
  // Deliberately drive the intended port, even if the UI picked a different one.
  const sources = signals.map(signal => exampleOutput[signal])
  assert.equal(new Set(sources).size, signals.length, id)
  return { recipe, signals, split, input: { id, toml: draft.patch.toml, sources } }
}

interface Decision {
  readonly kind: 'wake' | 'forward' | 'links_unread' | 'quorum_short'
  readonly cables: string[]
  readonly receiver?: string
  readonly required?: number
  readonly available?: number
}

interface Observation {
  readonly from: string
  readonly enabled: Decision[]
  readonly disabled: Decision[]
  readonly withoutGoal?: Decision[]
  readonly otherGoal?: Decision[]
  readonly unreadGoal?: Decision[]
}

function verify(recipe: Recipe, signal: Signal, observed: Observation, split: boolean) {
  const expected = recipe.wires.flatMap(([event, role], i) =>
    event === signal || (signal === 'stalled' && event === 'reject') ? [{ role, receiver: address(i) }] : [])
  const where = recipe.id + ' · ' + signal
  assert.deepEqual(observed.disabled, [], where + ' · draft')
  const viaSwitch = split && (signal === 'pass' || signal === 'reject' || signal === 'stalled')
  const wakes = observed.enabled.filter(d => d.kind === 'wake')
  assert.deepEqual(wakes.map(d => d.receiver).sort(), expected.map(e => e.receiver).sort(), where)
  assert.equal(observed.enabled.filter(d => d.kind === 'forward').length, viaSwitch ? 1 : 0, where)
  assert.equal(observed.enabled.length, wakes.length + Number(viaSwitch), where)
  for (const decision of observed.enabled) assert.equal(decision.cables.length, 1, where)
  if (scopedSignals.has(signal)) {
    assert.deepEqual(observed.withoutGoal, [], where + ' · unlinked')
    assert.deepEqual(observed.otherGoal, [], where + ' · different Goal')
    assert.deepEqual(observed.unreadGoal?.map(d => d.kind), expected.map(() => 'links_unread'), where + ' · unread')
  } else {
    assert.equal(observed.withoutGoal, undefined, where + ' · unexpected Task control')
  }
  return { signal, event: events[signal], expected, viaSwitch, ...observed }
}

// The same unscoped submission goes to a three-person group. Its busy
// sender owns the Task. Only "ready" is idle. Keep these controls outside
// the recipe totals, including when the caller leaves a Goal unread.
function group(id: string, delivery: Route['delivery'], excludeActor: boolean, count: string, expected: string[]) {
  const row = { ...newRoute(0, '검토', 'submit', ports), target: 'group:builders', delivery, count, excludeActor }
  const draft = compose({ recipe: custom, id, ports, routes: [row], base: null, taken: [], panels: [], panel: null, isAdmin: false })
  if (!draft.ok) throw new Error(id + ' · ' + draft.reason)
  return { expected, input: { id, owner: 'sender', toml: draft.patch.toml, sources: [exampleOutput.submit] } }
}

const groups = [
  group('dispatch', 'dispatch_one', false, '', ['ready']),
  group('owner', 'route_owner', false, '', ['sender']),
  group('owner-excluded', 'route_owner', true, '', ['ready']),
  group('broadcast', 'broadcast', false, '', ['busy', 'ready', 'sender']),
  group('two', 'quorum', true, '2', ['busy', 'ready']),
  group('short', 'quorum', true, '3', []),
]
assert.ok(recipes.length > 0, 'No recipes to replay')
const cases = [...recipes, ...(remaining.length ? [custom] : [])].map(scenario)
const inputs = [...cases.map(c => c.input), ...groups.map(c => c.input)]
assert.equal(new Set(inputs.map(item => item.id)).size, inputs.length)
const executable = fileURLToPath(new URL('../../../_build/default/test/patchbay_recipes/patchbay_recipe_replay.exe', import.meta.url))
const raw = execFileSync(executable, [], {
  input: JSON.stringify(inputs), encoding: 'utf8', maxBuffer: 8 * 1024 * 1024,
})
const answers: { id: string; trials: Observation[] }[] = JSON.parse(raw)
assert.equal(answers.length, inputs.length)
for (const [index, input] of inputs.entries()) {
  const answer = answers[index]!
  assert.equal(answer.id, input.id)
  assert.deepEqual(answer.trials.map(t => t.from), input.sources, answer.id)
}
const routed = cases.map(({ recipe, signals, split, input }, index) => {
  const trials = answers[index]!.trials.map((observed, i) => verify(recipe, signals[i]!, observed, split))
  return {
    id: recipe.id, area: recipe.area, title: recipe.title, reference: recipe.reference ?? null,
    split, toml: input.toml, trials,
  }
})
const groupChecks = groups.map(({ expected, input }, i) => {
  const row = answers[cases.length + i]!.trials[0]!
  assert.deepEqual(row.disabled, [], input.id)
  for (const choices of [row.enabled, row.withoutGoal, row.otherGoal, row.unreadGoal]) {
    assert.ok(choices, input.id)
    if (expected.length) {
      assert.deepEqual(choices.map(d => d.kind === 'wake' ? d.receiver : d.kind).sort(), expected, input.id)
    } else {
      assert.deepEqual(choices.map(d => [d.kind, d.required, d.available]), [['quorum_short', 3, 2]], input.id)
    }
  }
  return { id: input.id, expected, toml: input.toml, ...row }
})
const results = routed.slice(0, recipes.length)
const additional = routed.slice(recipes.length)
const trials = results.flatMap(row => row.trials)
const count = (rows: readonly Observation[]) => rows.reduce((sum, row) => sum + [row.enabled, row.disabled,
  row.withoutGoal, row.otherGoal, row.unreadGoal].filter(Array.isArray).length, 0)
const summary = {
  recipes: results.length, suggestedRoutes: recipes.reduce((sum, recipe) => sum + recipe.wires.length, 0),
  events: trials.length, switchedDrafts: results.filter(row => row.split).length,
  goalComparisons: trials.filter(row => row.withoutGoal !== undefined).length,
  decisions: count(trials),
  receivingRoles: trials.reduce((sum, row) => sum + row.enabled.filter(d => d.kind === 'wake').length, 0),
  additionalSignals: remaining.length, groupChecks: groupChecks.length,
  additionalDecisions: count([...additional.flatMap(row => row.trials), ...groupChecks]),
}
if (process.argv[2]) writeFileSync(process.argv[2], JSON.stringify({ summary, results, additional, groupChecks }, null, 2) + '\n')
console.log('Patchbay · Dashboard → TOML → OCaml', summary)
