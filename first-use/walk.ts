// The first use of Design Studio, from one end to the other, in a masc that was
// built and installed as a person does it. The real server, dashboard, worker and
// drawing program; only the Keeper's model is a stand-in (model.ts). What is
// pressed is what docs/guides/design-studio.md says.
//
//   node first-use/walk.ts --prefix FOLDER --out FOLDER
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { answer, compare, leaveWords, otherAnswers, pagesAreThere, TAKEN, trade } from './board.ts'
import { approveWhile, openChat, send } from './chat.ts'
import { expect, finish, out, part as tried, reason, say, seconds, step } from './journal.ts'
import { broken, closeAll, go, label, me, openOthers, picture, signIn } from './looks.ts'
import { origin, signInLink, start, stop } from './masc.ts'
import { isLater } from './mind.ts'
import { calls, close, giveUp, heard } from './model.ts'
import { newWorkspace, register } from './register.ts'
import { askForAChange, askForADesign, openBoard } from './request.ts'
import { AFTER_ALL, ASK, AT_A_PLACE, BY_HAND, CHANGE, DESIGN, FREELY, KEEPER, namedIn, ONCE_MORE, REASON, SEND_OUT } from './script.ts'
import { takeHome } from './take-home.ts'
import { tooLong } from './too-long.ts'

const part = (name: string, what: () => Promise<void>) => tried(name, what, broken)
process.on('unhandledRejection', problem => { say(`  X nobody waited for this: ${reason(problem)}`) })

/** Waits for something that no element on the screen tells of. */
async function until(holds: () => boolean, longest: number): Promise<boolean> {
  const began = performance.now()
  while (!holds() && performance.now() - began < longest) await me.waitForTimeout(250)
  return holds()
}

/** What the person said has to come to the Keeper by itself. Gives it as the Keeper reads it. */
async function reaches(scene: string): Promise<string> {
  const from = performance.now(), isThere = await until(() => heard.has(scene), 60_000)
  if (!isThere) throw new Error('no request of the Keeper holds what the person wrote')
  say(`  ${seconds(from).padStart(8)}  the Keeper reads it:\n${heard.get(scene)!.split('\n').map(line => `    | ${line}`).join('\n')}`)
  return heard.get(scene)!
}

/** From the Inbox to the board. */
async function openQuestion(): Promise<void> {
  await me.locator('a[data-nav-id="work"]').click()
  if (!wasInTheInbox) await label('Inbox', 'the tabs of 작업')
  wasInTheInbox = true
  await me.locator('a[data-subtab="inbox"]').click()
  const way = me.getByText(/그림 보고 고르기/).filter({ visible: true }).first()
  await way.waitFor()
  await picture('inbox', { ready: page => page.getByText(/그림 보고 고르기/) })
  await way.click()
  await step('the drafts are on the board', pagesAreThere)
}

let wasInTheInbox = false

/** The draft of an open question that the first one did not have. */
async function theNewOne(): Promise<number> {
  const there = await me.locator('figure.db-pane').evaluateAll(all => all.map(one => Number(one.getAttribute('data-draft'))))
  say(`  the drafts of this question: ${there.join(', ')}`)
  return Math.max(...there)
}

await part('Chrome, and how long the path of its temporary folder may be', tooLong)
await part('A new workspace', newWorkspace)
const signedIn = await part('Signing in with masc dashboard', async () => {
  await me.goto(await step('masc dashboard', signInLink))
  await me.locator('a[data-nav-id="lanes"]').waitFor()
  await picture('signed-in')
})
await part('The other windows', async () => {
  if (!signedIn) {
    await signIn(me)
    await me.goto(`${origin}/dashboard/lanes`)
    await me.locator('a[data-nav-id="lanes"]').waitFor()
  }
  await openOthers()
})
await part('Registering the Add-on', register)

const isAsked = await part('Asking for a new design on the board', askForADesign)
await part('The Keeper draws three drafts', async () => {
  if (!isAsked) {
    await openChat()
    await send(ASK)
  }
  const presses = await approveWhile('ask'), before = presses.findIndex(press => press.tool === 'design_show') + 1
  say(`  the person pressed 「승인」 ${before || presses.length} times before the drafts lay before them`)
  await picture('chat-drafts-are-there', { ready: page => page.getByLabel('Keeper 대화 입력') })
})
giveUp('ask')

