// The patch that goes on when the person has chosen: the preset, its two groups and the switch, as the guide
// says it. What it did is read from the record that masc keeps of whatever a cable carried.
import { existsSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Locator } from 'playwright'
import { expect, found, out, say, step } from './journal.ts'
import { button, label, me, picture, settled } from './looks.ts'
import { base } from './masc.ts'
import { makeKeeper } from './register.ts'
import { MAKERS, MOVER } from './script.ts'

const PRESET = 'Design Studio · 고른 시안을 화면으로', INSTALLATION = 'design-studio'
const LONGEST_SAVE_MS = 30_000
const SEATS = [['design-builders', MAKERS], ['design-users', [MOVER]]] as const

/** Those who are to sit in the two groups. */
export async function makeTheOthers(): Promise<void> {
  for (const name of [...MAKERS, MOVER]) await step(`masc keeper-create, for ${name}`, () => makeKeeper(name, '동네 빵집 저장소를 맡고 있습니다.'))
}

/** Every output of the installation, and the place that it is joined to. */
async function joined(): Promise<ReadonlyMap<string, string>> {
  const rows = me.locator('.pb-output-binding label').filter({ has: me.locator('code') })
  return new Map(await rows.evaluateAll(all => all.map(row => [row.querySelector('code')?.innerText ?? '', row.querySelector('select')?.selectedOptions[0]?.text ?? ''] as const)))
}

/** From the tabs of the dashboard to the sheet of the preset, with the installation chosen in it. */
async function openTheSheet(): Promise<Locator> {
  await me.locator('a[data-nav-id="lanes"]').click()
  await label('워크플로', 'the tabs of Lanes')
  await me.locator('a[data-subtab="workflows"]').click()
  await label('Patchbay', 'Lanes → 워크플로')
  await me.getByTestId('lanes-view-patchbay').click()
  await label('프리셋', 'Patchbay')
  await me.getByTestId('pb-preset-menu-btn').click()
  const deck = me.getByTestId('pb-preset-deck')
  await label(PRESET, 'the menu 「프리셋」', deck)
  await deck.getByText(PRESET, { exact: true }).click()
  await picture('patch-preview')
  await button('이 프리셋 적용').click()
  const sheet = me.getByTestId('pb-preset-sheet')
  await sheet.waitFor()
  await label('설치', 'the sheet of the preset', sheet)
  await sheet.locator('.pb-output-binding select').first().selectOption(INSTALLATION)
  await sheet.locator('.pb-output-binding code').first().waitFor()
  return sheet
}

const stepOf = (group: string) => me.getByTestId(`pb-preset-step-${group}`)
const seatOf = (group: string, name: string) => me.getByTestId(`pb-preset-seat-${group}-${name}`)

export async function applyThePreset(): Promise<void> {
  let sheet = await openTheSheet()
  const outputs = await joined()
  say(`  the outputs: ${[...outputs].map(([name, place]) => `${name} → ${place}`).join(' | ')}`)
  for (const name of ['picks', 'releases']) expect(`the guide: 「${name}」 is joined to 「${name} 자리」`, outputs.get(name)?.endsWith(`${name} 자리`) === true, outputs.get(name))
  expect('the guide: the others are not joined', [...outputs].every(([name, place]) => ['picks', 'releases'].includes(name) || place === '연결 안 함'))
  await stepOf('design-users').click()
  if (!(await seatOf('design-users', MOVER).waitFor({ timeout: 5000 }).then(() => true, () => false))) {
    found('the Keepers that were made while the dashboard was open cannot be chosen before the page is loaded again')
    await me.reload()
    sheet = await openTheSheet()
  }
  for (const [group, names] of SEATS) {
    await stepOf(group).click()
    for (const name of names) await seatOf(group, name).check()
    await picture(`patch-seats-${group}`)
  }
  const go = me.getByTestId('pb-preset-sheet-submit')
  say(`  the button says 「${(await go.innerText()).trim()}」`)
  await go.click()
  const refused = me.getByTestId('pb-preset-sheet-error')
  const how = await Promise.race([
    sheet.waitFor({ state: 'hidden', timeout: LONGEST_SAVE_MS }).then(() => 'saved', () => 'late'),
    refused.waitFor({ timeout: LONGEST_SAVE_MS }).then(() => 'refused', () => 'late'),
  ])
  if (how !== 'saved') throw new Error(how === 'refused' ? `the sheet refuses: ${await refused.innerText()}` : 'the sheet stays, and says nothing')
}

export async function turnItOn(): Promise<void> {
  const power = me.getByTestId('patchbay-power-state'), unsaved = me.getByTestId('patchbay-unsaved-tag')
  await power.waitFor()
  expect('the guide: the patch is saved, and off', (await power.innerText()).trim() === '꺼짐', await power.innerText())
  await me.getByRole('switch', { name: '패치 활성화' }).click()
  await unsaved.waitFor()
  await me.getByTestId('patchbay-save-btn').filter({ visible: true }).first().click()
  await unsaved.waitFor({ state: 'detached', timeout: LONGEST_SAVE_MS })
  await settled(me)
  expect('it is on', (await power.innerText()).trim() === '켜짐', await power.innerText())
  for (const told of await me.getByTestId('pb-status-line').allInnerTexts()) say(`  it says: ${told.replaceAll('\n', ' ')}`)
  await picture('patch-on', { ready: page => page.getByTestId('patchbay-patch-select') })
}

// -- What the cables carried. --

interface Passage {
  readonly at: number; readonly cable_id: string
  readonly receiver: { readonly kind: string; readonly name?: string }
  readonly outcome: { readonly kind: string; readonly reason?: string; readonly detail?: string }
}

/** One line for each time that a cable carried something: what it was, to whom, and what became of it. */
export function carried(): readonly string[] {
  const folder = join(base, '.masc/patchbay-passages')
  const days = existsSync(folder) ? readdirSync(folder, { recursive: true, encoding: 'utf8' }).filter(name => name.endsWith('.jsonl')).toSorted() : []
  return days.flatMap(day => readFileSync(join(folder, day), 'utf8').split('\n').filter(line => line !== '')).map(line => {
    const { cable_id: cable, receiver, outcome } = JSON.parse(line) as Passage
    return `${cable} → ${receiver.name ?? receiver.kind}: ${[outcome.kind, outcome.reason, outcome.detail].filter(Boolean).join(', ')}`
  })
}

/** Looks at what was carried since there were so many lines. */
export function expectCarried(what: string, since: number, cables: readonly string[]): void {
  const lines = carried().slice(since)
  for (const line of lines) say(`            ${line}`)
  const names = lines.map(line => line.split(' → ')[0] ?? '')
  expect(what, names.toSorted().join() === cables.toSorted().join() && lines.every(line => line.endsWith(': delivered')), lines.length === 0 ? 'nothing was carried' : lines.join(' | '))
}

export const keepCarried = (): void => { writeFileSync(join(out, 'carried.txt'), carried().map(line => `${line}\n`).join('')) }
