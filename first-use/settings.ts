// What an operator does with the installation afterwards: another line in its settings, 「끄기」 and 「켜기」, and
// 「등록 해제」. Whether masc has taken it is asked of masc, since the screen shows one worker like the other.
import type { Locator } from 'playwright'
import { say, seconds } from './journal.ts'
import { button, go, label, me, picture } from './looks.ts'

const ID = 'design-studio'
const LONGEST_CHANGE_MS = 90_000, LOOKS_EVERY_MS = 250
const IS_A_WORKER = /^[\da-f-]{36}$/

interface Rack {
  readonly configuration: { readonly declarations: readonly {
    readonly id: string
    readonly application: { readonly kind: string; readonly instance_id?: string; readonly messages?: readonly string[] }
  }[] } | null
}

/** The worker that serves the installation now, or what masc says instead. */
async function served(): Promise<string> {
  const { configuration } = await me.evaluate(async () => (await fetch('/api/v1/lane-addons')).json() as Promise<Rack>)
  const mine = configuration?.declarations.find(one => one.id === ID)?.application
  return mine === undefined ? 'not registered' : mine.instance_id ?? [mine.kind, ...mine.messages ?? []].join(': ')
}

async function becomes(what: string, holds: (now: string) => boolean): Promise<void> {
  const from = performance.now()
  for (let now = await served(); !holds(now); now = await served()) {
    if (performance.now() - from > LONGEST_CHANGE_MS) throw new Error(`${what}: not after ${seconds(from)}; masc says ${now}`)
    await me.waitForTimeout(LOOKS_EVERY_MS)
  }
  say(`  ${seconds(from).padStart(8)}  ${what}`)
}

export const isServed = (): Promise<void> => becomes('a worker serves the installation', now => IS_A_WORKER.test(now))

/** The settings of the installation lie in a part of its page that is closed while all is well. */
async function openSettings(): Promise<Locator> {
  await go('/lanes/addons')
  await me.getByTestId('runtime-addons-tab').getByText(ID).filter({ visible: true }).first().click()
  const fold = me.locator('details.la-fold').filter({ has: me.getByText('연결과 설정', { exact: true }) }).first(), card = me.getByTestId('addon-declaration')
  await fold.waitFor()
  if (!(await fold.evaluate(one => one instanceof HTMLDetailsElement && one.open))) await fold.locator('summary').first().click()
  await card.waitFor()
  return card
}

/** Writes into the settings with which browser is to be drawn, or takes the line out again. */
export async function drawWith(browser: string | undefined): Promise<void> {
  const before = await served(), card = await openSettings()
  await label('TOML 열기', '연결과 설정', card)
  await button('TOML 열기', card).click()
  const text = card.getByLabel('선언 TOML')
  await text.waitFor()
  const bare = (await text.inputValue()).replace(/^arguments = .*\n+/m, '')
  await text.fill(browser === undefined ? bare : bare.replace('[binding]', () => `arguments = ["--browser", ${JSON.stringify(browser)}]\n\n[binding]`))
  await picture(`settings-${browser === undefined ? 'as-before' : 'other-browser'}`)
  await button('저장', card).click()
  say(`  the card says: ${await card.locator('[role=status], [role=alert]').filter({ hasText: '저장' }).first().innerText()}`)
  await becomes('another worker serves the installation', now => now !== before && IS_A_WORKER.test(now))
}

export async function turnOff(): Promise<void> {
  await button('끄기', await openSettings()).click()
  await becomes('no worker is left', now => now === 'inactive')
  await picture('settings-off', { ready: page => page.getByTestId('runtime-addons-tab') })
}

export async function turnOn(): Promise<void> {
  if (IS_A_WORKER.test(await served())) return
  await button('켜기', await openSettings()).click()
  await isServed()
}

export async function takeOut(): Promise<void> {
  const card = await openSettings()
  await button('등록 해제', card).click()
  const sure = card.getByRole('alertdialog', { name: '등록 해제 확인' })
  await sure.waitFor()
  await picture('settings-taking-out')
  say(`  it asks: ${(await sure.innerText()).replaceAll('\n', ' / ')}`)
  await button('파일 삭제 및 등록 해제', sure).click()
  await becomes('the installation is gone', now => now === 'not registered')
}
