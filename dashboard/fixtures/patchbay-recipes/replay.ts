/** Cross the real Dashboard TOML / OCaml parser boundary without installing
 * a patch. Synthetic Keepers are named by intended route position, so the
 * expected receivers come from the recipe, independently of the cable graph. */
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { WAKE_OPTIONS } from '../../src/patchbay/patchbay-model'
import { activity, grade, ports as coursePorts } from '../../src/workspaces/lanes/course/activity'
import { traceEvent } from '../../src/workspaces/lanes/course/trace'
import { exampleOutput, recipePorts } from '../../src/workspaces/lanes/patchbay-recipes.test-fixture'
import { shippedPatchTemplates } from '../../src/workspaces/lanes/patchbay-server-presets.test-fixture'
import { events, modules, panelPart, recipes, steps, type Recipe, type Signal } from '../../src/workspaces/lanes/recipes/catalog'
import { panelsOf } from '../../src/workspaces/lanes/recipes/panels'
import { canFilterGoal, canScopeRoute, canSplit, compose, newRoute, type Route } from '../../src/workspaces/lanes/recipes/wiring'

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
  const goal = routes.some(route => canScopeRoute(route, ports, split)) ? 'pilot' : ''
  const draft = compose({
    recipe, id, ports, routes, base: null, taken: [], panels: [], panel: null, isAdmin: false, goal, split,
  })
  if (!draft.ok) throw new Error(id + ' · ' + draft.reason)
  // Deliberately drive the intended port, even if the UI picked a different one.
  const sources = signals.map(signal => exampleOutput[signal])
  assert.equal(new Set(sources).size, signals.length, id)
  return { recipe, signals, split, input: { id, toml: draft.patch.toml, sources } }
}

