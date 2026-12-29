import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { cp, mkdir, writeFile, symlink, appendFile, mkdtemp, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { midiSourceFromTracks, exportMidiSource, importMidiSource, midiSourcePattern } from '../../tools/alphatex/midi-source.mjs'
import { observeGesture } from './studio-gesture.mjs'

const root = new URL('../../tools/alphatex/', import.meta.url)
async function versions() {
  const spec = JSON.parse(await readFile(new URL('daw-versions.json', import.meta.url), 'utf8'))
  const controls = {}
  for (const [name, { base, change, table }] of Object.entries(spec.files)) {
    const body = await readFile(new URL(name, root), 'utf8')
    const identify = input => execFileSync('git', ['hash-object','--stdin'], { input, encoding: 'utf8' }).trim()
    assert.equal(identify(body), change)
    if(!base){controls[name]=null; continue}
    const lines = body.split('\n')
    for (const hunk of table) lines.splice(...hunk)
    controls[name] = lines.join('\n')
    assert.equal(identify(controls[name]), base)
  }
  console.info('DAW_INPUTS ' + JSON.stringify({ head: spec.head, base: spec.base, files: Object.keys(controls) }))
  return controls
}


async function bundle(baseline) {
  const tmp=await mkdtemp(join(tmpdir(),'daw-pkg-'))
  const current=fileURLToPath(root)
  try {
    const prior=join(tmp,'tools','alphatex')
    const target=join(tmp,'dashboard','src','lib')
    await mkdir(target,{recursive:true})
    await cp(new URL('../src/lib/sse-wire.mjs',import.meta.url),join(target,'sse-wire.mjs'))
    await cp(current,prior,{recursive:true,filter:f=>f===current||f===current.slice(0,-1)||f.endsWith('/studio-web')||/\.(mjs|css|patch)$/.test(f)})
    await symlink(join(current,'node_modules'),join(prior,'node_modules'),'dir')
    for(const [name,body] of Object.entries(baseline)){
      if(body===null)await rm(join(prior,name))
      else await writeFile(join(prior,name),body)
    }
    const builds={}
    for(const [mode,folder] of Object.entries({base:prior,change:current})){
      const out=join(tmp,'bundle-'+mode)
      execFileSync(process.execPath,[join(folder,'bundle-studio-package.mjs'),out],{cwd:folder,stdio:'inherit'})
      const assets={}
      for(const name of ['studio.mjs','studio.css',...(mode==='change'?['playback-worker.mjs']:[])]){
        assets[name]=await readFile(join(out,name))
      }
      console.info('MUSIC_PACKAGE',mode,Object.entries(assets).map(([n,b])=>[n,b.length]))
      builds[mode]=assets
    }
    return builds
  }finally{await rm(tmp,{recursive:true,force:true})}
}

export async function controls(page, url, trial) {
  await page.addInitScript(blocked=>{
    const Native=window.Worker
    const current=window.__mix={opened:0,posted:0,stopped:0,posts:[],deliveries:[],kind:[]}
    window.Worker=class extends Native{
      constructor(url,...rest){
        const prepare=String(url).endsWith('/playback-worker.mjs')
        if(prepare)current.opened++
        if(prepare&&blocked)throw new DOMException('Not available','SecurityError')
        super(url,...rest)
        this.prepare=prepare
        if(prepare)this.addEventListener('message',e=>current.deliveries.push({at:performance.now(),id:e.data.id,bytes:e.data.bytes?.byteLength,error:e.data.error}))
      }
      postMessage(message,...rest){
        if(this.prepare){
          current.posted++
          current.posts.push({at:performance.now(),id:message.id,edits:message.request.edits.length,lasts:message.request.lasts})
        }
        return super.postMessage(message,...rest)
      }
      terminate(){if(this.prepare)current.stopped++;return super.terminate()}
    }
    const post=MessagePort.prototype.postMessage
    MessagePort.prototype.postMessage=function(message,...rest){
      if(message?.song?.line){
        const {line}=message.song
        const n=line.time.length
        if(n>500){
          let key
          for(let i=0;i<n;i++)if(line.messages[i*4+1]===144){key=line.messages[i*4+2];break}
          current.kind.push({at:performance.now(),kind:message.kind,n,key})
        }
      }
      return post.call(this,message,...rest)
    }
  },!!trial.blocked)
}
function midiExample(tail=0,length=2048) {
  const tracks = Array.from({ length: 12 }, (_, channel) => {
    const pitch = channel === 9 ? 38 : 60 + channel
    const title = channel === 0 ? 'Keys' : channel === 9 ? 'Drums' : 'Part ' + (channel + 1)
    const events = [{ kind:'meta', tick:0, type:3, data:[...new TextEncoder().encode(title)] }]
    for(let event=0; event<length; event++){
      const tick=event*240
      events.push({kind:'channel',tick,bytes:[0x90+channel,pitch,90]},
        {kind:'channel',tick:tick+120,bytes:[0x80+channel,pitch,0]})
    }
    events.push({ kind:'meta', tick:length*240-tail, type:0x2f, data:[] })
    return events
  })
  return Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, {ppq:480})))
}

