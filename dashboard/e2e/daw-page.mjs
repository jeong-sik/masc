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
    (page, app) => trialPage(page, app, trial)))
  await checkRulerGuide(parent)
}

async function studioSession(parent, { prefix, url, serveScore, directory, trial }, exercise) {
  const context = await parent.context().browser().newContext({
    viewport: trial.viewport, hasTouch: trial.touch, acceptDownloads: true,
  })
  const origin = new URL(parent.url()).origin, errors = [], imports = [], fonts = []
  const projects = new Map()
  const page = await context.newPage()
  page.setDefaultTimeout(25000)
  console.info('DAW_BEGIN',trial.name)
  await page.addInitScript(guard=>{
    const WorkletNode=window.AudioWorkletNode
    const capture=(...args)=>console.info("AUDIO_MARK",...args)
    const canRead=new WeakSet()
    const calls=window.__timing={guard,skipped:0,read:0,reports:[],events:[]}
    const stamp=AudioContext.prototype.getOutputTimestamp
    AudioContext.prototype.getOutputTimestamp=function(...args){
        if(guard&&!canRead.has(this)){
           if(++calls.skipped<6)capture('clock-not-needed',calls.skipped)
           return {contextTime:0,performanceTime:performance.now()}
        }
        const begin=performance.now()
        const n=++calls.read
        if(n<=6)capture('clock-in',n)
        const out=stamp.call(this,...args)
        if(n<=6)capture('clock-out',n,out.contextTime,performance.now()-begin)
        return out
    }
    window.AudioWorkletNode=class CapturedNode extends WorkletNode{
       constructor(ctx,name,options){
          capture("worklet-create",name,ctx.currentTime,options.processorOptions?.program?.byteLength)
          super(ctx,name,options)
          capture("worklet-created",name,ctx.currentTime)
          const post=this.port.postMessage
          const port=this.port
          port.postMessage=function(data,...args){
             capture("send",data?.kind,ctx.currentTime)
             const start=performance.now()
             const result=post.call(this,data,...args)
             capture('posted',data.kind,performance.now()-start,data.kind==='font'?data.bytes.length:'-')
             if(data.kind==='play'){
               queueMicrotask(()=>capture('play-microtask'))
               setTimeout(()=>capture('play-task'),1)
               requestAnimationFrame(()=>capture('play-frame'))
             }
             return result
          }
          const seen=new Set()
          port.addEventListener('message',event=>{
             const data=event.data
             if(data.kind==='__stage'){
                event.stopImmediatePropagation()
                if(calls.events.length<36){calls.events.push([data.label,data.frame]);capture('stage',data.label,data.frame)}
                return
             }
             if(data.kind==='place'||data.kind==='pulse')canRead.add(ctx)
             if(!seen.has(data.kind)){seen.add(data.kind);calls.reports.push(data.kind);capture("report",data.kind,ctx.currentTime)}
          })
          this.addEventListener('processorerror',()=>capture("processorerror",ctx.currentTime))
       }
    }
    const loader=window.Worklet?.prototype.addModule
    if(loader)Worklet.prototype.addModule=function(...args){
       capture("load",args[0].toString().split('/').at(-1))
       const opened=loader.apply(this,args)
       opened.then(()=>capture('loaded'),()=>capture('load-failed'))
       return opened
    }
    for (const event of ['pointerdown','pointerup','keydown'])document.addEventListener(event,e=>capture('input',event,e.target?.tagName,e.code),true)
    for(const action of ['suspend','resume','close']){
       const apply=AudioContext.prototype[action]
       AudioContext.prototype[action]=function(...args){
         console.info('AUDIO_MARK',action,'begin',this.state,this.currentTime)
         const result=apply.call(this,...args)
         result.then(()=>console.info('AUDIO_MARK',action,'end',this.state,this.currentTime),()=>console.info('AUDIO_MARK',action,'rejected'))
         return result
       }
    }
  },trial.guard)
  page.on('console',e=>{if(e.text().startsWith('AUDIO_MARK'))console.log('FF_AUDIO',trial.name,e.text())})
  page.on('crash',()=>console.error('FF_PAGE_CRASH',trial.name))
  const instrumentRequest = Promise.withResolvers()
  page.on('console', msg => {
    if (['warning','error'].includes(msg.type())) console.log('AUDIO_HINT', trial.name, msg.text().slice(0,280))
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
    await page.route(address=>address.origin===origin&&/\/worklet-[a-zA-Z0-9_-]+\.js$/.test(address.pathname),async route=>{
      const file=new URL(route.request().url()).pathname.split('/').at(-1)
      const code=await readFile(new URL('../../assets/dashboard/assets/'+file,import.meta.url),'utf8')
      const declare=/\bregisterProcessor\(/g
      assert.equal(code.match(declare)?.length,1,'Expected one worklet')
      console.log('TEST_WORKLET',trial.name,file)
      await route.fulfill({contentType:'text/javascript',body:code.replace(declare,'registerWithSignals(')+"\n// Diagnostics only. Report the first few render quanta after the first set of orders.\nfunction registerWithSignals(name,Processor){\n const signal=(port,label)=>port.postMessage({kind:'__stage',label,frame:currentFrame})\n registerProcessor(name,class Probe extends Processor{\n    constructor(options){\n      super(options)\n      signal(this.port,'init')\n      this.i=0\n      this.waiting=false\n      const relay=this.port.onmessage\n      this.port.onmessage=event=>{\n        const cmd=event.data.kind\n        signal(this.port,'arrive-'+cmd)\n        relay.call(this.port,event)\n        if(cmd==='font'||cmd==='play')this.waiting=true\n        signal(this.port,'accepted-'+cmd)\n      }\n    }\n    process(inputs,outputs){\n      const see=this.waiting&&this.i<4\n      if(see)signal(this.port,'begin-'+this.i)\n      const keep=super.process(inputs,outputs)\n      if(see)signal(this.port,'end-'+this.i++)\n      return keep\n    }\n })\n}"})
    })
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
      const status=await page.evaluate(()=>window.__timing)
      console.info('TEST_TIMING '+JSON.stringify({name:trial.name,...status}))
      assert(status.reports.includes('place'))
      assert(!status.reports.includes('failed'))
      assert(status.events.some(([label])=>label==='accepted-play'))
      assert(status.read>0)
      assert.deepEqual(await reported.jsonValue(), [])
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
    assert.deepEqual(await reported.jsonValue(), [])
  } catch (error) {
    console.error('Music page errors', errors, (await page.locator('.rt-music-studio').innerText({ timeout: 2000 }).catch(() => '')).slice(-400))
    console.log('STUDIO_MESSAGE', trial.name, await page.locator('[data-el="message"], [data-el="play"]').allTextContents().catch(()=>[]))
    await page.screenshot({ path: join(directory, trial.name+'-failure.png'),timeout:4000 }).catch(()=>{})
    throw error
  } finally { await context.close() }
}


async function checkRulerGuide(parent) {
  const context=await parent.context().browser().newContext({viewport:{width:1060,height:800}})
  try{
   const page=await context.newPage(),faults=[]
   page.on('pageerror', e=>faults.push(e.message))
   await page.setContent("<!doctype html><html lang=\"ko\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n<meta name=\"color-scheme\" content=\"dark\"><title>Music Studio · 편집 가이드와 성능 검사</title>\n<style>\n*{box-sizing:border-box}\n:root{--bg:#10171f;--panel:#17232e;--edge:#304351;--text:#ecf2f8;--muted:#abbecb;--accent:#77e2c9;--gold:#ffc76b;--sky:#86caff}\nbody{margin:0;background:var(--bg);color:var(--text);font:16px/1.68 -apple-system,BlinkMacSystemFont,\"Apple SD Gothic Neo\",\"Malgun Gothic\",sans-serif;word-break:keep-all;overflow-wrap:anywhere;font-variant-numeric:tabular-nums}\nmain,nav{max-width:1110px;margin:auto;padding:0 25px}nav{display:flex;flex-wrap:wrap;align-items:center;gap:8px 23px;padding-block:16px;border-bottom:1px solid var(--edge);font-size:.9rem}nav strong{letter-spacing:.06em;margin-right:auto}a{color:var(--sky);text-underline-offset:4px;text-decoration-thickness:1px}\nnav a{text-decoration:none;color:var(--muted)}a:hover{color:white;text-decoration:underline}a:focus-visible,input:focus-visible,select:focus-visible,summary:focus-visible,button:focus-visible{outline:3px solid var(--gold);outline-offset:3px}\nheader{padding:44px 0 22px}h1,h2,h3,p,figure{margin:0}h1{font-size:clamp(2rem,5vw,3.45rem);font-weight:740;letter-spacing:-.04em;line-height:1.2}h2{font-size:1.68rem;letter-spacing:-.025em}h3{font-size:1.06rem}header p{margin-top:12px;max-width:75ch;color:var(--muted)}\nsection{padding:32px 0;border-top:1px solid var(--edge);scroll-margin-top:15px}section>p{margin:9px 0 16px;color:var(--muted)}\nsmall,.sub,figcaption{font-size:.87rem;color:var(--muted)}.badge{color:var(--accent);letter-spacing:.03em;font-weight:650;font-size:.84rem;margin:0 0 8px}\n.stamp{border:1px solid var(--edge);background:var(--panel);padding:15px 18px;border-radius:10px;margin-bottom:18px;font-size:.94rem}\n.stamp strong{color:var(--gold)}\ncode,kbd,output{font-family:ui-monospace,SFMono-Regular,Menlo,monospace}kbd{border:1px solid #455e70;border-bottom-width:2px;background:#223240;border-radius:5px;padding:2px 6px;white-space:nowrap;font-size:.87rem;color:var(--text)}code{color:#cde4f5;font-size:.94em}\nfigure{border:1px solid var(--edge);background:#0e151e;border-radius:12px;overflow:hidden}figure img{width:100%;height:auto;object-fit:contain;max-height:min(66vh,674px);display:block}figcaption{padding:10px 18px;border-top:1px solid var(--edge);background:var(--panel)}\n#work{border-top:0;padding-top:12px}#work h2{margin-bottom:10px}\n.row,.chooser{display:flex;gap:8px;align-items:center;flex-wrap:wrap}.chooser{margin:13px 0}\nbutton,input,select{font:inherit;min-height:39px;color:var(--text);background:#0f1b26;border:1px solid #3b5262;border-radius:7px;padding:5px 10px;max-width:100%}\nbutton,select,summary{cursor:pointer}button{font-size:.93rem}button:hover,button[aria-pressed=true]{background:#183833;border-color:var(--accent);color:var(--accent)}\n.steps{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:18px 24px;margin-top:24px}\narticle{border-top:1px solid var(--edge);padding-top:14px}article h3{color:var(--accent)}article p{margin-top:5px;color:#ccdae5;font-size:.96rem}\n.calc{background:var(--panel);border:1px solid var(--edge);padding:20px;border-radius:10px}\n.fields{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:13px;margin:8px 0}label{display:flex;flex-direction:column;gap:4px;color:#cddce5;font-size:.91rem}\n.calc select,.calc input{min-width:0;padding-block:7px;font-size:1rem}.calc .sub{margin-top:8px}\noutput{color:var(--accent);font-size:clamp(1rem,2.1vw,1.3rem);display:block;margin:14px 0}\noutput[data-error=true]{color:var(--gold)}\n.scroll{max-width:100%;overflow:auto;border:1px solid var(--edge);border-radius:10px;margin:12px 0 16px}\ntable{border-collapse:collapse;text-align:left;width:100%;font-size:.91rem}th,td{padding:10px 14px;vertical-align:top;border-bottom:1px solid #293b4b;line-height:1.54}th{background:#20303c;white-space:nowrap;color:#d4e6ef;font-size:.84rem}tr:last-child td{border:0}tbody tr:hover td{background:#192733}\n.num{text-align:right;white-space:nowrap}td.num{color:var(--accent);font-family:ui-monospace,SFMono-Regular,monospace;font-weight:550}td.up{color:var(--gold)}.was{color:var(--muted);font-weight:400}.wide{min-width:780px}.thin{min-width:580px}\nbody[data-browser=CH] .wk,body[data-browser=WK] .ch{display:none}\nul{padding-left:20px;margin:10px 0}li+li{margin-top:7px}\nsummary{font-size:.94rem;color:var(--sky);padding:7px 0}details{margin:8px 0}.proofs a{white-space:nowrap}footer{color:var(--muted);padding:0 0 42px;font-size:.85rem}.good{color:var(--accent)}[hidden]{display:none!important}\n\n.bar-map{margin:14px 0 18px;--count:4}.beat-buttons{display:grid;grid-template-columns:repeat(var(--count),minmax(0,1fr));gap:1px}\n.beat-buttons button{min-height:36px;font:600 .86rem/1.2 ui-monospace,monospace;border-radius:5px 5px 0 0;padding:6px 0}\n.beat-buttons button:disabled{opacity:.54;cursor:default}\n.beat-view{height:39px;position:relative;background-color:#0f1924;background-image:linear-gradient(to right,#4a6279 1px,transparent 1px);background-size:calc(100% / var(--count)) 100%;border-right:1px solid #4a6279;overflow:hidden}\n.beat-view i{position:absolute;height:17px;top:11px;max-width:100%;min-width:2px;background:var(--accent);border-left:2px solid var(--gold);border-radius:2px}\n.beat-view i::before{content:\"\";position:absolute;left:-2px;top:-11px;height:39px;width:2px;background:var(--gold)}\n.ticks{display:flex;gap:18px;justify-content:space-between;color:var(--muted);font: .82rem/1.8 ui-monospace,monospace}\n@media(max-width:700px){main,nav{padding-inline:15px}header{padding-top:26px}nav strong{flex-basis:100%}.steps{grid-template-columns:1fr}.fields{grid-template-columns:repeat(2,minmax(0,1fr))}.calc{padding:14px}body{font-size:15px}.chooser{gap:6px}td,th{padding:9px}.wide{min-width:675px}body:not([data-browser=both]) .wide{min-width:500px}}\n@media print{body{background:white;color:black}nav,.chooser,button{display:none}*{color:black!important;background:white!important;border-color:#bcc8d0!important}.scroll{overflow:visible}table{min-width:0!important;font-size:9pt}figure{break-inside:avoid}h2{break-after:avoid}}\n</style></head><body data-browser=\"both\">\n<nav aria-label=\"섹션\"><strong>MASC　/　Music Studio</strong><a href=\"#work\">사용법</a><a href=\"#coordinates\">좌표 계산</a><a href=\"#timing\">측정값</a><a href=\"#evidence\">검사 기록</a></nav>\n<main><header><p class=\"badge\">음악 편집 · 사용 가이드</p><h1>원하는 음을 찾아 고치고<br>구간을 반복해서 듣기</h1>\n<p>음표를 고르고 <kbd>I</kbd>를 누르면 음높이, 시작, 길이, 세기가 열립니다. 피아노 롤 아래의 <b>속성 I</b>와 악보의 <b>음표 속성 I</b>도 같은 일을 합니다.</p></header><section id=\"coordinates\"><p class=\"badge\">시간 단위</p><h2>마디와 박을 틱으로 바꿔 보기</h2>\n<p>마디 번호와 마디 안의 박은 1에서 시작합니다. 음표 속성의 <b>시작</b>은 곡 처음을 0으로 셉니다. PPQ는 4분음표 한 개의 틱 수입니다. 속성의 ‘박’은 항상 4분음표 길이입니다. 6/8의 눈금 한 박은 8분음표여서 480 PPQ에서는 240틱입니다.</p>\n<div id=\"clock\" class=\"calc\">\n<div class=\"fields\">\n<label>박자표<select id=\"meter\"><option>4/4</option><option>3/4</option><option>6/8</option><option>7/8</option><option>12/8</option></select></label>\n<label>PPQ<input type=\"number\" min=\"1\" max=\"32767\" value=\"480\" id=\"ppq\"></label>\n<label>시작(틱)<input type=\"number\" min=\"0\" value=\"601\" id=\"tick\"></label>\n<label>시작(4분음표 단위)<input type=\"number\" min=\"0\" step=\"any\" value=\"1.2520833333333334\" id=\"quarters\"></label>\n</div>\n<div class=\"fields\"><label>마디<input id=\"bar\" type=\"number\" value=\"1\" min=\"1\"></label><label>마디 안의 박<input type=\"number\" min=\"1\" value=\"2\" id=\"beat\"></label><label>박을 지난 틱<input type=\"number\" min=\"0\" value=\"121\" step=\"any\" id=\"offset\"></label>\n<label>길이(틱)<input id=\"lengthTicks\" type=\"number\" min=\"1\" value=\"239\"></label></div>\n<output id=\"equation\" aria-live=\"polite\">1마디 2박 +121틱 · 시작 601틱 · 끝 840틱</output>\n<div class=\"bar-map\" id=\"barMap\" hidden><div class=\"beat-buttons\" role=\"group\" aria-label=\"이 마디의 다른 박으로 이동\" id=\"beatButtons\"></div><div class=\"beat-view\" aria-hidden=\"true\"><i id=\"noteBand\"></i></div><div class=\"ticks\" id=\"tickEnds\"><span></span><span></span></div><small id=\"barLegend\"></small></div><div class=\"row\"><button type=\"button\" id=\"startExample\">첫 박</button><button type=\"button\" id=\"sameTick\">601틱 예시</button><button type=\"button\" id=\"eighthExample\">6/8에서 같은 위치</button></div>\n<p class=\"sub\">시작 틱 또는 마디와 박을 바꿔 보세요. 하나의 박자표가 이어지는 곡을 가정합니다. 박자가 변하거나 못갖춘마디가 있는 실제 곡은 편집기의 눈금을 따르세요. 이 계산기는 프로젝트 파일을 열거나 고치지 않습니다.</p>\n</div></section></main><script>(function(){\nconst el=id=>document.getElementById(id)\nconst val=id=>el(id).valueAsNumber\nconst put=(id,n)=>{if(el(id).valueAsNumber!==n)el(id).value=String(n)}\nconst out=el('equation')\nconst show=(msg,bad=false)=>{out.textContent=msg;out.dataset.error=String(bad);el(\"barMap\").hidden=bad}\nfunction barMap(num,bar,beat,per,at,len){\n const strip=el('barMap'),keys=el('beatButtons')\n const duration=per*num,first=(bar-1)*duration,last=first+duration\n strip.hidden=false\n strip.style.setProperty('--count',num)\n if(keys.children.length!==num){\n   keys.replaceChildren()\n   for(let i=0;i<num;i++){\n     const key=document.createElement('button')\n     key.type='button';key.textContent=String(i+1)\n     key.onclick=()=>{put('tick',Number(key.dataset.at));calc('tick')}\n     keys.append(key)\n   }\n }\n for(const [i,key] of Array.from(keys.children).entries()){\n    const target=Math.ceil(first+i*per)\n    key.dataset.at=String(target)\n    key.disabled=!Number.isSafeInteger(target+len)||target>=first+(i+1)*per\n    key.setAttribute('aria-pressed',String(beat===i+1))\n    key.title=String(i+1)+'박 · '+(key.disabled?'입력 가능한 틱이 없습니다':target+'틱으로 이동')\n    key.setAttribute('aria-label',key.title)\n }\n const band=el('noteBand')\n band.style.left=(100*(at-first)/duration)+'%'\n band.style.width=(100*Math.min(len,last-at)/duration)+'%'\n el('tickEnds').firstElementChild.textContent=bar+'마디 · '+first+'틱'\n el('tickEnds').lastElementChild.textContent='다음 마디 · '+last+'틱'\n el('barLegend').textContent='노란 선이 시작, 녹색 막대가 길이입니다. 숫자를 누르면 해당 박의 첫 틱으로 옮깁니다.'+(at+len>last?' 이 음은 다음 마디까지 이어집니다.':'')\n}\nfunction calc(from){\n const [num,den]=el('meter').value.split('/').map(Number)\n const q=val('ppq'),len=val('lengthTicks')\n const int=Number.isSafeInteger\n if(!int(q)||q<1||q>32767)return show('PPQ는 1부터 32767 사이의 정수입니다.',true)\n const per=q*4/den\n let at=val('tick')\n if(from==='quarters'){\n   const raw=val('quarters')\n   if(!Number.isFinite(raw)||raw<0)return show('시작 위치는 0 이상입니다.',true)\n   at=Math.round(raw*q)\n }\n if(['bar','beat','offset'].includes(from)){\n   const bar=val('bar'),beat=val('beat'),offset=val('offset')\n   if(!int(bar)||bar<1||!int(beat)||beat<1||beat>num)return show('마디는 1 이상, 박은 1부터 '+num+' 사이의 정수로 입력하세요.',true)\n   if(!Number.isFinite(offset)||offset<0||offset>=per)return show('박을 지난 틱은 0 이상 '+per+' 미만입니다.',true)\n   at=((bar-1)*num+beat-1)*per+offset\n }\n if(!int(at)||at<0||!int(Math.floor(at/per)))return show('시작 위치가 0 이상의 정수 틱이 되도록 입력하세요.',true)\n const beats=Math.floor(at/per),bar=Math.floor(beats/num)+1,beat=beats%num+1,offset=at-beats*per\n put('bar',bar);put('beat',beat);put('offset',offset);put('tick',at)\n if(from!=='quarters')put('quarters',at/q)\n if(!int(len)||len<1||!int(at+len))return show('길이는 1틱 이상이며 음표 끝은 안전한 정수 범위 안이어야 합니다.',true)\n barMap(num,bar,beat,per,at,len)\n const rounded=from==='quarters'&&Math.abs(val('quarters')*q-at)>1e-8?' · 가까운 틱으로 반올림':''\n show(bar+'마디 '+beat+'박'+(offset?' +'+offset+'틱':'')+' · 시작 '+at+'틱 · 끝 '+(at+len)+'틱'+rounded)\n}\nel('clock').addEventListener('input',e=>calc(e.target.id))\nel('meter').addEventListener('change',()=>calc('meter'))\nfunction example(t,m){el('meter').value=m;put('ppq',480);put('tick',t);put('lengthTicks',239);calc('tick')}\nel('startExample').onclick=()=>example(0,'4/4')\nel('sameTick').onclick=()=>example(601,'4/4')\nel('eighthExample').onclick=()=>example(601,'6/8')\ncalc('tick')\n})()</script></body></html>")
   const field=id=>page.locator('#'+id)
   const read=async()=>page.evaluate(()=>{
     const find=id=>document.getElementById(id)
     const note=find('noteBand').getBoundingClientRect(),area=find('noteBand').parentElement.getBoundingClientRect()
     return {tick:find('tick').valueAsNumber,bar:find('bar').valueAsNumber,beat:find('beat').valueAsNumber,
       offset:find('offset').valueAsNumber,start:(note.x-area.x)/(area.width-1),size:note.width/(area.width-1),
       button:[...find('beatButtons').children].findIndex(i=>i.getAttribute('aria-pressed')==='true')+1,
       clipped:document.documentElement.scrollWidth>window.innerWidth}
   })
   const all=[]
   for (const width of [1060,390,320]){
     await page.setViewportSize({width,height:800})
     await field('sameTick').click()
     const here=await read()
     assert.deepEqual([here.tick,here.beat,here.button,here.offset],[601,2,2,121])
     assert(Math.abs(here.start-601/1920)<.002&&Math.abs(here.size-239/1920)<.002)
     await field('eighthExample').click()
     const other=await read()
     assert.deepEqual([other.tick,other.beat,other.button,other.offset],[601,3,3,121])
     assert(Math.abs(other.start-601/1440)<.002&&Math.abs(other.size-239/1440)<.002)
     assert(!here.clipped&&!other.clipped)
     await field('beatButtons').locator('button').nth(4).click()
     assert.equal((await read()).tick,960)
     await field('bar').fill('2')
     assert.equal((await read()).tick,2400)
     await field('lengthTicks').fill('0')
     assert(await field('barMap').isHidden())
     await field('startExample').click()
     assert.equal((await read()).tick,0)
     await field('quarters').fill('1.25')
     assert.equal((await read()).tick,600)
     all.push({width,here,other})
   }
   assert.deepEqual(faults,[])
   console.info('RULER_GUIDE '+JSON.stringify(all))
  }finally{await context.close()}
}
