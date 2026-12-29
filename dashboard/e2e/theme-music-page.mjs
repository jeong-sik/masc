import { musicStream } from './studio-stream.mjs'
import { compact } from './compact-tracks.mjs'
import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { trial } from './track-timing.mjs'
import { project as longScore } from './theme-music-interaction.mjs'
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
  const file = longScore('Track timing', 152)
  const initial = project({ name: file.name, data: file.buffer.toString('base64') }, 'preview')
  for (const [j,mode] of ['base','observe','observe','base','observe','base','base','observe'].entries()) {
    await studioSession(parent,{ ...options,initial,mode },(page,app)=>musicStream(page,app,mode+'-'+j))
  }
}

async function studioSession(parent, { prefix, url, serveScore, directory, initial, mode, touch=false }, exercise) {
  const context = await parent.context().browser().newContext({
    viewport: touch ? {width:390,height:844}:{ width: 1512, height: 982 },hasTouch:touch,isMobile:touch,acceptDownloads:true,
  })
  const origin = new URL(parent.url()).origin, errors = [], imports = [], fonts = []
  const projects = new Map([[initial.id, initial]])
  const page = await context.newPage()
  await page.addInitScript(()=>{globalThis.__faults=[];window.addEventListener('error',e=>globalThis.__faults.push([globalThis.__stage||'init',e.message]))})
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
    let served = false, styled = false
    if (mode !== 'base') {
      const style = await readFile(new URL('./observed-studio.css', import.meta.url))
      await page.route(url + 'studio-web/studio.css', route => { styled = true; return route.fulfill({ body: style, contentType: 'text/css' }) })
      let replacement = await readFile(new URL('./observed-tracks.mjs', import.meta.url),'utf8')
      if(mode==='detail'){
        replacement=replacement.replace('    layout()\n    if (!restoring', '    const begin=performance.now();layout();const measured=performance.now();\n    if (!restoring')
          .replace('    repaint()\n  })', '    const pen=performance.now();repaint();const done=performance.now(); window.__panelPhases?.push({layout:+(measured-begin).toFixed(2),restore:+(pen-measured).toFixed(2),draw:+(done-pen).toFixed(2),total:+(done-begin).toFixed(2)})\n  })')
        assert(replacement.includes('const begin=')&&replacement.includes('const done='))
      }
      await page.route(url + 'studio-web/track-panel.mjs', route => { served = true; return route.fulfill({ body: replacement, contentType: 'text/javascript' }) })
    }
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
      await page.locator('.rt-music-studio .music-studio').waitFor()
      assert.equal(served, mode !== 'base')
      assert.equal(styled, mode !== 'base')
      await exercise(page, page.getByRole('region', { name: 'Music Studio', exact: true }), directory, fonts)
      assert.equal(fonts.length,0,'Toggling tracks does not play notes')
      const faults=await page.evaluate(()=>globalThis.__faults)
      console.info('TRIAL_ERRORS '+JSON.stringify({mode,errors,faults}))
      assert.deepEqual(errors, [])
      assert.deepEqual(faults, [])
      return
    }
    const app = page.locator('.rt-music-studio .music-studio')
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
    await checkBacking(page, app, url, directory, audio, song.bars)
    assert.equal(imports.length, 1)
    await el('gpEditor').click()
    const gp = key => app.locator('[data-gp="' + key + '"]')
    await checkMidiOutput(page, app, gp, directory)
    await gp('format').selectOption('txt')
    const confirmation = page.waitForEvent('dialog').then(dialog => dialog.accept())
    const [tabFile] = await Promise.all([page.waitForEvent('download'), gp('download').click(), confirmation])
    const back = inspectAsciiTab(await readFile(await tabFile.path(), 'utf8'))
    assert.equal(back.notes, 1)
    assert.equal(back.capo, 1)
    assert.equal(back.tempo, 100)
    assert.equal(back.timed, true)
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
    await checkAudioFiles(page, app, wave, gp, mixed, directory)
    await checkPedalAndPulse(page, app, gp, wave, directory)
    console.info('Music master bus applied to SoundFont WAV', { dryBytes: dry.length, wetBytes: mixed.length })
    assert.equal(imports.length, 1)
    await checkPowerTab(page, app, gp, imports, directory)
    await checkGpText(page, app, directory, imports)
    await checkGpCursor(page, app, directory)
    assert.deepEqual(errors, [])
    console.info('Music page, confirmed text TAB, shipped SoundFont, WASM worker and WAV', { bytes: audio.length, peak })
    const beforeRepeats = imports.length
    await checkMeasureRepeats(page, app, el, gp, directory)
    assert.deepEqual(imports.slice(beforeRepeats).map(item => item.name), ['Repeats.gp'])
    assert.deepEqual(errors, [])
  } catch (error) {
    console.error('Music page errors', errors, (await page.locator('.rt-music-studio').innerText({ timeout: 2000 }).catch(() => '')).slice(-400))
    await page.screenshot({ path: join(directory, 'desktop-music-failure.png') })
    throw error
  } finally { await context.close() }
}
