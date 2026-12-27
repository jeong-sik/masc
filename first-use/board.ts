// What a person does on the board: comparing, leaving words at a place, answering.
import type { Locator } from 'playwright'
import { expect, found, say } from './journal.ts'
import { button, label, me, picture, settled } from './looks.ts'
import { AT_A_PLACE, KEEPER } from './script.ts'

/** The draft that the person takes: the note on the door. */
export const TAKEN = 3
const HOLDS_MS = 700

export const pane = (draft: number): Locator => me.locator(`figure.db-pane[data-draft="${draft}"]`)

/** The drafts from left to right, by the numbers that stand on them. */
async function order(): Promise<string> {
  const panes = await me.locator('figure.db-pane').evaluateAll(all => all.map(one => ({ name: one.getAttribute('aria-label') ?? '', left: one.getBoundingClientRect().left })))
  return panes.sort((one, other) => one.left - other.left).map(one => one.name).join(', ')
}

export async function pagesAreThere(): Promise<void> {
  await me.locator('img.db-page').first().waitFor()
  await me.waitForFunction(() => document.querySelectorAll('.db-coming').length === 0)
  await settled(me)
}

/** Presses each sign that the guide names, and looks at what it does. */
async function turnTo(words: string, shown: string): Promise<void> {
  // A width has its number beside its name.
  const sign = button(new RegExp(`^${words}( \\d+)?$`))
  if (!(await sign.isVisible())) { found(`the guide says 「${words}」, and there is no such button`); return }
  await sign.click()
  await pagesAreThere()
  await picture(`board-${shown}`)
}

export async function compare(): Promise<void> {
  say(`  the drafts stand as ${await order()}`)
  for (const [words, shown] of [['한 장씩', 'alone'], ['나란히', 'beside'], ['휴대폰', 'phone-width'], ['넓은 화면', 'wide-width']] as const) await turnTo(words, shown)
}

export async function trade(): Promise<void> {
  const seam = me.locator('.db-seam').first(), before = await order(), box = await seam.boundingBox()
  if (!box) throw new Error('there is no seam between two drafts')
  await me.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
  await me.mouse.down()
  await me.waitForTimeout(HOLDS_MS)
  const held = await order()
  await picture('board-seam-held')
  await me.mouse.up()
  await me.waitForTimeout(HOLDS_MS)
  expect('the drafts trade places while the seam is held', held !== before, `${before} before, ${held} while held`)
  expect('they go back when it is let go', await order() === before, await order())
  await me.locator('.db-stage').focus()
  await me.keyboard.down(' ')
  await me.waitForTimeout(HOLDS_MS)
  const spaced = await order()
  await me.keyboard.up(' ')
  await me.waitForTimeout(HOLDS_MS)
  expect('the space bar does the same', spaced !== before, `${spaced} while the bar is down`)
}

/** Brings a draft to where it can be pressed. Two stand beside each other in this window, and which ones is drawn by lot. */
async function bring(draft: number): Promise<void> {
  const name = await pane(draft).getAttribute('aria-label')
  const small = me.getByRole('button', { name: `${name} 보기`, exact: true })
  if (await small.count() === 0 || await small.getAttribute('aria-current') === 'true') return
  await small.click()
  await settled(me)
}

/** Presses the page of a draft at a share of its width and height. */
async function touch(draft: number, across: number, down: number): Promise<void> {
  await bring(draft)
  const page = pane(draft).locator('img.db-page').first(), box = await page.boundingBox()
  if (!box) throw new Error(`draft ${draft} has no picture`)
  await page.click({ position: { x: box.width * across, y: box.height * down } })
  await me.getByRole('group', { name: '이 자리에 남길 말' }).waitFor()
}

const left = (words: string) => me.locator(`.db-pin[aria-label="남긴 말: ${words}"]`)

export async function leaveWords(): Promise<void> {
  await touch(TAKEN, 0.2, 0.9)
  for (const words of ['더 크게', '답답합니다', '빼 주세요']) await label(words, 'the words that lie ready')
  await me.getByText('요소를 찾고 있습니다.').waitFor({ state: 'detached' })
  await picture('board-pin-in-hand')
  await button('더 크게').click()
  await left('더 크게').waitFor()
  await writeAt(TAKEN, 0.35, 0.45, AT_A_PLACE)
  await picture('board-words-left')
}

/** Leaves words of one's own at a place. */
export async function writeAt(draft: number, across: number, down: number, words: string): Promise<void> {
  await touch(draft, across, down)
  await me.getByLabel('직접 쓰기').fill(words)
  await button('남기기').click()
  await left(words).waitFor()
}

/** Takes a draft for the reasons that it is said to differ in, with these words, and hands it in. */
export async function answer(draft: number, words: string, shown: string, because: readonly string[] = []): Promise<void> {
  await bring(draft)
  await pane(draft).locator('button.db-clip').click()
  await me.getByLabel('하고 싶은 말').waitFor()
  if (because.length > 0) {
    await label('무엇 때문인가요?', 'after 「이것」')
    const straps = me.getByRole('group', { name: '무엇 때문인가요?' }).locator('button.db-strap'), names = await straps.allInnerTexts()
    say(`  what the drafts differ in: ${names.join(', ')}`)
    for (const name of because) if (names.includes(name)) await straps.getByText(name, { exact: true }).click()
  }
  await me.getByLabel('하고 싶은 말').fill(words)
  await picture(`board-${shown}-before`)
  await button('맡기기').click()
  const said = me.getByRole('group', { name: '답', exact: true })
  await said.waitFor()
  const told = await said.innerText()
  say(`  the board says: ${told.replaceAll('\n', ' / ')}`)
  expect('the board says that the Keeper was told', told.includes(`${KEEPER}에게 전했습니다.`), told)
  await picture(`board-${shown}`, { ready: page => page.locator('img.db-page') })
}

export async function otherAnswers(): Promise<void> {
  for (const words of ['비슷합니다', '다 별로입니다', '말로 하기']) await label(words, 'the other answers')
}