interface Decision {
  readonly kind: 'wake' | 'forward' | 'links_unread' | 'quorum_short' | 'closed' | 'unread'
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
  if (canFilterGoal(ports, exampleOutput[signal])) {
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
const course = recipes.map(recipe => {
  const task = activity(recipe)
  if (!task.ok) throw new Error(recipe.id + ' · ' + task.reason)
  const sources = [...task.events.keys()]
  assert.ok(sources.includes(task.from), 'Missing original exercise event: ' + recipe.id)
  const input = { id: task.built.patch.id, toml: task.built.patch.toml, sources,
    course: { idle: task.availability === 'unknown' ? null : task.availability === 'current' } }
  return { task, input }
})
const inputs = [...cases, ...groups, ...course].map(c => c.input)
assert.equal(new Set(inputs.map(item => item.id)).size, inputs.length)
// Same contract and cable IDs, different facts. Do not rewrite the TOML.
const comparisons = course.filter(c => c.task.availability === 'busy').flatMap(({ task, input }) =>
  ([true, null] as const).map(idle => ({ task, input: { ...input, course: { idle } } })))
const allInputs = [...inputs, ...comparisons.map(c => c.input)]
// Cover each suggested route and each available graph. The member exercises
// above remain disabled, ordinary patches with no panel preselected.
const panels = panelsOf(shippedPatchTemplates)
assert.ok(panels.length, 'No shipped panel to exercise')
const panelCases = recipes.filter(recipe => recipe.parts.includes(panelPart)).flatMap(recipe =>
  recipe.wires.flatMap(([signal, role], index) => panels.map((panel, panelIndex) => {
    const id = `check-${recipe.id}-${index + 1}-${panelIndex + 1}`
    const route = { ...newRoute(index, role, signal, ports), target: 'keeper:ready' }
    const options = {
      recipe, id, ports, routes: [route], base: null, taken: [], panels,
      panel: { key: panel.key, route: route.key, failureTarget: 'keeper:busy' },
    }
    assert.equal(compose({ ...options, isAdmin: false }).ok, false, id + ' · operator permission')
    const draft = compose({ ...options, isAdmin: true })
    if (!draft.ok) throw new Error(id + ' · ' + draft.reason)
    const request = draft.patch.cables.find(c => c.toJack === panel.input)
    assert.ok(request, id + ' · missing request')
    const input = { id, source: exampleOutput[signal], toml: draft.patch.toml }
    return { recipe: recipe.id, role, signal, templateId: panel.templateId, preset: panel.preset,
      request: request.id, collections: panel.collections, result: panel.result, input }
  })))
assert.ok(panelCases.length, 'No panel design was exercised')
const executable = fileURLToPath(new URL('../../../_build/default/test/patchbay_recipes/patchbay_recipe_replay.exe', import.meta.url))
const raw = execFileSync(executable, [], {
  input: JSON.stringify({ recipes: allInputs, panels: panelCases.map(item => item.input) }),
  encoding: 'utf8', maxBuffer: 8 * 1024 * 1024,
})
const { recipes: answers, panels: observedPanels }: {
  recipes: { id: string; trials: Observation[] }[]
  panels: { id: string; request: string; preset: string; settled: string; degraded: string }[]
} = JSON.parse(raw)
assert.equal(observedPanels.length, panelCases.length)
const panelChecks = panelCases.map((item, index) => {
  const answer = observedPanels[index]!
  assert.deepEqual(answer, { id: item.input.id, preset: item.preset, request: item.request,
    settled: 'ready', degraded: 'busy' }, item.templateId + ' · ' + item.role)
  return { ...item, answer }
})
assert.equal(answers.length, allInputs.length)
for (const [index, input] of allInputs.entries()) {
  const answer = answers[index]!
  assert.equal(answer.id, input.id)
  assert.deepEqual(answer.trials.map(t => t.from), input.sources, answer.id)
}
const routed = cases.map(({ recipe, signals, split, input }, index) => {
  const trials = answers[index]!.trials.map((observed, i) => verify(recipe, signals[i]!, observed, split))
  return {
    id: recipe.id, area: recipe.area, title: recipe.title, reference: recipe.reference ?? null,
    parts: recipe.parts, when: recipe.when, steps: recipe.steps, stop: recipe.stop, proof: recipe.proof,
    wires: recipe.wires.map(([signal, role]) => [signal, role]),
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
// Judge the course's own documents. The earlier role fixture cannot catch
// drift in the teaching ports, complementary Gates, or quiz answer key.
const exercises = [...course, ...comparisons].map(({ task, input }, i) => {
  const { trials } = answers[cases.length + groups.length + i]!
  const idle = input.course.idle
  const roster = idle === null ? 'unknown' : idle ? 'current' : 'busy'
  for (const row of trials) {
    const where = [input.id, roster, row.from].join(' · ')
    assert.deepEqual(row.disabled, [], where + ' · disabled')
    const signal = task.events.get(row.from)!
    const compare = (goal: string | null, effects: Decision[]) => {
      const { rows, switchInput } = traceEvent(task.built, coursePorts, signal, goal, roster)
      const walkthrough = switchInput ? [switchInput, ...rows] : rows
      const expected = walkthrough.flatMap(({ cable, state }) => {
        const id = cable.id + '/'
        switch (state) {
          case 'open': return [id + (cable === switchInput?.cable ? 'forward' : 'wake')]
          case 'dynamic': return [id + 'unread']
          case 'links-unread': return [id + 'links_unread']
          case 'closed': return [id + 'closed']
          case 'upstream':
          case 'outside':
          case 'other': return []
        }
      })
      const actual = effects.flatMap(d => d.cables.map(id => id + '/' + d.kind))
      assert.deepEqual(actual.sort(), expected.sort(), where + ' · goal=' + goal)
    }
    compare(task.selections.scope, row.enabled)
    if (canFilterGoal(coursePorts, signal.from)) {
      assert.ok(row.withoutGoal && row.otherGoal && row.unreadGoal, where + ' · missing Goal controls')
      compare('', row.withoutGoal)
      compare('elsewhere', row.otherGoal)
      compare(null, row.unreadGoal)
    }
  }
  if (i < course.length) {
    const event = trials.find(row => row.from === task.from)!
    const actual = task.linked && !task.goal ? event.withoutGoal! : event.enabled
    const selected = new Set(actual.filter(d => d.kind === 'wake').flatMap(d => d.cables))
    assert.ok(grade(task, selected, !selected.size, null).match, input.id + ' · engine answer was rejected')
    for (const { cable } of task.rows) {
      const changed = new Set(selected)
      if (changed.has(cable.id)) changed.delete(cable.id)
      else changed.add(cable.id)
      assert.ok(!grade(task, changed, !changed.size, null).match, input.id + ' · accepted a changed answer')
    }
  }
  return { id: input.id, toml: input.toml, roster, question: task.from, goal: task.goal,
    labels: Object.fromEntries(task.built.labels), trials }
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
  courseQuestions: course.length, courseRostersCompared: comparisons.length,
  courseEvents: exercises.reduce((n, row) => n + row.trials.length, 0),
  courseComparisons: exercises.reduce((n, row) => n + row.trials.reduce((total, trial) =>
    total + [trial.enabled, trial.withoutGoal, trial.otherGoal, trial.unreadGoal].filter(Array.isArray).length, 0), 0),
}
// Reports can read the same authored requirements and signal names that
// produced each patch without interpreting TypeScript or guessing from titles.
if (process.argv[2]) writeFileSync(process.argv[2], JSON.stringify({
  catalog: { modules, events, steps, panelPart, wake: WAKE_OPTIONS },
  summary, results, additional, groupChecks, exercises, panelChecks,
}, null, 2) + '\n')
console.log('Patchbay · Dashboard → TOML → OCaml', summary)
console.log('Panel draft routes', { panels: panels.length, checks: panelChecks.length })
