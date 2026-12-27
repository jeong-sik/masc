// Talking with the Keeper, and pressing 「승인」 whenever it stops to ask.
import type { Locator, Page } from 'playwright'
import { setTimeout as pause } from 'node:timers/promises'
import { button, go, me, picture, settled } from './looks.ts'
import { calls, jobs, over } from './model.ts'
import { found, reason, say, seconds } from './journal.ts'
import { KEEPER } from './script.ts'

const LONGEST_SCENE_MS = 8 * 60_000
/** A person reads before pressing, and a card that has only just come takes no press. */
const READS_MS = 1500, LOOKS_EVERY_MS = 200, GONE_AFTER_MS = 10_000

export async function openChat(): Promise<void> {
  await me.locator('a[data-nav-id="keepers"]').click()
  await me.getByText(KEEPER, { exact: true }).filter({ visible: true }).first().click()
  const box = me.getByLabel('Keeper 대화 입력')
  if (!(await box.waitFor({ timeout: 5000 }).then(() => true, () => false))) {
    // The list may open another tab of the Keeper than the chat.
    await go(`/keepers/${KEEPER}/chat`)
    await box.waitFor()
  }
}

export async function send(words: string): Promise<void> {
  await me.getByLabel('Keeper 대화 입력').fill(words)
  await button(/^보내기/).click()
}

export interface Press { readonly tool: string; readonly waited: number; readonly again: number }

/** Where a person meets a call that waits for them: in the chat, or in the line above every other screen. */
interface Place {
  /** What stands there now, and the same thing later on. */
  readonly now: () => Promise<{ readonly card: Locator; readonly gone: () => Promise<boolean> } | undefined>
  readonly everywhere: { readonly ready: (page: Page) => Locator }
}

const goes = (card: Locator) => card.waitFor({ state: 'detached', timeout: GONE_AFTER_MS }).then(() => true, () => false)

const inTheChat: Place = {
  now: async () => {
    const id = await me.getByTestId('chat-approvals').locator('li[data-approval-id]').first().getAttribute('data-approval-id', { timeout: LOOKS_EVERY_MS }).catch(() => null)
    if (id === null) return undefined
    const card = me.locator(`li[data-approval-id="${id}"]`)
    return { card, gone: () => goes(card) }
  },
  everywhere: { ready: page => page.getByTestId('chat-approvals') },
}

const aboveTheScreen: Place = {
  now: async () => {
    const card = me.getByTestId('fast-approval-strip'), press = card.getByRole('button', { name: /^승인/ })
    return await press.isVisible() ? { card, gone: () => goes(press) } : undefined
  },
  everywhere: { ready: page => page.getByTestId('fast-approval-strip') },
}

/** Stays where the person is until the Keeper has said its last word, and gives what it was asked for. */
export async function approveWhile(scene: string, where: 'chat' | 'above' = 'chat'): Promise<readonly Press[]> {
  const from = performance.now(), presses: Press[] = [], before = new Map(jobs), place = where === 'chat' ? inTheChat : aboveTheScreen
  let done = false
  void over(scene).then(() => { done = true })
  while (!done) {
    if (performance.now() - from > LONGEST_SCENE_MS) throw new Error(`the Keeper does not come to an end; its last call: ${JSON.stringify(calls.at(-1)?.tool)}`)
    const asked = await place.now()
    if (asked === undefined) { await pause(LOOKS_EVERY_MS); continue }
    const { card, gone } = asked, shown = performance.now(), call = calls.at(-1), isFirst = presses.length === 0
    say(`  ${seconds(from).padStart(8)}  asked for ${call?.tool ?? 'a call'}, ${((shown - (call?.at ?? shown)) / 1000).toFixed(1)} s after the call`)
    if (isFirst) say((await card.innerText().catch(() => '')).split('\n').filter(line => line.trim() !== '').map(line => `            | ${line.slice(0, 200)}`).join('\n'))
    await picture(`approval-${scene}-${presses.length + 1}`, isFirst ? place.everywhere : undefined)
    await pause(READS_MS)
    let again = -1
    do {
      again++
      // On a wide screen the key that does the same stands on the button, too.
      await card.getByRole('button', { name: /^승인/ }).click({ timeout: GONE_AFTER_MS })
        .catch((problem: unknown) => { found(`「승인」 cannot be pressed: ${reason(problem)}`) })
    } while (again < 3 && !(await gone()))
    if (again > 0) found(`one press of 「승인」 was not enough; it took ${again + 1}`)
    presses.push({ tool: call?.tool ?? '?', waited: performance.now() - shown, again })
  }
  await settled(me)
  const judged = [...jobs].filter(([name, count]) => count > (before.get(name) ?? 0)).map(([name, count]) => `${name} ${count - (before.get(name) ?? 0)}x`)
  say(`  ${seconds(from).padStart(8)}  the Keeper has ended; 「승인」 was pressed ${presses.length} times: ${presses.map(press => press.tool).join(', ') || 'for nothing'}`)
  say(`            jobs that asked a model meanwhile: ${judged.join(', ') || 'none'}`)
  return presses
}
