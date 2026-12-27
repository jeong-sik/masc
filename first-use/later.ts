// What happens to people afterwards: other settings for approvals, two Keepers at once, a computer without a
// browser, the Add-on turned off and taken out, and a server that ends while a question waits.
import { answer, pagesAreThere, TAKEN } from './board.ts'
import { approveWhile, openChat, send } from './chat.ts'
import { expect, say, seconds, step } from './journal.ts'
import { go, me, picture } from './looks.ts'
import { start, stop } from './masc.ts'
import { giveUp } from './model.ts'
import { carried, expectCarried } from './patch.ts'
import { registerAgain } from './register.ts'
import { AFTER_ALL, AGAIN, BY_HAND, DARKER, DESIGN, FREELY, KEEPER, LEAFLET, MAKERS, MOVER, namedIn, ONCE_MORE, RAIN } from './script.ts'
import { drawWith, isServed, takeOut, turnOff, turnOn } from './settings.ts'
import { callsOf, openQuestion, reaches, set, story, toldBy, until } from './ways.ts'

/** `isJoined` when the patch is there, and has to wake somebody for each choice. */
export async function later(part: (name: string, what: () => Promise<void>) => Promise<boolean>, isJoined: boolean): Promise<void> {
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

  await part('Two Keepers draw at the same moment', async () => {
    for (const name of [KEEPER, ...MAKERS, MOVER]) await set('/api/v1/keepers/tool-approval-mode', { name, mode: 'yolo' })
    for (const [name, words] of [[KEEPER, RAIN], [MOVER, LEAFLET]] as const) {
      await openChat(name)
      await send(words)
    }
    for (const scene of ['rain', 'leaflet']) await approveWhile(scene)
    const drawn = ['rain', 'leaflet'].map(scene => {
      const tries = callsOf(scene, 'design_draw'), from = tries[0]?.at ?? 0, until = tries.at(-1)?.back ?? Infinity, told = toldBy(scene, 'design_draw')
      say(`  ${((until - from) / 1000).toFixed(1).padStart(6)} s  ${tries[0]?.who} is told, after ${tries.length} calls: ${told.split('\n').slice(0, 3).join(' / ').slice(0, 300)}`)
      return { from, until, told }
    })
    expect('they did draw at the same moment', drawn.every(({ from }) => drawn.every(({ until }) => from < until)))
    expect('both drawings are there', drawn.every(({ told }) => /, and drawn\./.test(told)))
  })
  for (const scene of ['rain', 'leaflet']) giveUp(scene)

  await part('No browser on this computer', async () => {
    await drawWith('/nowhere/chrome')
    await openChat()
    await send(DARKER)
    await approveWhile('darker')
    const told = toldBy('darker', 'design_edit')
    say(`  the Keeper is told: ${told.split('\n').slice(0, 6).join(' / ').slice(0, 600)}`)
    expect('the Keeper is told that it is the browser', told.includes('browser'))
    await picture('chat-without-a-browser')
    say(`  the board says of the newest: ${(await story('story-without-a-browser'))[0]?.replaceAll('\n', ' / ')}`)
  })
  await part('The browser is there again', async () => {
    await drawWith(undefined)
    const unseen = namedIn(toldBy('darker', 'design_edit'))
    await openChat()
    await send(`${AGAIN} (${DESIGN}/${unseen})`)
    await approveWhile('again')
    await story('story-with-the-browser')
    expect('the draft has its picture now', await me.locator('li.db-drawn').filter({ has: me.getByRole('link', { name: `시안 ${unseen} 보기`, exact: true }) }).locator('a.db-leaves img').first().isVisible())
  })
  for (const scene of ['darker', 'again']) giveUp(scene)

  await part('「끄기」, and 「켜기」', async () => {
    const before = (await story('story-before')).length, address = me.url(), rings = carried().length
    await turnOff()
    await me.goto(address)
    await me.waitForTimeout(3000)
    await picture('board-while-it-is-off', { ready: page => page.locator('.db-room') })
    const read = await me.locator('.db-room').innerText({ timeout: 5000 }).catch(() => 'nothing, for there is no board')
    say(`  who has the board open reads: ${read.replaceAll('\n', ' / ').slice(0, 400)}`)
    await turnOn()
    expect('all drafts are there', (await story('story-after-off-and-on')).length === before)
    expect('nobody is woken by it', carried().length === rings, carried().slice(rings).join(' | '))
  })
  await part('「등록 해제」, and registering again', async () => {
    await turnOn()
    const before = (await story('story-before-taking-out')).length, rings = carried().length
    await takeOut()
    await picture('addons-taken-out', { ready: page => page.getByTestId('addon-new-declaration-btn') })
    await registerAgain()
    await isServed()
    expect('all drafts are there', (await story('story-after-registering-again')).length === before)
    expect('nobody is woken by it', carried().length === rings, carried().slice(rings).join(' | '))
  })

  await part('The server ends while a question waits', async () => {
    await openChat()
    await send(ONCE_MORE)
    await approveWhile('once-more')
    await openQuestion()
    const rings = carried().length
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
    expect('nobody is woken by the start', carried().length === rings, carried().slice(rings).join(' | '))
    await answer(TAKEN, AFTER_ALL, 'answered-after-the-restart')
    await reaches('after-all')
    await approveWhile('after-all', 'above')
    if (!isJoined) return
    // The one that is woken has the draft sent out, which wakes the second group.
    await until(() => carried().length > rings + 1, 60_000)
    // Time for another ring, which should not come.
    await me.waitForTimeout(5000)
    expectCarried('so are one Keeper of the first group and the second group, for this choice', rings, ['pick-to-builders', 'release-to-users'])
  })
  for (const scene of ['once-more', 'after-all']) giveUp(scene)
}
