// Asking on the board: for a new design, and for a change of the draft that was
// taken. Both go to the Keeper as a message of the person.
import type { Locator } from 'playwright'
import { expect, found, say } from './journal.ts'
import { button, go, label, me, picture } from './looks.ts'
import { pagesAreThere, pane, writeAt } from './board.ts'
import { ASK, CHANGE, KEEPER } from './script.ts'

const LONGEST_SENDING_MS = 60_000, FORM_GOES_WITHIN_MS = 2000

/** From the list of Add-ons, as the guide says. */
export async function openBoard(): Promise<void> {
  await go('/lanes/addons')
  await me.getByTestId('runtime-addons-tab').getByText('design-studio').filter({ visible: true }).first().click()
  await me.getByRole('link', { name: '디자인 보드 열기' }).first().click()
  await label('볼 것', 'the board')
}

/** Sends what stands in a form, and goes on to the conversation when it is taken. */
async function send(form: Locator, words: string, shown: string): Promise<void> {
  for (const said of await form.getByRole('alert').allInnerTexts()) found(`the form says: ${said}`)
  await picture(`${shown}-written`)
  const press = form.getByRole('button', { name: words, exact: true })
  await press.click()
  // An alert that stood there before goes with the form. A refusal brings the form back.
  await press.waitFor({ state: 'detached', timeout: FORM_GOES_WITHIN_MS }).catch(() => undefined)
  const taken = form.getByText('서버가 접수했습니다'), refused = form.getByRole('alert')
  await taken.or(refused).first().waitFor({ timeout: LONGEST_SENDING_MS })
  if (!(await taken.isVisible())) throw new Error(`the request is not taken: ${await refused.first().innerText()}`)
  say(`  the form says: ${(await form.innerText()).replaceAll('\n', ' / ')}`)
  await picture(`${shown}-sent`)
  await form.getByRole('link', { name: '대화 보기' }).click()
  await me.getByLabel('Keeper 대화 입력').waitFor()
  await picture(`${shown}-in-the-chat`, { ready: page => page.getByLabel('Keeper 대화 입력') })
}

/** The guide: whoever goes to another kind of request finds what they wrote when they come back. */
async function lookAtTheOtherKinds(form: Locator): Promise<void> {
  for (const [kind, shown] of [['기존 시안 변경', 'of-a-draft'], ['기본 컴포넌트', 'of-parts'], ['새 화면', '']] as const) {
    const sign = button(kind, form)
    if (!(await sign.isVisible())) { found(`the guide says 「${kind}」, and there is no such button`); continue }
    await sign.click()
    if (shown) await picture(`request-${shown}`)
  }
}

/** Any picture from the disk: here the board itself. */
async function addAReference(form: Locator, file: string): Promise<void> {
  await button('참고 화면 붙이기', form).click()
  const editor = form.getByRole('group', { name: '참고 화면 가져오기' })
  await editor.getByLabel('이미지 선택').setInputFiles(file)
  await picture('reference-chosen')
  await button('가져오기', editor).click()
  await form.locator('.db-start-ref-thumb img').waitFor()
}

export async function askForADesign(): Promise<void> {
  await openBoard()
  const empty = await picture('board-empty', { ready: page => page.locator('.db-table') })
  await button('새 디자인 요청').click()
  const form = me.getByRole('region', { name: '새 디자인 요청' })
  await form.waitFor()
  const words = form.getByLabel('어떤 화면이 필요한가요?')
  await words.fill(ASK)
  await lookAtTheOtherKinds(form)
  expect('what was written is still there after a look at the other kinds', await words.inputValue() === ASK)
  const ready = form.getByRole('button', { name: '요청 보내기', exact: true })
  expect('it cannot be sent before somebody is chosen', await ready.isDisabled())
  await form.getByLabel('받는 Keeper').selectOption(KEEPER)
  await addAReference(form, empty)
  await send(form, '요청 보내기', 'new-design')
}

/** The person stands on the page that says their answer, and wants the draft that they took changed. */
export async function askForAChange(taken: number): Promise<void> {
  await me.getByRole('link', { name: '고른 시안 열기' }).click()
  await pagesAreThere()
  await picture('draft-taken', { ready: page => page.locator('img.db-page') })
  const beside = me.getByLabel('비교할 버전')
  say(`  it can be held against: ${(await beside.locator('option').allInnerTexts()).join(', ')}`)
  await beside.selectOption('2')
  await pagesAreThere()
  await picture('draft-beside-another')
  await beside.selectOption('')
  await pagesAreThere()
  expect('「이 시안만 보기」 leaves one draft there', await me.locator('figure.db-pane').count() === 1 && await pane(taken).isVisible())
  await writeAt(taken, 0.5, 0.2, '이 글은 그대로 두세요')
  await button('수정 요청').click()
  const form = me.getByRole('group', { name: '시안 수정 요청' })
  await form.waitFor()
  say(`  the words that go along: ${(await form.locator('label').allInnerTexts()).map(line => line.replaceAll('\n', ' ')).join(' / ')}`)
  await form.getByLabel('수정할 내용').fill(CHANGE)
  await send(form, '수정 요청 보내기', 'change')
}
