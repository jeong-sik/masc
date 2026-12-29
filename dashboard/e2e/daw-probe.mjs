import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { appendFile, mkdtemp, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { midiSourceFromTracks, exportMidiSource, importMidiSource, midiSourcePattern } from '../../tools/alphatex/midi-source.mjs'
import { observeGesture } from './studio-gesture.mjs'

import ts from 'typescript'
const root = new URL('../../tools/alphatex/', import.meta.url)
async function versions() {
  const spec = JSON.parse(await readFile(new URL('daw-versions.json', import.meta.url), 'utf8'))
  const controls = {}
  for (const [name, { base, change, table }] of Object.entries(spec.files)) {
    const body = await readFile(new URL('../src/lib/music-player/' + name, import.meta.url), 'utf8')
    const identify = input => execFileSync('git', ['hash-object','--stdin'], { input, encoding: 'utf8' }).trim()
    assert.equal(identify(body), change)
    const lines = body.split('\n')
    for (const hunk of table) lines.splice(...hunk)
    controls[name] = lines.join('\n')
    assert.equal(identify(controls[name]), base)
  }
  console.info('DAW_INPUTS ' + JSON.stringify({ head: spec.head, base: spec.base, files: Object.keys(controls) }))
  return controls
}


export async function controls(page, url, trial) {
  const compile=input=>ts.transpileModule(input,{compilerOptions:{module:ts.ModuleKind.ESNext,target:ts.ScriptTarget.ES2022}}).outputText.replaceAll('../../../../tools/music-rules/music-rules.mjs','./rules.mjs')
  const source=name=>readFile(new URL('../src/lib/music-player/'+name+'.ts',import.meta.url),'utf8')
  const modules={
    'base.mjs':compile(trial.controls['smf.ts']),
    'change.mjs':compile(await source('smf')),
    'song.mjs':compile(await source('song')),
    'rules.mjs':await readFile(new URL('../../tools/music-rules/music-rules.mjs',import.meta.url),'utf8')
  }
  await page.route('**/timing-probe/*.mjs',route=>{
    const name=new URL(route.request().url()).pathname.split('/').at(-1)
    return route.fulfill({contentType:'text/javascript',body:modules[name]})
  })
  await page.addInitScript(()=>{
    const original=MessagePort.prototype.postMessage
    const mark=window.__songTimes={start:0,received:[]}
    addEventListener('pointerup',e=>{
      if(e.target.closest?.('.ms-roll'))mark.start=performance.now()
    },true)
    MessagePort.prototype.postMessage=function(message,...rest){
      const withSong=message?.kind==='play'||message?.kind==='change'
      const start=performance.now()
      const result=original.call(this,message,...rest)
      if(withSong&&message.song?.line)mark.received.push({kind:message.kind,start,elapsed:start-mark.start,post:performance.now()-start,n:message.song.line.time.length,from:message.from})
      return result
    }
  })
}
function midiExample() {
  const tracks = Array.from({ length: 12 }, (_, channel) => {
    const pitch = channel === 9 ? 38 : 60 + channel
    const title = channel === 0 ? 'Keys' : channel === 9 ? 'Drums' : 'Part ' + (channel + 1)
    const events = [{ kind:'meta', tick:0, type:3, data:[...new TextEncoder().encode(title)] }]
    for(let event=0; event<2048; event++){
      const tick=event*240
      events.push({kind:'channel',tick,bytes:[0x90+channel,pitch,90]},
        {kind:'channel',tick:tick+120,bytes:[0x80+channel,pitch,0]})
    }
    events.push({ kind:'meta', tick:2048*240, type:0x2f, data:[] })
    return events
  })
  return Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, {ppq:480})))
}

