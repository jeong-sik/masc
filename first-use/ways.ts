// What several parts of the walk do: waiting for what a Keeper reads, and going to a question or to the story.
import { pagesAreThere } from './board.ts'
import { say, seconds, step } from './journal.ts'
import { label, me, picture } from './looks.ts'
import { calls, heard, type Made } from './model.ts'
import { openBoard } from './request.ts'
import { openStory } from './take-home.ts'

/** Waits for something that no element on the screen tells of. */
export async function until(holds: () => boolean, longest: number): Promise<boolean> {
  const began = performance.now()
  while (!holds() && performance.now() - began < longest) await me.waitForTimeout(250)
  return holds()
}

/** What the person said has to come to the Keeper by itself. Gives it as the Keeper reads it. */
export async function reaches(scene: string): Promise<string> {
  const from = performance.now(), isThere = await until(() => heard.has(scene), 60_000)
  if (!isThere) throw new Error('no request of the Keeper holds what the person wrote')
  say(`  ${seconds(from).padStart(8)}  the Keeper reads it:\n${heard.get(scene)!.split('\n').map(line => `    | ${line}`).join('\n')}`)
  return heard.get(scene)!
}

/** From where masc keeps its questions to the board. */
export async function openQuestion(): Promise<void> {
  await me.locator('a[data-nav-id="work"]').click()
  if (!wasThere) await label('승인 · 질문', 'the tabs of 작업')
  wasThere = true
  await me.locator('a[data-subtab="inbox"]').click()
  const way = me.getByText(/그림 보고 고르기/).filter({ visible: true }).first()
  await way.waitFor()
  await picture('questions', { ready: page => page.getByText(/그림 보고 고르기/) })
  await way.click()
  await step('the drafts are on the board', pagesAreThere)
}

let wasThere = false

/** The calls of one tool in a scene. One that was still at work is made again. */
export const callsOf = (scene: string, tool: string): readonly Made[] => calls.filter(call => call.scene === scene && call.tool === tool)
/** What a Keeper was told in the end. */
export const toldBy = (scene: string, tool: string): string => callsOf(scene, tool).at(-1)?.told ?? ''

/** The draft of an open question that the first one did not have. */
export async function theNewOne(): Promise<number> {
  const there = await me.locator('figure.db-pane').evaluateAll(all => all.map(one => Number(one.getAttribute('data-draft'))))
  say(`  the drafts of this question: ${there.join(', ')}`)
  return Math.max(...there)
}

/** The drafts of the design, as its story lists them, the newest first. */
export async function story(shown: string): Promise<readonly string[]> {
  await openBoard()
  await openStory()
  await picture(shown, { ready: page => page.locator('.db-story li') })
  return me.locator('li.db-drawn').allInnerTexts()
}

/** A setting that the dashboard sends, sent by the same person. */
export async function set(path: string, data: object): Promise<void> {
  const status = await me.evaluate(async ([to, body]) => {
    const { csrf_token: token } = await (await fetch('/auth/session')).json() as { readonly csrf_token: string }
    return (await fetch(to, { method: 'POST', headers: { 'content-type': 'application/json', 'x-masc-csrf-token': token }, body })).status
  }, [path, JSON.stringify(data)] as const)
  if (status >= 400) throw new Error(`${path} answers ${status}`)
}
