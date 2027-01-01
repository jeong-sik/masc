import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { controls, trialPage, benchmark } from './daw-probe.mjs'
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
  await benchmark(options.directory, trial => studioSession(parent, { ...options, trial },
    (page, app) => trialPage(page, app, trial)),parent.context().browser().browserType().name())
}

async function studioSession(parent, { prefix, url, serveScore, directory, trial }, exercise) {
  const context = await parent.context().browser().newContext({
    viewport: trial.viewport, hasTouch: trial.touch, acceptDownloads: true,
    ...(trial.agent?{userAgent:trial.agent}:{}),
  })
  const origin = new URL(parent.url()).origin, errors = [], imports = [], fonts = []
  const projects = new Map()
  const page = await context.newPage()
  page.setDefaultTimeout(25000)
  console.info('DAW_BEGIN',trial.name)
  const driver=parent.context().browser().browserType().name()
  const version=parent.context().browser().version()
  await page.addInitScript(()=>{
      const summary=window.__tracker={agent:navigator.userAgent,output:0,latency:0,states:[],messages:{},commands:{},locations:[],beats:[]}
      const clock=AudioContext.prototype.getOutputTimestamp
      AudioContext.prototype.getOutputTimestamp=function(...args){
         summary.output++
         return clock.call(this,...args)
      }
      const latency=Object.getOwnPropertyDescriptor(AudioContext.prototype,'outputLatency')
      if(latency?.get&&latency.configurable){
        Object.defineProperty(AudioContext.prototype,'outputLatency',{...latency,get(){summary.latency++;return latency.get.call(this)}})
      }
      const Original=window.AudioWorkletNode
      window.AudioWorkletNode=class extends Original{
         constructor(ctx,name,options){
           super(ctx,name,options)
           const flow=window.__soundStart
           if (flow) flow.node??=performance.now()
           const inc=(m,k)=>m[k]=(m[k]??0)+1
           const post=this.port.postMessage
           this.port.postMessage=function(data,...args){
              const result=post.call(this,data,...args)
              inc(summary.commands,data.kind)
              const row=flow?.requestFrames.at(-1)
              if(row&&data.kind==='play')row.play??=performance.now()
              return result
           }
           this.port.addEventListener('message',({data})=>{
             inc(summary.messages,data.kind)
             const row=flow?.requestFrames.at(-1)
             if(row?.play!==undefined&&data.kind==='place')row.place??=performance.now()
             if(data.kind==='place'&&summary.locations.length<6)
               summary.locations.push([data.at,data.where.frame,ctx.currentTime,ctx.sampleRate])
             if(data.kind==='pulse'&&summary.beats.length<8)summary.beats.push([data.at,data.pulse.beat])
           })
           ctx.addEventListener('statechange',()=>summary.states.push(ctx.state))
         }
      }
  })
  const instrumentRequest = Promise.withResolvers()
  page.on('console', msg => {
    if (['warning','error'].includes(msg.type())) console.log('AUDIO_HINT', trial.name, msg.text().slice(0,280))
  })
  page.on('pageerror', error => errors.push(error.message))
  let song
  try {
    await context.route('**/*', route => {
      const address = new URL(route.request().url())
      if (address.origin === origin && address.pathname === DASHBOARD_WORKER_URL) return route.abort()
      if (address.origin !== origin) {
        errors.push('Unexpected music preview request ' + address.pathname)
        return route.abort()
      }
      return route.continue()
    })
    await page.route(prefix + '**', serveScore)
    await controls(page, url, trial)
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
      if (trial?.assets && path.startsWith('assets/' + revision + '/')) {
        const name=path.split('/').at(-1)
        const body=trial.assets[name]
        if(!body)return route.abort()
        return route.fulfill({contentType:name.endsWith('.css')?'text/css':'text/javascript',body})
      }
      if (path === 'assets/' + revision + '/studio.mjs')
        return route.fulfill({ contentType: 'text/javascript', body: 'export * from ' + JSON.stringify(url + 'studio-web/studio.mjs') })
      if (path === 'assets/' + revision + '/studio.css')
        return route.fulfill({ contentType: 'text/css', body: '@import "' + url + 'studio-web/studio.css";' })
      if (path.startsWith('instruments/')) {
        fonts.push(path)
        instrumentRequest.resolve()
        return route.fulfill({ status: 404, json: { code: 'no_soundfont' } })
      }
      if (path === 'command') {
        const command = request.postDataJSON()
        const reply = value => route.fulfill({ json: { ok: true, value } })
        if (trial) {
          try { return reply(await trial.command(command)) }
          catch (error) {
            console.error('PROBE_COMMAND_ERROR', command.op, error)
            errors.push(error.message)
            return route.fulfill({ status: 400, json: { ok: false, code: error.studioCode, message: error.message } })
          }
        }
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
    // Chromium can deliver a resize loop as a window error without a
    // Playwright pageerror. Include these errors in both studio sessions.
    const reported = await page.evaluateHandle(() => {
      const messages = []
      window.addEventListener('error', event => messages.push(event.message))
      return messages
    })
    if (exercise) {
      await exercise(page, page.getByRole('region', { name: 'Music Studio', exact: true }), directory, fonts)
      if(trial.expectAudio && fonts.length===0) {
        let handle
        try { await Promise.race([instrumentRequest.promise, new Promise(r=>handle=setTimeout(r,8000))]) }
        finally { clearTimeout(handle) }
      }
      if (trial.expectAudio) assert(fonts.length > 0, 'Choosing notes must reach the player and request an instrument')
      assert.deepEqual(errors, [])
      const registrations=await page.evaluate(async()=> 'serviceWorker' in navigator?(await navigator.serviceWorker.getRegistrations()).length:0)
      assert.equal(registrations,0,'A trial must have its own empty worker registry')
      const mustHear=['flip','units2','inspect3','seq2','scorePoint','timingDevice'].includes(trial.test)
      if(mustHear)await page.waitForFunction(()=>window.__tracker.messages.place>0,null,{timeout:7000})
      const clock=await page.evaluate(()=>window.__tracker)
      console.info((trial.id?'CLOCK_UA ':'CLOCK_TEST ')+JSON.stringify({name:trial.name,driver,version,...clock}))
      if(trial.id){
         assert.equal(clock.agent,trial.agent)
         assert.equal(clock.output>0,trial.expectDevice)
         assert.equal(clock.latency,0)
      }else if(driver==='firefox'&&Number(version.split('.')[0])===162){
         assert.equal(clock.output,0)
         assert.equal(clock.latency,0)
      }else if(mustHear)assert(clock.output>0)
      if(mustHear)assert(clock.commands.play>0&&clock.messages.place>0)
      assert(!clock.messages.failed)
      assert.deepEqual(await reported.jsonValue(), [])
      return
    }
  } catch (error) {
    console.error('Music page errors', errors, (await page.locator('.rt-music-studio').innerText({ timeout: 2000 }).catch(() => '')).slice(-400))
    console.log('STUDIO_MESSAGE', trial.name, await page.locator('[data-el="message"], [data-el="play"]').allTextContents().catch(()=>[]))
    await page.screenshot({ path: join(directory, trial.name+'-failure.png'),timeout:4000 }).catch(()=>{})
    throw error
  } finally { await context.close() }
}
