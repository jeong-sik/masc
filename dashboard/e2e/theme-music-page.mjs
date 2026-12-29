import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { checkInteraction } from './theme-music-interaction.mjs'
import * as engine from '@coderline/alphatab'
import { checkMeasureRepeats } from './theme-music-measure-repeats.mjs'
import { musicStudioPath } from '../src/routes/paths.ts'
import { checkMidiScore } from './theme-music-midi-score.mjs'
import { DASHBOARD_WORKER_URL } from '../src/shell/notifications/wait-notice.ts'
import { checkAudioFiles } from './theme-music-audio.mjs'
import { checkPedalAndPulse } from './theme-music-pulse.mjs'
import { checkPowerTab, powerTabProject } from './theme-music-powertab.mjs'
import { checkGpCursor } from './theme-music-cursor.mjs'
import { checkGpText } from './theme-music-gp-text.mjs'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { checkBatch } from './theme-music-batch.mjs'
import { checkMidiOutput } from './theme-music-midi-output.mjs'
import { laneAddonsRelayData } from '../src/test-support/lane-addons-graphql.ts'
import { scorePerformance } from '../../tools/alphatex/score-performance.mjs'
import { describePerformance } from '../../tools/alphatex/studio-performance.mjs'
import { inspectAsciiTab } from '../../tools/alphatex/studio-web/ascii-tab.mjs'
import { checkBacking } from './theme-music-backing.mjs'
import { checkGpBacking } from './theme-music-gp-backing.mjs'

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

function project({ name, data, firstBar, gpEncoding }, id) {
  const bytes = new Uint8Array(Buffer.from(data, 'base64'))
  const settings = new engine.Settings()
  if (gpEncoding !== undefined) settings.importer.gp3To5encoding = gpEncoding
  const copy = powerTabProject(name, bytes, firstBar)
  const score = copy ? copy.score : engine.importer.ScoreLoader.loadScoreFromBytes(bytes, settings)
  const { midi, bars } = scorePerformance(engine, { score, settings }, { preserveSilentTracks: !!copy })
  const info = { kind: 'gp', bars, trackNames: score.tracks.map(t => t.name) }
  return { id, revision, title: score.title, parts: [], midi, source: { name, data, gpEncoding },
    ...copy?.details,
    ...info, ...describePerformance(info, midi) }
}

// Only the library, metadata and the workspace SoundFont response are local
// fixtures. Load the actual Dashboard bridge and its audio worker, WASM and
// bundled SoundFont in an isolated browser context, without a live workspace.
export async function checkStudioPage(parent, options) {
  const failed=[]
  for(const observerMode of ['normal','defer']){
    for(const exercise of [undefined,checkInteraction]){
      console.info('SOURCE_OPEN',observerMode,exercise?.name??'main')
      try{await studioSession(parent,{...options,observerMode},exercise)}
      catch(e){failed.push(String(e));console.error('SOURCE_ERROR',observerMode,exercise?.name??'main',e)}
    }
  }
  assert.deepEqual(failed,[])
}

