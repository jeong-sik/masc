// A workspace that nobody has used, and the Add-on registered in it by
// pressing what docs/guides/design-studio.md says. Later its settings are
// changed, it is turned off, taken out and registered again.
import { existsSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { Locator } from 'playwright'
import { expect, found, out, say, seconds, step } from './journal.ts'
import { button, go, label, me, picture, reads } from './looks.ts'
import { base, config, masc, port, start, works, write } from './masc.ts'
import { address, MODEL, SERVICE } from './model.ts'
import { KEEPER } from './script.ts'

const IMAGE = process.env['SANDBOX_IMAGE'] ?? 'python:3.13-slim-bookworm'
const LONGEST_START_MS = 60_000

/** Jobs that would follow a Keeper's turn by themselves. They say nothing about this way. */
const OFF = ['librarian_exact', 'verifier_exact', 'candle_appraiser', 'workspace_memory_curator']
const MODELS = `[runtime]
default = "main"
max-context = 400000

[runtime.orders.main]
steps = [{ service = "${SERVICE}", model = "${MODEL}" }]

${OFF.map(lane => `[runtime.exact_output_lanes.${lane}]\nenabled = false\n`).join('\n')}
[providers.${SERVICE}]
display-name = "A stand-in on this machine"
protocol = "openai-compatible-http"
endpoint = "${address}"
max-concurrent = 4
exact-body-timeout-s = 1200.0

[providers.${SERVICE}.credentials]
type = "inline"
value = "stand-in"

[runtime.services.${SERVICE}.models.${MODEL}]
max-context = 1000000
tools-support = true
streaming = false

[runtime.services.${SERVICE}.models.${MODEL}.capabilities]
supports-tool-choice = true

`
/** The part of the settings that a person writes with `masc setup`. All else stays as `masc init` wrote it. */
const THEIRS = /^\[providers\.claude-code\]$[^]*?(?=^\[runtime\.assignments\]$)/m

const lastLine = (text: string) => text.trim().split('\n').at(-1) ?? ''

/** A Keeper that answers when it is called. */
export const makeKeeper = (name: string, instructions: string) => works('keeper-create', '--base-path', base, '--host', '127.0.0.1', '--port', String(port), '--name', name,
  '--sandbox-profile', 'docker', '--sandbox-image', 'base', '--network-mode', 'none', '--activation-mode', 'on_demand', '--instructions', instructions)

export async function newWorkspace(): Promise<void> {
  say(`  ${lastLine((await step('masc init', () => works('init', '--base-path', base))).stdout).replaceAll(base, 'WORKSPACE')}`)
  const keepers = existsSync(config('keepers')) ? readdirSync(config('keepers')).filter(name => name.endsWith('.toml')) : []
  say(`  it comes with ${keepers.length} Keepers${keepers.length ? `, which are taken out: ${keepers.join(', ')}` : ''}`)
  for (const name of keepers) rmSync(config('keepers', name))
  const settings = readFileSync(config('runtime.toml'), 'utf8')
  if (!THEIRS.test(settings)) throw new Error('the settings have no part for models where it was')
  write(config('runtime.toml'), settings.replace(THEIRS, () => MODELS))
  write(config('sandbox-image-builds.toml'), `[images.base.docker]\nreference = "${IMAGE}"\n`)
  await start()
  await step('masc keeper-create', () => makeKeeper(KEEPER, '화면을 그려서 사람에게 고르게 합니다.'))
}

/** The form offers the packages that lie in the workspace. */
async function offersPackages(): Promise<boolean> {
  const way = me.getByLabel('패키지 지정 방식', { exact: true })
  return way.locator('option').evaluateAll(all => all.some(one => one instanceof HTMLOptionElement && one.value === 'package' && !one.disabled))
}

async function openForm(): Promise<Locator> {
  await me.getByTestId('addon-new-declaration-btn').click()
  const panel = me.getByTestId('addon-create-declaration-panel')
  await panel.waitFor()
  return panel
}

/** Chooses the package in the form and sends it. Gives the moment of the press. */
async function fillAndSend(panel: Locator, shown: string): Promise<number> {
  await me.getByLabel('패키지 지정 방식', { exact: true }).selectOption({ label: '서버 내장 패키지' })
  await me.getByLabel('내장 패키지', { exact: true }).selectOption('design-studio')
  await picture(shown)
  const from = performance.now()
  await button('설정 저장 및 등록').click()
  const refused = me.getByTestId('addon-create-declaration-error'), soon = { timeout: LONGEST_START_MS }
  const how = await Promise.race([
    panel.waitFor({ state: 'detached', ...soon }).then(() => 'saved', () => 'late'),
    refused.waitFor(soon).then(() => 'refused', () => 'late'),
  ])
  if (how !== 'saved') throw new Error(how === 'refused' ? `the form refuses: ${await refused.innerText()}` : 'the form stays, and says nothing')
  say(`  ${seconds(from).padStart(8)}  the form is gone`)
  return from
}

export async function register(): Promise<void> {
  await me.locator('a[data-nav-id="lanes"]').click()
  await label('Add-on', 'the tabs of Lanes')
  await me.locator('a[data-subtab="addons"]').click()
  await label('+ 등록', 'Lanes → Add-on')
  await picture('addons-empty', { ready: page => page.getByTestId('addon-new-declaration-btn') })
  let panel = await openForm()
  if (await offersPackages()) say('  ok  the form offers the built-in packages right after masc init')
  else {
    found('after README\'s way (install, masc init, start) the form offers no built-in package: 「서버 내장 패키지」 cannot be chosen')
    expect('the form names the command that writes them', await reads('masc carried-addon-setup --declared', panel))
    await picture('addons-no-package')
    await step('masc carried-addon-setup --declared', () => masc('carried-addon-setup', '--declared', '--base-path', base))
    await me.reload()
    panel = await openForm()
  }
  await panel.locator('details.la-source > summary').filter({ hasText: '고급 설정' }).first().click()
  await label('등록할 설정 (TOML)', '고급 설정 of the form', panel)
  const from = await fillAndSend(panel, 'addons-form')
  await picture('addons-just-registered')
  const board = me.getByRole('link', { name: '디자인 보드 열기' }).first(), soon = { timeout: LONGEST_START_MS }
  await board.waitFor(soon).catch(async () => {
    found('after registering, 「디자인 보드 열기」 is not in sight; the Add-on has to be opened in the list first')
    await me.getByTestId('runtime-addons-tab').getByText('design-studio').filter({ visible: true }).first().click()
    await board.waitFor(soon)
  })
  say(`  ${seconds(from).padStart(8)}  「디자인 보드 열기」 is there`)
  for (const told of await me.getByTestId('runtime-addons-tab').getByText(/must be|failed|읽히지 않음/).filter({ visible: true }).allInnerTexts()) found(`the screen of the Add-on says: ${told.replaceAll('\n', ' ')}`)
  await picture('addons-registered', { ready: page => page.getByText('Design Studio') })
  const saved = config('lane-addons')
  for (const name of existsSync(saved) ? readdirSync(saved) : []) writeFileSync(join(out, name), readFileSync(join(saved, name)))
}

/** The same once more, after it was taken out. */
export async function registerAgain(): Promise<void> {
  await go('/lanes/addons')
  await fillAndSend(await openForm(), 'addons-form-again')
}
