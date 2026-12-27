// Talking with a Keeper, and pressing 「승인」 whenever one stops to ask.
import type { Locator, Page } from 'playwright'
import { setTimeout as pause } from 'node:timers/promises'
import { button, go, me, picture, settled } from './looks.ts'
import { calls, jobs, over } from './model.ts'
import { found, reason, say, seconds } from './journal.ts'
import { KEEPER, MAKERS, MOVER } from './script.ts'

const LONGEST_SCENE_MS = 8 * 60_000
/** A person reads before pressing, and a card that has only just come takes no press. */
const READS_MS = 1500, LOOKS_EVERY_MS = 200, GONE_AFTER_MS = 10_000

/** From the list of Keepers, as a person goes. The name also stands in the line above the page while that Keeper asks for something. */
export async function openChat(keeper = KEEPER): Promise<void> {
  await me.locator('a[data-nav-id="keepers"]').click()
  await me.locator(`.kp-roster-row[data-keeper="${keeper}"]`).filter({ visible: true }).first().click()
  const box = me.getByLabel('Keeper 대화 입력')
  if (!(await box.waitFor({ timeout: 5000 }).then(() => true, () => false))) {
    // The list may open another tab of the Keeper than the chat.
    await go(`/keepers/${keeper}/chat`)
    await box.waitFor()
  }
}

export async function send(words: string): Promise<void> {
  await me.getByLabel('Keeper 대화 입력').fill(words)
  await button(/^보내기/).click()
}

export interface Press { readonly tool: string; readonly waited: number; readonly again: number }

/** A call that waits for the person. Above the screen the calls of all Keepers come one after the other. */
interface Asked { readonly card: Locator; readonly tool: string; readonly who?: string; readonly gone: () => Promise<boolean> }
/** Where a person meets it: in the chat, or in the line above every other screen. */
interface Place { readonly now: () => Promise<Asked | undefined>; readonly everywhere: { readonly ready: (page: Page) => Locator } }

/** On a wide screen the key that does the same stands on the button, too. Beside it stands one that opens 「승인 · 질문」. */
const YES = /^승인( (Y|\/승인))?$/

async function comesTrue(what: () => Promise<boolean>): Promise<boolean> {
  const from = performance.now()
  while (performance.now() - from < GONE_AFTER_MS) {
    if (await what()) return true
    await pause(LOOKS_EVERY_MS)
  }
  return false
}

const toolOn = async (card: Locator): Promise<string> => (await card.locator('.ap-fast-tool').allInnerTexts())[0]?.trim() ?? 'something'

const inTheChat: Place = {
  now: async () => {
    const id = await me.getByTestId('chat-approvals').locator('li[data-approval-id]').first().getAttribute('data-approval-id', { timeout: LOOKS_EVERY_MS }).catch(() => null)
    if (id === null) return undefined
    const card = me.locator(`li[data-approval-id="${id}"]`)
    return { card, tool: await toolOn(card), gone: () => comesTrue(async () => await card.count() === 0) }
  },
  everywhere: { ready: page => page.getByTestId('chat-approvals') },
}

const aboveTheScreen: Place = {
  now: async () => {
    const card = me.getByTestId('fast-approval-strip'), press = card.getByRole('button', { name: YES })
    if (!(await press.isVisible())) return undefined
    // The next one takes the same line at once. How many wait says nothing of which one it is.
    const asks = async (): Promise<string> => (await card.locator('.ap-fast-summary > :not(.ap-fast-pill)').allInnerTexts()).join(' ')
    const words = await asks(), who = [KEEPER, ...MAKERS, MOVER].find(name => words.includes(name))
    return { card, tool: await toolOn(card), ...(who && { who }), gone: () => comesTrue(async () => !(await press.isVisible()) || await asks() !== words) }
  },
  everywhere: { ready: page => page.getByTestId('fast-approval-strip') },
}

/** Stays where the person is until the Keeper has said its last word, and gives what a person was asked for meanwhile. */
export async function approveWhile(scene: string, where: 'chat' | 'above' = 'chat'): Promise<readonly Press[]> {
  const from = performance.now(), presses: Press[] = [], before = new Map(jobs), place = where === 'chat' ? inTheChat : aboveTheScreen
  let done = false
  void over(scene).then(() => { done = true })
  while (!done) {
    if (performance.now() - from > LONGEST_SCENE_MS) throw new Error(`the Keeper does not come to an end; its last call: ${JSON.stringify(calls.at(-1)?.tool)}`)
    const asked = await place.now()
    if (asked === undefined) { await pause(LOOKS_EVERY_MS); continue }
    const { card, tool, who, gone } = asked, shown = performance.now(), isFirst = presses.length === 0
    const call = calls.findLast(made => made.tool === tool && made.back === undefined && (who === undefined || made.who === who))
    say(`  ${seconds(from).padStart(8)}  ${call?.who ?? 'somebody'} asks for ${tool}, ${((shown - (call?.at ?? shown)) / 1000).toFixed(1)} s after the call`)
    if (isFirst) say((await card.innerText().catch(() => '')).split('\n').filter(line => line.trim() !== '').slice(0, 14).map(line => `            | ${line.slice(0, 200)}`).join('\n'))
    await picture(`approval-${scene}-${presses.length + 1}`, isFirst ? place.everywhere : undefined)
    await pause(READS_MS)
    let again = -1
    do {
      again++
      await card.getByRole('button', { name: YES }).click({ timeout: GONE_AFTER_MS })
        .catch((problem: unknown) => { found(`「승인」 cannot be pressed: ${reason(problem)}`) })
    } while (again < 3 && !(await gone()))
    if (again > 0) found(`one press of 「승인」 was not enough; it took ${again + 1}`)
    presses.push({ tool, waited: performance.now() - shown, again })
  }
  await settled(me)
  const judged = [...jobs].filter(([name, count]) => count > (before.get(name) ?? 0)).map(([name, count]) => `${name} ${count - (before.get(name) ?? 0)}x`)
  say(`  ${seconds(from).padStart(8)}  the Keeper has ended; 「승인」 was pressed ${presses.length} times: ${presses.map(press => press.tool).join(', ') || 'for nothing'}`)
  say(`            jobs that asked a model meanwhile: ${judged.join(', ') || 'none'}`)
  return presses
}