async function studioSession(parent, { prefix, url, serveScore, directory, observerMode }, exercise) {
  const context = await parent.context().browser().newContext({
    viewport: { width: 1440, height: 900 }, acceptDownloads: true,
  })
  const origin = new URL(parent.url()).origin, errors = [], imports = [], fonts = []
  const projects = new Map()
  const page = await context.newPage()
  page.on('pageerror', error => errors.push(error.message))
  await page.addInitScript(mode=>{
    window.__studioResize=mode
    const history=[],failures=[],trail=[],stamp=()=>Math.round(performance.now())
    const key=e=>e.getAttribute?.('data-el')??e.getAttribute?.('data-gp')??e.classList?.[0]??e.localName
    for(const kind of ['click','change','keydown','pointerdown','input'])window.addEventListener(kind,e=>{
      trail.push([stamp(),kind,key(e.target),e.key])
      if(trail.length>5)trail.shift()
    },true)
    const Base=window.ResizeObserver
    let id=0
    window.ResizeObserver=class extends Base{
      constructor(fn){
        const lines=new Error().stack.split('\n')
        const src=lines.find(x=>x.includes('.mjs:')||x.includes('.js:'))??lines[1]??''
        const name=(++id)+'@'+src.split('/').at(-1)
        super(function(entries,obs){
          const a={at:stamp(),from:name,targets:entries.map(e=>[key(e.target),Math.round(e.contentRect.width),Math.round(e.contentRect.height)])}
          history.push(a)
          if(history.length>13)history.shift()
          const grip=document.querySelector('[data-el=trackSize]')
          const initial=grip?.hidden
          try{return fn.call(this,entries,obs)}
          finally{if(grip&&initial!==grip.hidden)a.grip=[initial,grip.hidden]}
        })
      }
    }
    window.__resizeFailures=failures
    window.addEventListener('error',e=>{
      if(!e.message?.includes('ResizeObserver'))return
      const sample={mode,at:stamp(),step:window.__step,trail:trail.slice(),events:history.slice()}
      failures.push(sample)
      console.info('STUDIO_RESIZE '+JSON.stringify(sample))
    })
  },observerMode)
  page.on('console',item=>{if(item.text().startsWith('STUDIO_RESIZE '))console.info(item.text())})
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
        if (command.op === 'list') return reply({ projects: [...projects.values()].map(({ id, title, kind }) => ({ id, title, kind })) })
        if (command.op === 'import') {
          imports.push(command)
          try { song = project(command, projects.size ? 'preview-' + projects.size : 'preview') }
          catch (error) { errors.push(error.message); return route.fulfill({ status: 400 }) }
          projects.set(song.id, song)
          return reply(song)
        }
        const saved = projects.get(command.id)
        if (command.op === 'open' && saved) return reply(saved)
        if (command.op === 'export' && command.format === 'gp' && saved?.gpSource && command.revision === saved.revision)
          return reply(saved.gpSource)
        errors.push('Unexpected operation ' + command.op)
      }
      errors.push('Unexpected music route ' + path)
      return route.fulfill({ status: 400 })
    })
    await page.goto(origin + '/dashboard/#' + musicStudioPath(installation), { waitUntil: 'domcontentloaded' })
    if (exercise) {
      await page.evaluate(()=>window.__step='exercise')
    await exercise(page, page.getByRole('region', { name: 'Music Studio', exact: true }), directory, fonts)
      assert(fonts.length > 0, 'Choosing notes must reach the player and request an instrument')
      assert.deepEqual(errors, [])
      return
    }
    const app = page.locator('.rt-music-studio .music-studio')
    await page.evaluate(()=>window.__step='checkMidiScore')
    await checkMidiScore(page, app, directory)
    assert.equal(imports.length, 0)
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
    await checkBatch(page, app, directory, song)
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
    await page.evaluate(()=>window.__step='checkBacking')
    await checkBacking(page, app, url, directory, audio, song.bars)
    assert.equal(imports.length, 1)
    await el('gpEditor').click()
    const gp = key => app.locator('[data-gp="' + key + '"]')
    await page.evaluate(()=>window.__step='checkMidiOutput')
    await checkMidiOutput(page, app, gp, directory)
    await gp('format').selectOption('txt')
    const confirmation = page.waitForEvent('dialog').then(dialog => dialog.accept())
    const [tabFile] = await Promise.all([page.waitForEvent('download'), gp('download').click(), confirmation])
    const back = inspectAsciiTab(await readFile(await tabFile.path(), 'utf8'))
    assert.equal(back.notes, 1)
    assert.equal(back.capo, 1)
    assert.equal(back.tempo, 100)
    assert.equal(back.timed, true)
    await page.evaluate(()=>window.__step='checkGpBacking')
    await checkGpBacking(page, app, gp, wave, directory, audio)
    await app.locator('.ms-gp-editor [data-panel=mix]').click()
    await app.locator('[data-mix-mode=master]').click()
    const master = key => app.locator('[data-master="' + key + '"]')
    await master('preset').selectOption({ index: 2 })
    assert.equal(await master('enable').getAttribute('aria-pressed'), 'true')
    await app.locator('.ms-gp-editor').screenshot({ path: join(directory, 'desktop-gp-mastering.png') })
    await gp('format').selectOption('wav')
    await gp('download').click()
    assert.equal(await wave('master').inputValue(), 'mix')
    assert.equal(await wave('level').inputValue(), 'playback')
    const render = async kind => {
      await wave('master').selectOption(kind)
      const [asset] = await Promise.all([page.waitForEvent('download'), wave('run').click()])
      assert.equal(await asset.failure(), null)
      const file = await readFile(await asset.path())
      assert.equal(file.readUInt32LE(40), file.length - 44)
      return file
    }
    const dry = await render('dry'), mixed = await render('mix')
    const span = Math.min(dry.length, mixed.length)
    assert(span > 44 + 44100 * 4)
    assert(!dry.subarray(44, span).equals(mixed.subarray(44, span)))
    assert(mixed.subarray(44).some(n => n !== 0))
    await page.evaluate(()=>window.__step='checkAudioFiles')
    await checkAudioFiles(page, app, wave, gp, mixed, directory)
    await page.evaluate(()=>window.__step='checkPedalAndPulse')
    await checkPedalAndPulse(page, app, gp, wave, directory)
    console.info('Music master bus applied to SoundFont WAV', { dryBytes: dry.length, wetBytes: mixed.length })
    assert.equal(imports.length, 1)
    await page.evaluate(()=>window.__step='checkPowerTab')
    await checkPowerTab(page, app, gp, imports, directory)
    await page.evaluate(()=>window.__step='checkGpText')
    await checkGpText(page, app, directory, imports)
    await page.evaluate(()=>window.__step='checkGpCursor')
    await checkGpCursor(page, app, directory)
    assert.deepEqual(errors, [])
    console.info('Music page, confirmed text TAB, shipped SoundFont, WASM worker and WAV', { bytes: audio.length, peak })
    const beforeRepeats = imports.length
    await page.evaluate(()=>window.__step='checkMeasureRepeats')
    await checkMeasureRepeats(page, app, el, gp, directory)
    assert.deepEqual(imports.slice(beforeRepeats).map(item => item.name), ['Repeats.gp'])
    assert.deepEqual(errors, [])
  } catch (error) {
    console.error('Music page errors', errors, (await page.locator('.rt-music-studio').innerText({ timeout: 2000 }).catch(() => '')).slice(-400))
    await page.screenshot({ path: join(directory, 'desktop-music-failure.png') })
    throw error
  } finally {
    console.info('SOURCE_DONE',observerMode,exercise?.name??'main',await page.evaluate(()=>window.__resizeFailures?.length))
    await context.close()
  }
}