const desktop={ width:1440, height:900 }, phone={ width:390,height:844 }
export async function benchmark(directory, run) {
  execFileSync('pnpm', ['install', '--frozen-lockfile'], { cwd:root, stdio:'inherit' })
  const { studioCommand } = await import('../../tools/alphatex/studio-command.mjs')
  const baseline = await bundle(await versions())
  const bytes = midiExample(), short = midiExample(60)
  const cases = []
  const specs = ['base','change','change','base','change','base'].map(mode => ({ mode,viewport:desktop }))
  specs.push(...['change','base','base','change','base','change'].map(mode=>({mode,viewport:desktop,partial:true})))
  specs.push({mode:'change',viewport:desktop,blocked:true},{mode:'change',viewport:desktop,cancel:true})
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
    const trial={n,directory,...spec,touch:!!spec.touch,expectAudio:!spec.touch,assets:baseline[spec.mode],bytes:spec.partial?short:bytes,command,calls}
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
 const warnings=[]
 page.on('console',msg=>{if(msg.type()==='warning'&&msg.text().includes('Preparing MIDI on the page'))warnings.push(msg.text())})
 const {el,canvas}=await renderMidi(page,app,trial)
 const p=await points(canvas)
 const x=p.x-p.beat/3+p.beat/10
 const waiting='[data-el=play][data-mode=playing]'
 const playing=()=>app.locator(waiting).waitFor({timeout:30000})
 const state=()=>page.evaluate(()=>window.__mix)
 if(trial.cancel){
   const stopped=await el('play').evaluate(async play=>{
      play.click()
      for(let i=0;i<12&&!window.__mix.posted;i++)await Promise.resolve()
      const ask=window.__mix.posted
      play.click()
      return {ask,mode:play.dataset.mode,cancelled:window.__mix.stopped}
   })
   console.info('PREPARE_CANCELLED',JSON.stringify(stopped))
   assert.equal(stopped.ask,1)
   assert.equal(stopped.cancelled,1)
   assert.notEqual(stopped.mode,'playing')
   await settle(page)
   await el('play').click()
   await playing()
   const bytes=await state()
   assert.equal(bytes.opened,2)
   assert.equal(bytes.deliveries.length,1)
   assert.equal(bytes.kind.at(-1).key,60)
   await el('stop').click()
   trial.result={cancelled:true,stopped,bytes}
   return
 }
 const begin=async event=>page.evaluate(event=>{
    const trace=window.__mix
    trace.gaps=[]
    trace.times=[]
    trace.at=performance.now()
    trace.last=trace.at
    trace.started=-1
    const start=e=>{
      if(event==='keydown'&&!['ArrowUp',' '].includes(e.key))return
      trace.started=performance.now()
      window.removeEventListener(event,start,true)
    }
    window.addEventListener(event,start,true)
    const frame=()=>{
      const t=performance.now()
      trace.gaps.push(t-trace.last)
      trace.times.push(t)
      trace.last=t
      trace.frame=requestAnimationFrame(frame)
    }
    trace.frame=requestAnimationFrame(frame)
 },event)
 const stats=async()=>page.evaluate(()=>{
    const t=window.__mix
    cancelAnimationFrame(t.frame)
    const posted=t.kind.at(-1)
    const elapsed=posted.at-t.started
    if(t.started<0||elapsed<0)throw Error('no audio request')
    const gaps=t.gaps.filter((v,i)=>t.times[i]>=t.started&&t.times[i]-v<=posted.at)
    return {n:gaps.length,max:Math.max(0,...gaps),pauses:gaps.filter(v=>v>50),elapsed,
     bytes:t.deliveries.at(-1)?.bytes,
     prepare:t.deliveries.at(-1)?.at-t.posts.at(-1)?.at||null,
     key:posted.key,events:posted.n}
 })
 await begin('click')
 await el('play').click()
 await playing()
 await settle(page)
 const start=await stats()
 assert.equal(start.key,60)
 const shown=await state()
 console.info('PREPARE_TIMING',JSON.stringify({mode:trial.mode,off:trial.blocked,start,opened:shown.opened,posted:shown.posted}))
 if(trial.mode==='change'){
    assert.equal(shown.opened,1)
    assert.equal(shown.posted,trial.blocked?0:1)
    if(!trial.blocked)assert(start.bytes>0)
 }else assert.equal(shown.opened,0)
 // Edit the first selected note during playback. The player must receive
 // the edited note and the UI must keep this change through the return.
 await el('stop').click()
 await settle(page)
 await page.mouse.click(x,p.y)
 assert(await el('delete').isEnabled())
 await canvas.focus()
 await begin('keydown')
 await page.keyboard.press('Space')
 await playing()
 await settle(page)
 const warm=await stats()
 assert.equal(warm.key,60)
 const last=(await state()).kind.length
 await begin('keydown')
 await page.keyboard.press('ArrowUp')
 await page.waitForFunction(n=>window.__mix.kind.length>n,last,{timeout:30000})
 await settle(page)
 const edited=await stats()
 const current=await state()
 console.info('PLAYING_EDIT',JSON.stringify({edited,opened:current.opened,posted:current.posted}))
 assert.equal(edited.key,61)
 assert.equal(await el('pitch').inputValue(),'61')
 assert.equal(await el('play').getAttribute('data-mode'),'playing')
 if(trial.mode==='change'&&!trial.blocked){
    assert.equal(current.opened,1)
    assert.equal(current.posts.at(-1).edits,1)
    assert.equal(current.posts.at(-1).lasts,491520)
 }
 await el('stop').click()
 await el('undo').click()
 assert(await el('save').isDisabled())
 await el('redo').click()
 assert.equal(await el('pitch').inputValue(),'61')
 if(trial.n<2)await capture(page,trial,'mix')
 const bytes=await download(page,el,'export')
 const notes=readNotes(bytes)
 assert.equal(notes[0].pitch,61)
 assert.equal(notes.length,2048)
 assert((await download(page,el,'original')).equals(trial.bytes))

 let burst
 if(trial.n<2) {
   await canvas.focus()
   await page.keyboard.press('Space')
   await playing()
   await settle(page)
   const before=await state()
   await begin('keydown')
   const presses=[]
   for(let i=0;i<6;i++){
      presses.push(await page.evaluate(()=>performance.now()))
      await page.keyboard.press('ArrowUp')
      await page.evaluate(()=>new Promise(requestAnimationFrame))
   }
   await page.waitForFunction(n=>window.__mix.kind.length>n&&window.__mix.kind.at(-1).key===67,before.kind.length,{timeout:30000})
   await settle(page)
   const delivered=await state()
   const now=await stats()
   burst={...now,keys:delivered.kind.slice(before.kind.length).map(k=>k.key),posts:delivered.posted-before.posted,last:delivered.kind.at(-1).at-presses.at(-1),interval:presses.at(-1)-presses[0]}
   console.info('PLAYING_BURST',JSON.stringify(burst))
   assert.equal(await el('pitch').inputValue(),'67')
   assert.equal(burst.key,67)
   await el('stop').click()
 }
 const sourceLength=midiSourcePattern(importMidiSource(trial.bytes)).ticks
 assert.equal(sourceLength,491520-(trial.partial?60:0))
 assert.equal(warnings.length, trial.blocked?1:0)
 trial.result={sourceLength,warnings,partial:!!trial.partial,blocked:!!trial.blocked,start,warm,edited,burst,opened:current.opened,posted:current.posted}
}
