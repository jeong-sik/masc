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
import { expect, finish, out, part as tried, reason, say, step } from './journal.ts'
import { later } from './later.ts'
import { broken, closeAll, me, openOthers, picture, signIn } from './looks.ts'
import { origin, signInLink, stop } from './masc.ts'
import { isLater } from './mind.ts'
import { calls, cameAlong, close, giveUp, type Made } from './model.ts'
import { applyThePreset, carried, expectCarried, keepCarried, makeTheOthers, turnItOn } from './patch.ts'
import { newWorkspace, register } from './register.ts'
import { askForAChange, askForADesign, openBoard } from './request.ts'
import { ASK, AT_A_PLACE, CHANGE, DESIGN, namedIn, REASON, SEND_OUT } from './script.ts'
import { takeHome } from './take-home.ts'
import { tooLong } from './too-long.ts'
import { callsOf, openQuestion, reaches, theNewOne } from './ways.ts'

const part = (name: string, what: () => Promise<void>) => tried(name, what, broken)
process.on('unhandledRejection', problem => { say(`  X nobody waited for this: ${reason(problem)}`) })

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
  await reaches('ask')
  if (isAsked) expect('the Keeper sees the picture that the person added', (cameAlong.get('ask') ?? 0) > 0)
  const presses = await approveWhile('ask'), before = presses.findIndex(press => press.tool === 'design_show') + 1
  say(`  the person pressed 「승인」 ${before || presses.length} times before the drafts lay before them`)
  await picture('chat-drafts-are-there', { ready: page => page.getByLabel('Keeper 대화 입력') })
})
giveUp('ask')

await part('Opening the question from 「승인 · 질문」', async () => {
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
/** The page of the question that was answered. */
let answered = ''
await part('Comparing', async () => { await compare(); await trade() })
await part('Leaving words at a place', leaveWords)
await part('Answering', async () => {
  await otherAnswers()
  await answer(TAKEN, REASON, 'answered', ['크기', '글자'])
  answered = me.url()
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

await part('Three more Keepers', makeTheOthers)
const isJoined = await part('The patch that goes on after the choice', async () => {
  await applyThePreset()
  await turnItOn()
  expect('nobody is woken for the choice before the patch', carried().length === 0, carried().join(' | '))
})

await part('Asking for a change of the draft that was taken', async () => {
  await me.goto(answered)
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
  const before = carried().length
  expect('the guide: new drafts, and a question that waits, wake nobody', before === 0, carried().join(' | '))
  await answer(changed, SEND_OUT, 'answered-again')
  expect('the message names it', namedIn(await reaches('release')) === changed)
  await approveWhile('release', 'above')
  if (!isJoined) return
  await reaches('build')
  await approveWhile('build', 'above')
  const chosen = callsOf('build', 'design_read')[0]?.told
  expect('the one that is woken finds the draft that was chosen', namedIn(chosen) === changed, chosen?.slice(0, 400))
  await reaches('move')
  await approveWhile('move', 'above')
  expectCarried('one Keeper of the first group is woken for the choice, and the second group once for the release', before, ['pick-to-builders', 'release-to-users'])
})
for (const scene of ['release', 'build', 'move']) giveUp(scene)
await part('Taking the release home', async () => {
  await openBoard()
  await takeHome()
})

await later(part, isJoined)

await part('The end', async () => { await picture('at-the-end') })
await part('Ending the server', stop)
await closeAll()
close()
keepCarried()

const row = (call: Made) => [call.who, call.scene, call.id, call.tool, call.back === undefined ? '' : ((call.back - call.at) / 1000).toFixed(1), isLater(call.told ?? '') ? 'later' : '', (call.told ?? '').length].join('\t')
writeFileSync(join(out, 'calls.tsv'), ['Keeper\tscene\tcall\ttool\tseconds until its answer\tto be sent again\tletters of the answer', ...calls.map(row), ''].join('\n'))
writeFileSync(join(out, 'told.txt'), calls.map(call => `${'='.repeat(80)}\n${call.id}   ${call.tool} ${JSON.stringify(call.args).slice(0, 300)}\n${'-'.repeat(80)}\n${call.told ?? 'no answer came back'}\n`).join('\n'))
process.exit(finish() ? 0 : 1)
