import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import * as engine from '@coderline/alphatab'
import { musicStudioPath } from '../src/routes/paths.ts'
import { DASHBOARD_WORKER_URL } from '../src/shell/notifications/wait-notice.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { checkBatch } from './theme-music-batch.mjs'
import { laneAddonsRelayData } from '../src/test-support/lane-addons-graphql.ts'
import { scorePerformance } from '../../tools/alphatex/score-performance.mjs'
import { describePerformance } from '../../tools/alphatex/studio-performance.mjs'
import { inspectAsciiTab } from '../../tools/alphatex/studio-web/ascii-tab.mjs'
import { checkBacking } from './theme-music-backing.mjs'

const installation = 'studio-preview'
const lane = { instance_id: 'music-worker', incarnation: 'fixture' }
const revision = 'c'.repeat(64)
const inventory = laneAddonsRelayData({
  configuration: {
    directory: '/preview', complete: true, issues: [],
    declarations: [{ id: installation, source_path: '/preview/studio.toml', enabled: true,
      instance_id: lane.instance_id, source_revision: 'source', desired_revision: 'applied',
      application: { kind: 'applied', instance_id: lane.instance_id } }],
  },
  rows: [], coverage: [], instances: [{ ...lane, addon_id: 'music-studio', run_id: 'music-studio',
    title: 'Music Studio', revision, observation_seq: 1, rows_count: 1, action_schema: null,
    runtime_presence: 'live', stopping: false, phase: { kind: 'attached' } }],
})

function project({ name, data }) {
  const score = engine.importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(Buffer.from(data, 'base64')))
  const { midi, bars } = scorePerformance(engine, { score, settings: new engine.Settings() })
  const info = { kind: 'gp', bars, trackNames: score.tracks.map(t => t.name) }
  return { id: 'preview', revision, title: score.title, parts: [], midi, source: { name, data },
    ...info, ...describePerformance(info, midi) }
}