const desktop={ width:1440, height:900 }, phone={ width:390,height:844 }
export async function benchmark(directory, run) {
  execFileSync('pnpm', ['install', '--frozen-lockfile', '--prod'], { cwd:root, stdio:'inherit' })
  const { studioCommand } = await import('../../tools/alphatex/studio-command.mjs')
  const baseline = await versions()
  const bytes = midiExample()
  const cases = []
  const specs = ['change','change','change','change'].map(mode => ({ mode,viewport:desktop }))

  const errors=[]
  for(const [n,spec] of specs.entries()){
    const work=await mkdtemp(join(tmpdir(),'masc-daw-'))
    const calls=[]
    let workspace
    const command=async ({expected_workspace,...request})=>{
      // The HTTP route validates the workspace, then gives only the command to Studio.
      assert(expected_workspace?.base_path && expected_workspace.masc_root)
      workspace ??= expected_workspace
      assert.deepEqual(expected_workspace,workspace)
      if(request.op === 'record-diagnostic') {
        // The separate native add-on worker isn't installed on dashboard runners.
        assert.deepEqual(Object.keys(request).sort(),['event','op','outcome','reason'])
        calls.push([request.event,request.outcome,request.reason])
        return {recorded:true}
      }
      const answer=await studioCommand(work,request)
      calls.push(request.op)
      return answer
    }
    const trial={n,directory,...spec,touch:!!spec.touch,expectAudio:!spec.touch,controls:baseline,bytes,command,calls}
    try{
      await run(trial)
      const row={n,mode:trial.mode,width:spec.viewport.width,calls,...trial.result}
      console.info('DAW_RESULT '+JSON.stringify(row))
      await appendFile(join(directory,'daw.jsonl'),JSON.stringify(row)+'\n')
      cases.push(row)
    }catch(error){
      console.error('DAW_FAILED',n,spec.mode,error)
      errors.push(n)
      if (n===1 && errors.length === 2) specs.splice(2, 2)
    }finally{await rm(work,{recursive:true,force:true})}
  }
  assert.deepEqual(errors,[])
  assert.equal(cases.length,specs.length)
}

const settle = page => page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))))
async function renderMidi(page,app,trial) {
  const el = key => app.locator('[data-el="'+key+'"]')
  await el('file').setInputFiles({name:'Workroom.mid',mimeType:'audio/midi',buffer:trial.bytes})
  await el('tracks').locator('.ms-track-row').nth(11).waitFor({state:'attached'})
  await el('roll').locator('canvas').waitFor()
  await el('zoom').selectOption('4')
  await el('snap').selectOption('16')
  await el('feel').selectOption('straight')
  await page.evaluate(()=>document.fonts.ready)
  const canvas=el('roll').locator('canvas')
  await canvas.scrollIntoViewIfNeeded()
  await settle(page)
  return {el,canvas}
}

const capture = async (page,trial,name) => page.screenshot({path:join(trial.directory,
  trial.mode+'-'+trial.viewport.width+'-'+name+'.png')})
const download = async (page,el,name)=>{
  await el('fileMenu').locator('summary').click()
  const [receipt]=await Promise.all([page.waitForEvent('download'),el(name).click()])
  assert.equal(await receipt.failure(),null)
  const bytes = await readFile(await receipt.path())
  await receipt.delete()
  return bytes
}
const readNotes = data=>midiSourcePattern(importMidiSource(data)).notes.filter(n=>n.channel===0)
async function points(canvas){
  return canvas.evaluate(node=>{
    const box=node.getBoundingClientRect()
    const row=(box.height-58-25)/25
    const beat=(box.width-62)/Number(node.closest('.music-studio').querySelector('[data-el=zoom]').value)
    return { x:box.x+62+beat/3,y:box.y+25+row*12.5,row,beat,top:box.top,bottom:box.bottom,width:box.width,height:box.height }
  })
}
async function readout(app){
  return app.evaluate(root=>{
    const bar=root.querySelector('.ms-roll-readout')
    if(!bar)return null
    const box=bar.getBoundingClientRect()
    const cells=[...bar.querySelectorAll('span')].filter(span=>span.offsetWidth>0&&span.textContent)
    return {text:cells.map(span=>span.textContent),cuts:cells.filter(s=>s.scrollWidth>s.clientWidth+1).map(s=>s.textContent),
      x:box.left,y:box.top,h:box.height,w:box.width,fit:box.top>=0&&box.bottom<=innerHeight&&box.left>=0&&box.right<=innerWidth}
  })
}

