/** Cross the real Dashboard TOML / OCaml parser boundary without installing
 * a patch. Synthetic Keepers are named by intended route position, so the
 * expected receivers come from the recipe, independently of the cable graph. */
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { recipePorts } from '../../src/workspaces/lanes/patchbay-recipes.test-fixture'
import { events, recipes, type Recipe, type Signal } from '../../src/workspaces/lanes/recipes/catalog'
import { canSplit, compose, newRoute, scopedSignals } from '../../src/workspaces/lanes/recipes/wiring'

const address = (position: number) => 'receiver-' + (position + 1)
const ports = recipePorts(Array.from({ length: Math.max(...recipes.map(r => r.wires.length)) }, (_, i) => address(i)))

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
  const sources = [...new Set(routes.map(route => route.source))]
  assert.equal(sources.length, signals.length, id)
  return { recipe, signals, split, input: { id, toml: draft.patch.toml, sources } }
}

interface Decision {
  readonly kind: 'wake' | 'forward' | 'links_unread'
  readonly cables: string[]
  readonly receiver?: string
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

const cases = recipes.map(scenario)
assert.ok(cases.length > 0, 'No recipes to replay')
assert.equal(new Set(cases.map(c => c.input.id)).size, recipes.length)
const executable = fileURLToPath(new URL('../../../_build/default/test/patchbay_recipes/replay.exe', import.meta.url))
const raw = execFileSync(executable, [], {
  input: JSON.stringify(cases.map(c => c.input)), encoding: 'utf8', maxBuffer: 8 * 1024 * 1024,
})
const answers: { id: string; trials: Observation[] }[] = JSON.parse(raw)
assert.equal(answers.length, cases.length)
const results = cases.map(({ recipe, signals, split, input }, index) => {
  const answer = answers[index]!
  assert.equal(answer.id, input.id)
  assert.deepEqual(answer.trials.map(t => t.from), input.sources, answer.id)
  const trials = answer.trials.map((observed, i) => verify(recipe, signals[i]!, observed, split))
  return {
    id: recipe.id, area: recipe.area, title: recipe.title, reference: recipe.reference ?? null,
    split, toml: input.toml, trials,
  }
})
const trials = results.flatMap(row => row.trials)
const summary = {
  recipes: results.length, suggestedRoutes: recipes.reduce((sum, recipe) => sum + recipe.wires.length, 0),
  events: trials.length, switchedDrafts: results.filter(row => row.split).length,
  goalComparisons: trials.filter(row => row.withoutGoal !== undefined).length,
  decisions: trials.reduce((sum, row) => sum + [row.enabled, row.disabled, row.withoutGoal,
    row.otherGoal, row.unreadGoal].filter(Array.isArray).length, 0),
  receivingRoles: trials.reduce((sum, row) => sum + row.enabled.filter(d => d.kind === 'wake').length, 0),
}
if (process.argv[2]) writeFileSync(process.argv[2], JSON.stringify({ summary, results }, null, 2) + '\n')
console.log('Patchbay · Dashboard → TOML → OCaml', summary)