await part('Opening the question from the Inbox', async () => {
  await openQuestion()
  await picture('board', { ready: page => page.locator('img.db-page') })
})
await part('Opening the board from the Add-on', async () => {
  const question = me.url()
  await openBoard()
  await picture('board-to-see', { ready: page => page.locator('.db-table') })
  await me.goto(question)
  await pagesAreThere()
})
await part('Comparing', async () => { await compare(); await trade() })
await part('Leaving words at a place', leaveWords)
await part('Answering', async () => {
  await otherAnswers()
  await answer(TAKEN, REASON, 'answered', ['크기', '글자'])
})
await part('The Keeper goes on, and the person is still on the board', async () => {
  const words = await reaches('pick')
  expect('it names the draft that was taken', words.includes(`${DESIGN}/${TAKEN}`))
  await approveWhile('pick', 'above')
  const read = calls.filter(call => call.scene === 'pick' && call.tool === 'design_read').map(call => call.told ?? '').join('\n')
  expect('the Keeper can read the words at the places', read.includes('더 크게') && read.includes(AT_A_PLACE), read.slice(0, 600))
  await picture('board-after-the-keeper-went-on')
})
giveUp('pick')

await part('Asking for a change of the draft that was taken', async () => {
  await askForAChange(TAKEN)
  const words = await reaches('revise')
  expect('it names the draft, and the words at its places', words.includes(`${DESIGN}/${TAKEN}`) && words.includes(AT_A_PLACE) && words.includes(CHANGE))
  await approveWhile('revise')
})
giveUp('revise')
await part('Taking the changed one, and having it sent out', async () => {
  await openQuestion()
  const changed = await theNewOne()
  await picture('board-changed', { ready: page => page.locator('img.db-page') })
  await answer(changed, SEND_OUT, 'answered-again')
  expect('the message names it', namedIn(await reaches('release')) === changed)
  await approveWhile('release', 'above')
  await me.getByRole('link', { name: '볼 것', exact: true }).last().click()
  await takeHome()
})
giveUp('release')

/** A setting that the dashboard sends, sent by the same person. */
async function set(path: string, data: object): Promise<void> {
  const status = await me.evaluate(async ([to, body]) => {
    const { csrf_token: token } = await (await fetch('/auth/session')).json() as { readonly csrf_token: string }
    return (await fetch(to, { method: 'POST', headers: { 'content-type': 'application/json', 'x-masc-csrf-token': token }, body })).status
  }, [path, JSON.stringify(data)] as const)
  if (status >= 400) throw new Error(`${path} answers ${status}`)
}
await part('Approvals: 「묻지 않음 (YOLO)」 for this Keeper', async () => {
  await go(`/keepers/${KEEPER}/config`)
  const card = me.getByTestId('keeper-chat-approval')
  await card.waitFor()
  await card.scrollIntoViewIfNeeded()
  await picture('keeper-approval-setting')
  await card.getByRole('combobox').selectOption('yolo')
  await me.waitForTimeout(1500)
  await picture('keeper-approval-setting-changed')
  await openChat()
  await send(FREELY)
  expect('nobody is asked', (await approveWhile('freely')).length === 0)
})
giveUp('freely')
await part('Approvals: 「규칙에 따라 묻기」, and no judge in the workspace', async () => {
  await set('/api/v1/keepers/tool-approval-mode', { name: KEEPER, mode: 'auto' })
  await set('/api/v1/dashboard/gate/mode', { mode: 'manual' })
  await openChat()
  await send(BY_HAND)
  await approveWhile('by-hand')
})
giveUp('by-hand')

await part('The server ends while a question waits', async () => {
  await openChat()
  await send(ONCE_MORE)
  await approveWhile('once-more')
  await openQuestion()
  await stop()
  await me.waitForTimeout(3000)
  await picture('board-without-a-server')
  await start()
  const came = performance.now()
  await me.waitForTimeout(3000)
  await picture('board-when-the-server-is-back')
  await me.reload()
  await step('the drafts are on the board again', pagesAreThere)
  say(`  ${seconds(came).padStart(8)}  since the server is back`)
  expect('both drafts are there', await me.locator('figure.db-pane').count() === 2)
  await answer(TAKEN, AFTER_ALL, 'answered-after-the-restart')
  await reaches('after-all')
  await approveWhile('after-all', 'above')
})
for (const scene of ['once-more', 'after-all']) giveUp(scene)

await part('The end', async () => { await picture('at-the-end') })
await part('Ending the server', stop)
await closeAll()
close()

const row = (call: typeof calls[number]) => [call.scene, call.id, call.tool, call.back === undefined ? '' : ((call.back - call.at) / 1000).toFixed(1), isLater(call.told ?? '') ? 'later' : '', (call.told ?? '').length].join('\t')
writeFileSync(join(out, 'calls.tsv'), ['scene\tcall\ttool\tseconds until its answer\tto be sent again\tletters of the answer', ...calls.map(row), ''].join('\n'))
writeFileSync(join(out, 'told.txt'), calls.map(call => `${'='.repeat(80)}\n${call.id}   ${call.tool} ${JSON.stringify(call.args).slice(0, 300)}\n${'-'.repeat(80)}\n${call.told ?? 'no answer came back'}\n`).join('\n'))
process.exit(finish() ? 0 : 1)