export async function trialPage(page,app,trial){
 const {el,canvas}=await renderMidi(page,app,trial)
 const p=await points(canvas)
 const x=t=>p.x-p.beat/3+p.beat*t
 const y=p.top+12
 await page.evaluate(b=>{window.__midi=b},trial.bytes.toString('base64'))
 const get=()=>page.evaluate(()=>window.__songTimes.received)
 await canvas.focus()
 await page.keyboard.press('Space')
 await app.locator('[data-el=play][data-mode=playing]').waitFor({timeout:25000})
 const steady=await page.evaluate(async()=>{
   const gaps=[]
   let time=performance.now()
   for(let i=0;i<30;i++){
     const then=await new Promise(requestAnimationFrame)
     if(i)gaps.push(then-time)
     time=then
   }
   return gaps
 })
 const samples=[],switches=[]
 for(const [from,to] of [[0,2.5],[1.75,.25],[.5,3],[3.25,1],[.25,2.75],[3,1.25]]) {
   await page.mouse.move(x(from),y)
   const size=(await get()).length
   const finish=await observeGesture(app)
   await page.mouse.down()
   await page.mouse.move(x(to),y,{steps:12})
   await page.mouse.up()
   await page.waitForFunction(size=>window.__songTimes.received.length>size,size,{timeout:10000})
   await settle(page)
   samples.push(await finish())
   const post=(await get()).at(-1)
   switches.push(post)
   assert(post.n>=49152&&post.elapsed>=0,JSON.stringify(post))
   assert.equal(await el('play').getAttribute('data-mode'),'playing')
   assert.deepEqual([Number(await el('loopA').inputValue()),Number(await el('loopB').inputValue())],[Math.min(from,to),Math.max(from,to)])
 }
 if(!trial.n)await capture(page,trial,'live')
 await el('stop').click()
 await settle(page)
 console.info('PLAYER_POST',JSON.stringify(switches))
 const measured=await page.evaluate(async n=>{
  const [base,change,code]=await Promise.all(['base','change','song'].map(m=>import('/timing-probe/'+m+'.mjs')))
  const bytes=Uint8Array.from(atob(window.__midi),c=>c.charCodeAt(0))
  const reader=change.playingMidi()
  const results=[]
  const compare=(a,b)=>{
    if(a.time.length!==b.time.length||a.end!==b.end||a.time.some((v,i)=>v!==b.time[i])||
       a.messages.length!==b.messages.length||a.messages.some((v,i)=>v!==b.messages[i])||
       JSON.stringify(a.pulses)!==JSON.stringify(b.pulses))throw Error('different playback line')
  }
  let checked=0,events=0
  for(let pass=-2;pass<12;pass++){
    const mix=pass%2!==0
    const wish={repeat:{startTick:120,endTick:1320},metronome:mix,visualMetronome:mix,countIn:mix,countBetween:mix,speed:25+25*((pass+2)%4)}
    let last
    for(const mode of ((n+pass%3)%2?['base','change']:['change','base'])){
      const src=pass%3?bytes:bytes.slice()
      const t=performance.now()
      const smf=mode==='base'?base.readSmf(src):reader.read(src)
      const parsed=performance.now()
      const {map}=code.playbackTiming(smf,48000,wish)
      const song=code.songOf(1,smf,map,wish,120)
      const buffers=performance.now()
      const instruments=code.instrumentsOf(song)
      const ready=performance.now()
      if(last){
        compare(last.song.line,song.line)
        compare(last.song.countIn,song.countIn)
        if(song.repeat.between)compare(last.song.repeat.between,song.repeat.between)
        if(JSON.stringify(last.instruments)!==JSON.stringify(instruments))throw Error('instrument mismatch')
        checked++
        events+=song.line.time.length
      }
      last={song,instruments}
      if(pass>=0)results.push({mode,mix,decode:parsed-t,frames:buffers-parsed,total:ready-t})
    }
  }

  let refused=false
  const invalid={speed:125,repeat:null,metronome:false,countIn:false}
  try{const part=reader.read(bytes); code.songOf(1,part,code.playbackTiming(part,48000,invalid).map,invalid,0)}catch{refused=true}
  if(!refused)throw Error('invalid speed accepted')
  const edit=[]
  // Retained bytes, fresh bytes and a correction inside a subarray. All
  // versions must read the actual file, even after a malformed replacement.
  const storage=new Uint8Array(bytes.length+8)
  const view=storage.subarray(4,-4)
  view.set(bytes)
  const pos=view.indexOf(0x90,24)+1
  if(pos<=0||view[pos]!==60)throw Error('missing attack')
  for(let round=0;round<9;round++){
     view[pos]=60+(round%3)
     const order=round%2?['base','change']:['change','base']
     let first
     for(const mode of order){
       const t=performance.now()
       const file=mode==='base'?base.readSmf(view):reader.read(view)
       const cost=performance.now()-t
       if(file.messages[0].first!==view[pos])throw Error('stale attack')
       if(first&&JSON.stringify(first)!==JSON.stringify(file))throw Error('stale clock, event or note')
       first=file
       edit.push({mode,cost})
     }
     let rejected=false
     try{reader.read(view.subarray(0,-6))}catch{rejected=true}
     if(!rejected||reader.read(view).messages[0].first!==view[pos])throw Error('malformed input invalidated cache')
  }
  reader.clear()
  if(reader.read(bytes).messages[0].first!==60)throw Error('stale source')
  return {checked,events,results,edit}
 },trial.n)
 trial.result={measured,samples,switches,steady}
}