// Only the library, metadata and the workspace SoundFont response are local
// fixtures. Load the actual Dashboard bridge and its audio worker, WASM and
// bundled SoundFont in an isolated browser context, without a live workspace.
export async function checkStudioPage(parent, { prefix, url, serveScore, directory }) {
  const context = await parent.context().browser().newContext({
    viewport: { width: 1440, height: 900 }, acceptDownloads: true,
  })
  const origin = new URL(parent.url()).origin, errors = [], imports = [], fonts = []
  const page = await context.newPage()
  // Diagnostic branch only. Observe the real resume promise without
  // resolving it, making a second context or triggering any extra playback.
  page.on('console', item => {
    if (item.text().startsWith('Audio output ')) console.info(item.text())
  })
  await page.addInitScript(() => {
    const log = (step, data) => console.info('Audio output ' + step + ' ' + JSON.stringify(data))
    const resume = AudioContext.prototype.resume
    AudioContext.prototype.resume = function (...args) {
      const inspect = () => ({
        state: this.state, time: this.currentTime, sampleRate: this.sampleRate,
        user: navigator.userActivation.isActive, foreground: document.visibilityState, focused: document.hasFocus(),
      })
      window.readOutput = inspect
      this.addEventListener('statechange', () => log('transition', inspect()))
      log('requested', inspect())
      const promise = resume.apply(this, args)
      promise.then(() => log('running', inspect()), error => log('failed', String(error)))
      return promise
    }
    const target = globalThis.AudioWorklet?.prototype ?? globalThis.Worklet?.prototype
    if (!target) return log('no worklet prototype', true)
    const add = target.addModule
    target.addModule = function (...args) {
      const load = add.apply(this, args)
      load.then(() => log('loaded module', true), error => log('rejected module', String(error)))
      return load
    }
  })
  page.on('pageerror', error => errors.push(error.message))
  let song
  try {
    await context.route('**/*', route => {
      const address = new URL(route.request().url())
      if (address.origin !== origin || address.pathname === DASHBOARD_WORKER_URL) {
        errors.push('Unexpected music preview request ' + address.pathname)
        return route.abort()
      }
      return route.continue()
    })
    await page.route(prefix + '**', serveScore)
    await page.route(url => url.pathname === '/graphql', route => {
      const request = route.request()
      if (graphqlOperation(request.url(), { body: request.postData() }) !== 'LaneAddonsRelayQuery')
        return route.fallback()
      return route.fulfill({ json: inventory })
    })
    await page.route('**/api/v1/music/**', async route => {
      const request = route.request()
      const path = new URL(request.url()).pathname.slice('/api/v1/music/'.length)
      if (path === 'capabilities') return route.fulfill({ json: {
        protocol: 1, installed: true, revision, lanes: [lane],
      } })
      if (path === 'assets/' + revision + '/studio.mjs')
        return route.fulfill({ contentType: 'text/javascript', body: 'export * from ' + JSON.stringify(url + 'studio-web/studio.mjs') })
      if (path === 'assets/' + revision + '/studio.css')
        return route.fulfill({ contentType: 'text/css', body: '@import "' + url + 'studio-web/studio.css";' })
      if (path.startsWith('instruments/')) {
        fonts.push(path)
        return route.fulfill({ status: 404, json: { code: 'no_soundfont' } })
      }
      if (path === 'command') {
        const command = request.postDataJSON()
        const reply = value => route.fulfill({ json: { ok: true, value } })
        if (command.op === 'list') return reply({ projects: song ? [{ id: song.id, title: song.title, kind: song.kind }] : [] })
        if (command.op === 'import') {
          imports.push(command)
          try { song = project(command) }
          catch (error) { errors.push(error.message); return route.fulfill({ status: 400 }) }
          return reply(song)
        }
        if (command.op === 'open' && command.id === song?.id) return reply(song)
        errors.push('Unexpected operation ' + command.op)
      }
      errors.push('Unexpected music route ' + path)
      return route.fulfill({ status: 400 })
    })
    await page.goto(origin + '/dashboard/#' + musicStudioPath(installation), { waitUntil: 'domcontentloaded' })
    const app = page.locator('.rt-music-studio .music-studio')
    const el = key => app.locator('[data-el="' + key + '"]')
    const tab = key => app.locator('[data-tab="' + key + '"]')
    const text = ['E','B','G','D','A','E'].map((label, index) =>
      label + '|' + (index === 0 ? '12----------' : '------------') + '|').join('\n')
    await el('file').setInputFiles({ name: 'Single.txt', mimeType: 'text/plain', buffer: Buffer.from(text) })
    await tab('preview').click()
    assert(await tab('apply').isDisabled())
    await tab('columns').fill('3')
    await tab('tempo').fill('100')
    await tab('preview').click()
    await tab('paper').locator('svg').first().waitFor()
    assert.equal(imports.length, 0)
    await app.locator('.ms-tab-import').screenshot({ path: join(directory, 'desktop-tab-import.png') })
    await tab('capo').fill('1')
    assert(await tab('apply').isDisabled())
    await tab('preview').click()
    await tab('apply').click()
    await app.locator('.ms-tab-import').waitFor({ state: 'detached' })
    assert.equal(imports.length, 1)
    assert.deepEqual(imports[0].expected_workspace, { base_path: '/preview', masc_root: '/preview/.masc' })
    assert.equal(imports[0].gpCopy, true)
    assert.equal(imports[0].name, 'Single.gp')
    assert(!JSON.stringify(imports[0]).includes('12----------'))
    assert.deepEqual(song.tracks.flatMap(t => t.notes.map(note => note.pitch)), [77])
    await checkBatch(page, app, directory, song.source)
    assert.equal(imports.length, 1)
    await el('fileMenu').locator('summary').click()
    await el('exportWave').click()
    const wave = key => app.locator('[data-wave="' + key + '"]')
    await app.locator('.ms-wave-export').screenshot({ path: join(directory, 'desktop-wave.png') })
    const [file] = await Promise.all([page.waitForEvent('download'), wave('run').click()])
    assert.equal(await file.failure(), null)
    const audio = await readFile(await file.path())
    assert.equal(audio.toString('ascii', 0, 4), 'RIFF')
    assert.equal(audio.toString('ascii', 8, 12), 'WAVE')
    assert.equal(audio.readUInt16LE(22), 2)
    assert.equal(audio.readUInt32LE(24), 44100)
    assert.equal(audio.readUInt16LE(34), 16)
    assert.equal(audio.readUInt32LE(40), audio.length - 44)
    assert(audio.length >= 44 + 44100 * 4 * 2.4)
    let peak = 0
    for (let i = 44; i < audio.length; i += 2) peak = Math.max(peak, Math.abs(audio.readInt16LE(i)))
    assert(peak > 29000 && peak < 30000)
    assert(fonts.length > 0)
    await wave('close').click()
    await checkBacking(page, app, url, directory, audio, song.bars)
    assert.equal(imports.length, 1)
    await el('gpEditor').click()
    const gp = key => app.locator('[data-gp="' + key + '"]')
    await gp('format').selectOption('txt')
    const confirmation = page.waitForEvent('dialog').then(dialog => dialog.accept())
    const [tabFile] = await Promise.all([page.waitForEvent('download'), gp('download').click(), confirmation])
    const back = inspectAsciiTab(await readFile(await tabFile.path(), 'utf8'))
    assert.equal(back.notes, 1)
    assert.equal(back.capo, 1)
    assert.equal(back.tempo, 100)
    assert.equal(back.timed, true)
    assert.equal(imports.length, 1)
    assert.deepEqual(errors, [])
    console.info('Music page, confirmed text TAB, shipped SoundFont, WASM worker and WAV', { bytes: audio.length, peak })
  } catch (error) {
    console.error('Audio output at failure', await page.evaluate(() => ({
      output: window.readOutput?.(), mode: document.querySelector('[data-el=play]')?.dataset.mode,
      cursor: document.querySelector('[data-backing=cursor]')?.getAttribute('x1'),
    })))
    console.error('Music page errors', errors, (await page.locator('.rt-music-studio').innerText({ timeout: 2000 }).catch(() => '')).slice(-400))
    await page.screenshot({ path: join(directory, 'desktop-music-failure.png') })
    throw error
  } finally { await context.close() }
}
