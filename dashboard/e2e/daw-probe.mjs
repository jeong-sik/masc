import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { cp, mkdir, writeFile, symlink, appendFile, mkdtemp, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { midiSourceFromTracks, exportMidiSource, importMidiSource, midiSourcePattern } from '../../tools/alphatex/midi-source.mjs'
import { observeGesture } from './studio-gesture.mjs'

const root = new URL('../../tools/alphatex/', import.meta.url)

const settle = page => page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))))
async function renderMidi(page,app,trial) {
  const el = key => app.locator('[data-el="'+key+'"]')
  await el('file').setInputFiles({name:'Workroom.mid',mimeType:'audio/midi',buffer:trial.bytes})
  await el('tracks').locator('.ms-track-row').nth(trial.single?0:11).waitFor({state:'attached',timeout:60000})
  await el('roll').locator('canvas').waitFor()
  const extra=trial.test==='loopBoxes'||trial.test==='ruler'?['loop']
    :trial.test==='inspect3'||trial.test==='units2'?['properties']:[]
  if(extra.length){
     const options=el('toolChoice')
     await options.locator('summary').click()
     for(const id of extra){
        const box=options.locator('input[value="'+id+'"]')
        assert(!await box.isChecked())
        await box.check()
        assert(await box.isChecked())
     }
     if(trial.test==='units2'&&[1440,390].includes(trial.viewport.width)){
        const chosen=options.locator('input[value="properties"]')
        await chosen.scrollIntoViewIfNeeded()
        await capture(page,trial,'choice')
     }
     await options.locator('summary').click()
     assert(!await options.evaluate(el=>el.open))
  }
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
  trial.name+'-'+name+'.png')})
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
    const ruler=parseFloat(getComputedStyle(node.closest('.ms-roll')).getPropertyValue('--ms-ruler'))
    const row=(box.height-58-ruler)/25
    const beat=(box.width-62)/Number(node.closest('.music-studio').querySelector('[data-el=zoom]').value)
    return { x:box.x+62+beat/3,y:box.y+ruler+row*12.5,ruler,row,beat,top:box.top,bottom:box.bottom,width:box.width,height:box.height }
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

async function traceWorkers(page, url, trial) {
  await page.addInitScript(blocked=>{
    const Native=window.Worker
    const current=window.__mix={opened:0,posted:0,stopped:0,posts:[],deliveries:[],kind:[]}
    window.Worker=class extends Native{
      constructor(url,...rest){
        const prepare=String(url).endsWith('/playback-worker.mjs')
        if(prepare)current.opened++
        if(prepare&&(blocked||current.deny))throw new DOMException('Not available','SecurityError')
        super(url,...rest)
        this.prepare=prepare
        if(prepare)this.addEventListener('message',e=>current.deliveries.push({at:performance.now(),id:e.data.id,bytes:e.data.bytes?.byteLength,error:e.data.error}))
      }
      postMessage(message,...rest){
        if(this.prepare){
          if(current.denyPost)throw new DOMException('Cannot transfer','DataCloneError')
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
          const at=performance.now()
          let channels
          if(current.inspect){
            channels=Array(12).fill(0)
            for(let i=0;i<n;i++)channels[line.messages[i*4+1]&15]++
          }
          current.kind.push({at,kind:message.kind,n,key,channels})
        }
      }
      return post.call(this,message,...rest)
    }
  },!!trial.blocked)
}

let known
async function watchFirstNote(page,url,trial){
 await page.addInitScript(mode=>{
   const trace=window.__soundStart={mode,events:[],worklets:[],ready:[],requestFrames:[],creation:[],closed:0}
   const now=()=>performance.now()
   const parse=x=>new URL(typeof x==='string'||x instanceof URL?x:x.url,document.baseURI).href
   const nativeFetch=window.fetch.bind(window)
   window.fetch=(...args)=>{
     const url=parse(args[0])
     if(!url.includes('.wasm'))return nativeFetch(...args)
     const mark={url,start:now(),source:trace.requestFrames.length?'player':'prepare'}
     trace.events.push(mark)
     const response=mode==='missing-program'&&trace.events.length===1?Promise.resolve(new Response(null,{status:503})):nativeFetch(...args)
     response.then(r=>{mark.response=now();mark.ok=r.ok},()=>mark.error=true)
     return response
   }
   const AC=window.AudioContext
   window.AudioContext=class extends AC{
     constructor(...args){
       const init={begin:now()}
       super(...args)
       trace.creation.push(init)
       init.end=now()
       const outlet=this.audioWorklet,load=outlet.addModule.bind(outlet),resume=this.resume.bind(this),suspend=this.suspend.bind(this),close=this.close.bind(this)
       const waiting=Promise.withResolvers()
       let played=false
       this.close=(...args)=>{
         trace.closed++
         waiting.resolve()
         return close(...args)
       }
       this.suspend=(...args)=>{
         const call=suspend(...args)
         return mode==='late'&&!played?call.then(()=>waiting.promise):call
       }
       this.resume=(...args)=>{
          const rec={begin:now(),state:this.state}
          trace.ready.push(rec)
          played=true
          const value=resume(...args)
          rec.sent=now()
          waiting.resolve()
          value.then(()=>rec.end=now(),()=>rec.error=true)
          return value
       }
       outlet.addModule=(u,...args)=>{
          const rec={url:parse(u),begin:now(),how:trace.requestFrames.length?'play':'prepare'}
          trace.worklets.push(rec)
          const value=mode==='missing-processor'&&trace.worklets.length===1?Promise.reject(new Error('test unavailable processor')):load(u,...args)
          rec.sent=now()
          value.then(()=>{rec.ready=now()},e=>{rec.failed=e.name})
          return value
       }
     }
   }
   addEventListener('pointerdown',e=>{
     if(e.target.tagName!=='CANVAS'||!e.target.closest('.ms-roll'))return
     const row={begin:now()}
     trace.requestFrames.push(row)
     requestAnimationFrame(()=>{row.frame=now()})
     window.addEventListener('pointerdown',()=>row.release=now(),{once:true})
   },true)
 },trial.experiment)
}

export async function controls(page,url,trial){
 if(trial.test==='attack')await watchFirstNote(page,url,trial)
 if(['mix3','mixSolo','recoverStep'].includes(trial.test)){
  await page.addInitScript(()=>{
   const history=window.__deviceCalls=[]
   const proto=window.AudioContext.prototype
   for(const op of ['resume','suspend']){
    const original=proto[op]
    proto[op]=function(...args){
      const row={op,state:this.state,start:performance.now(),initial:this.currentTime}
      history.push(row)
      const done=Reflect.apply(original,this,args)
      done.then(()=>{
         row.end=performance.now()
         row.elapsed=+(row.end-row.start).toFixed(2)
         row.final=this.currentTime
         row.ended=this.state
      },error=>{row.error=error.message})
      return done
    }
   }
  })
 }

 await traceWorkers(page,url,trial)
 if(trial.test!=="seq2")return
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
  console.info('DAW_BASELINE ' + JSON.stringify({ head: spec.head, base: spec.base, files: Object.keys(controls) }))
  assert.equal(spec.base,verified.base)
  assert.equal(spec.head,verified.head)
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
      for(const name of ['studio.mjs','studio.css','playback-worker.mjs']){
        assets[name]=await readFile(join(out,name))
      }
      console.info('MUSIC_PACKAGE',mode,Object.entries(assets).map(([n,b])=>[n,b.length]))
      builds[mode]=assets
    }
    return builds
  }finally{await rm(tmp,{recursive:true,force:true})}
}


const tests={
attack:(()=>{
function midiExample() {
  const tracks = Array.from({ length: 12 }, (_, channel) => {
    const pitch = channel === 9 ? 38 : 60 + channel
    const title = channel === 0 ? 'Keys' : channel === 9 ? 'Drums' : 'Part ' + (channel + 1)
    const events = [{ kind:'meta', tick:0, type:3, data:[...new TextEncoder().encode(title)] }]
    for(let event=0; event<128; event++){
      const tick=event*240
      events.push({kind:'channel',tick,bytes:[0x90+channel,pitch,90]},
        {kind:'channel',tick:tick+120,bytes:[0x80+channel,pitch,0]})
    }
    events.push({ kind:'meta', tick:128*240, type:0x2f, data:[] })
    return events
  })
  return Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, {ppq:480})))
}


async function trialPage(page,app,trial) {
 const started=Date.now()
 const {el,canvas}=await renderMidi(page,app,trial)
 const open=Date.now()-started,point=await points(canvas)
 const x=point.x-point.beat/3+point.beat*0.1,y=point.y
 if(trial.experiment==='missing-processor')await page.waitForFunction(()=>window.__soundStart.closed===1,null,{timeout:6000})
 if(trial.experiment==='missing-program')await page.waitForFunction(()=>window.__soundStart.events[0]?.ok===false,null,{timeout:6000})
 const idle=await page.evaluate(()=>({plays:window.__tracker.commands.play??0,started:window.__soundStart.node??null,context:window.__soundStart.ready.length}))
 assert.equal(idle.plays,0)
 assert.equal(idle.started,null)
 assert.equal(idle.context,0)
 const heard=[]
 for(let i=0;i<2;i++){
   await page.mouse.move(x,y)
   const stop=await observeGesture(app)
   await page.mouse.down()
   await page.mouse.up()
   await page.waitForFunction(n=>window.__soundStart.requestFrames[n]?.place!==undefined,i,{timeout:11000})
   await settle(page)
   heard.push(await stop())
   assert.equal(Number(await el('pitch').inputValue()),60)
   await page.waitForFunction(n=>window.__tracker.messages.ended>=n,i+1,{timeout:11000})
 }
 const trace=await page.evaluate(()=>window.__soundStart)
 console.info("SOUND_FIRST "+JSON.stringify({name:trial.name,...trace}))
 const module=trace.worklets[0]?.url,wasm=trace.events.find(e=>e.url?.includes('masc-sound'))?.url
 if(!known)known={module,wasm}
 const fault=trial.experiment
 if(fault==='late'){
   assert(trace.worklets[0].how==='play'&&trace.events[0].source==='player')
 }else{
   assert.equal(trace.worklets[0].how,'prepare')
   assert.equal(trace.events[0].source,'prepare')
 }
 assert(trace.worklets.at(-1).ready&&trace.events.at(-1).ok)
 if(fault==='missing-processor'){
   assert.equal(trace.worklets.length,2)
   assert(trace.worklets[0].failed&&trace.worklets[1].how==='play')
   assert.equal(trace.creation.length,2)
   assert.equal(trace.closed,1)
 }else{
   assert.equal(trace.creation.length,1)
   assert.equal(trace.worklets.length,1)
 }
 if(fault==='missing-program'){
   assert.equal(trace.events.length,2)
   assert(!trace.events[0].ok&&trace.events[1].source==='player')
 }else assert.equal(trace.events.length,1)
 assert(trace.requestFrames.length===2)
 assert(trace.requestFrames.every(s=>s.play>=s.begin&&s.place>=s.play))
 assert(await el('save').isDisabled())
 await el('play').click()
 await app.locator('[data-el=play][data-mode=playing]').waitFor()
 await page.waitForFunction(()=>window.__tracker.commands.play===3)
 await el('stop').click()
 await settle(page)
 await canvas.scrollIntoViewIfNeeded()
 await settle(page)
 const inspector=app.locator('.ms-roll-properties')
 const read=()=>app.evaluate(root=>[root.querySelector('.ms-roll-pitch').innerText,root.querySelector('.ms-roll-time').innerText,root.querySelector('[data-el=tick]').valueAsNumber,root.querySelector('[data-el=pitch]').valueAsNumber])
 const original=await read()
 assert.equal(original[3],60)
 assert(await inspector.isVisible())
 const gesture=async(kind)=>{
   const p=await points(canvas),sx=p.x-p.beat/3+p.beat*.1
   await page.mouse.move(sx,p.y)
   await page.mouse.down()
   const collide=kind==='overlap'
   await page.mouse.move(sx+p.beat*(collide ? 0.5 : 0.25),p.y-(collide?0:3)*p.row,{steps:8})
   await settle(page)
   const preview=await read()
   assert.equal(preview[3],60)
   assert(!(await inspector.isVisible()))
   assert.notEqual(preview[1],original[1])
   const watch=await app.evaluateHandle(root=>{
     const mutations=[]
     const text=new MutationObserver(events=>{for(const e of events)mutations.push(e.oldValue)})
     for(const cell of root.querySelectorAll('.ms-roll-time,.ms-roll-pitch'))text.observe(cell,{subtree:true,characterData:true,characterDataOldValue:true})
     return ()=>{text.disconnect();return mutations}
   })
   if(kind==='escape')await page.keyboard.press('Escape')
   await page.mouse.up()
   await settle(page)
   const edits=await watch.evaluate(f=>f())
   await watch.dispose()
   const final=await read()
   console.info('FINAL_COORDS '+JSON.stringify({name:trial.name,kind,original,preview,edits,final}))
   assert(await inspector.isVisible())
   if(kind==='accept'){
     assert.deepEqual(final.slice(0,2),preview.slice(0,2))
     assert.equal(final[3],63)
     assert.equal(final[2],.25)
     assert.equal(edits.length,0)
     assert(!(await el('undo').isDisabled()))
     await el('undo').evaluate(b=>b.click())
     await settle(page)
     assert.deepEqual(await read(),original)
   }else assert.deepEqual(final,original)
   assert(await el('undo').isDisabled())
   if(collide)assert((await el('message').textContent()).includes('겹칩니다'))
   return {kind,original,preview,edits,final}
 }
 const drops=[]
 for(const type of ['escape','overlap','accept'])drops.push(await gesture(type))
 const exported=readNotes(await download(page,el,'export'))
 assert.equal(exported.length,24576)
 assert.deepEqual(exported.slice(0,2).map(o=>[o.pitch,o.start,o.duration,o.velocity]),[[60,0,120,90],[60,240,120,90]])
 trial.result={open,experiment:trial.experiment,heard,trace,idle,drops,exported:exported.length}
}

return {example:midiExample,trialPage}
})(),
scorePoint:(()=>{
function midiExample(eighth=false) {
  const tracks = Array.from({ length: 12 }, (_, channel) => {
    const initial = channel === 9 ? 38 : 60 + channel
    const title = channel === 0 || channel === 11 ? 'Keys' : channel === 9 ? 'Drums' : 'Part ' + (channel + 1)
    const events = [{ kind:'meta', tick:0, type:3, data:[...new TextEncoder().encode(title)] }]
    if(eighth&&channel===0)events.push({kind:'meta',tick:0,type:0x58,data:[6,3,24,8]})
    for(let bar=0; bar<64; bar++){
      const tick=bar*1920, pitch=channel===11 ? (bar===0?36:84) : initial
      events.push({kind:'channel',tick,bytes:[0x90+channel,pitch,90]},
        {kind:'channel',tick:tick+480,bytes:[0x80+channel,pitch,0]})
    }
    events.push({ kind:'meta', tick:1920*64, type:0x2f, data:[] })
    return events
  })
  return Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, {ppq:480})))
}


async function trialPage(page,app,trial){
  const {el,canvas}=await renderMidi(page,app,trial)
  const paper=el('paper'),info=el('noteDetails'),name=el('noteName'),position=el('pickedTime')
  const num=async field=>Number(await el(field).inputValue())
  const current=async()=>[await num('pitch'),await num('tick'),await num('duration'),await num('velocity')]
  const press=async who=>trial.touch?who.tap():who.click()
  const focused=who=>who.evaluate(n=>n===document.activeElement)
  const geometry=()=>info.evaluate(button=>{
    const screen=button.closest('[data-el=document]').getBoundingClientRect()
    const frame=button.closest('.ms-inspector').getBoundingClientRect()
    const box=button.getBoundingClientRect()
    const right=Math.min(innerWidth,screen.right,frame.right)
    const left=Math.max(0,screen.left,frame.left)
    const fits=box.left>=left-1&&box.right<=right+1&&box.bottom<=Math.min(screen.bottom,innerHeight)+1&&box.top>=Math.max(0,screen.top)-1
    const ink=[...button.children].map(node=>{
       const r=node.getBoundingClientRect(),target=document.elementFromPoint(r.left+r.width/2,r.top+r.height/2)
       return {word:node.textContent,hit:button.contains(target),fit:r.left>=box.left-1&&r.right<=box.right+1&&r.top>=box.top-1&&r.bottom<=box.bottom+1}
    })
    return {x:box.left,y:box.top,w:box.width,h:box.height,fits,ink,doc:screen.height,over:document.body.scrollWidth-innerWidth}
  })
  const visible=async label=>{
    await info.waitFor()
    await settle(page)
    const initial=await geometry()
    const sheet=await paper.evaluate(n=>{
      const rect=e=>e?[e.getBoundingClientRect().top,e.getBoundingClientRect().bottom,e.clientHeight,e.scrollTop]:null
      const doc=n.closest('[data-el=document]')
      const notes=[...n.querySelectorAll('[data-note-id].is-picked')].map(note=>{
        const b=note.getBoundingClientRect(), x=b.x+b.width/2, y=b.y+b.height/2
        return {part:note.dataset.part,x,y,hit:note.contains(document.elementFromPoint(x,y))}
      })
      return {doc:rect(doc),score:rect(n),notes,inspector:rect(doc.querySelector('.ms-inspector'))}
    })
    console.info('PICK_VIEW '+JSON.stringify({trial:trial.name,label,initial,sheet}))
    if(!initial.fits)await capture(page,trial,'before-'+label)
    assert(initial.fits&&initial.ink.every(r=>r.hit&&r.fit),JSON.stringify({initial,sheet}))
    await settle(page)
    const result=await geometry()
    const row={label,initial:initial.fits,...result}
    console.info('DETAIL_LAYOUT '+JSON.stringify({id:trial.name,...row}))
    if(label==='pick'||label==='edited')await capture(page,trial,label)
    assert(result.fits&&result.ink.length===3&&result.ink.every(m=>m.hit&&m.fit),JSON.stringify(row))
    assert(result.over<=1&&(!trial.touch||result.h>=44))
    return row
  }
  const open=async target=>{
     await press(target)
     await el('noteValues').waitFor()
     assert(await focused(el('pitch')))
     assert(await el('pitch').isEditable())
  }
  const close=async()=>{
     await el('noteValues').waitFor({state:'hidden'})
     assert(await focused(paper))
  }
  assert(!await info.isVisible())
  await press(el('scoreView'))
  await paper.waitFor()
  assert(!await info.isVisible())
  const tool=app.locator('[data-tool=properties]')
  assert(!await tool.isVisible(),'Start with the optional toolbar button put away')
  const one=paper.locator('[data-part=staff][data-note-id]').first()
  await one.scrollIntoViewIfNeeded()
  const gesture=await observeGesture(app)
  await press(one)
  await settle(page)
  const picked=await gesture()
  const first=trial.control||trial.navigation?undefined:await visible('pick')
  assert.equal(await position.textContent(),'1마디 1박')
  assert(!await el('noteValues').isVisible())
  if(trial.navigation==='scoreKeys'){
    const key=k=>page.keyboard.press(k)
    const what=async()=>{
      await key('i')
      await el('noteValues').waitFor({timeout:3500})
      assert(await focused(el('pitch')))
      await el('timeUnit').selectOption('tick')
      const values=await current()
      await el('cancelProperties').click()
      await close()
      return values
    }
    const source=await what()
    await key('c')
    await settle(page)
    const repeat=await what()
    await press(one)
    await key('l')
    await settle(page)
    const tied=await what()
    await key('Control+z')
    await key('Control+z')
    await settle(page)
    await press(one)
    const undone=await what()
    const tab=paper.locator('[data-part=tab][data-note-id].is-picked').first()
    await tab.click()
    await key('5')
    await key('Alt+F10')
    await settle(page)
    assert(await focused(el('toolChoice').locator('summary')))
    await key('Escape')
    assert(await focused(paper))
    const fret=await what()
    await key('Control+z')
    await settle(page)
    await press(one)
    const restored=await what()
    await key('v')
    await settle(page)
    const loop=()=>el('loop').getAttribute('aria-pressed')
    const prior=await loop()
    await key('l')
    const changed=await loop()
    await key('l')
    const last=await loop()
    const record={id:trial.name,source,repeat,tied,undone,fret,restored,prior,changed,last}
    console.info('TOOL_SCORE '+JSON.stringify(record))
    assert.deepEqual(source,[60,0,480,90])
    assert.deepEqual(repeat,[60,480,480,90])
    assert.deepEqual(tied,[60,0,960,90])
    assert.deepEqual(undone,source)
    assert.deepEqual(fret,[64,0,480,90])
    assert.deepEqual(restored,source)
    assert(prior===last&&changed!==prior)
    trial.result=record
    return
  }
  if(trial.navigation==='pointer'){
    const {takeOut,putAway}=await import('./theme-music-buttons.mjs')
    const pulse=el('metronome'),toggle=el('toolChoice').locator('summary')
    const wk=page.context().browser().browserType().name()==='webkit'
    const key=k=>page.keyboard.press(k),back=wk?'Alt+Shift+Tab':'Shift+Tab'
    const at=()=>toggle.evaluate(n=>{
       const a=document.activeElement,p=n.closest('.music-studio').querySelector('[data-el=metronome]')
       return {origin:a===n,found:a===p,active:a.dataset.el||a.tagName,ring:a.matches(':focus-visible'),shown:!!p.getClientRects().length,on:p.getAttribute('aria-pressed')}
    })
    await takeOut(app,'metronome')
    await pulse.click()
    await putAway(app,'metronome')
    await settle(page)
    const start=await at()
    assert(start.shown&&start.on==='true')
    await key(back)
    const next=await at(),trace=[]
    if(next.found){
      for(const [stroke,on] of [['Enter','false'],['Space','true'],['Space','false']]){
        await key(stroke)
        const hit=await at()
        assert(hit.found&&hit.on===on&&hit.shown)
        trace.push(hit)
      }
      await key(wk?'Alt+Tab':'Tab')
      await pulse.waitFor({state:'hidden'})
    }
    const row={id:trial.name,mode:trial.mode,start,next,trace,back,end:await at()}
    console.info('TOOL_POINTER '+JSON.stringify(row))
    if(trial.mode==='change')assert(next.found&&trace.length===3,JSON.stringify(row))
    trial.result=row
    return
  }
  if(trial.navigation==='trip'){
    const menu=el('toolChoice'),toggle=menu.locator('summary'),key=chord=>page.keyboard.press(chord)
    const wk=page.context().browser().browserType().name()==='webkit'
    const tab=wk?'Alt+Tab':'Tab'
    const entries=[],values=[await num('pitch'),await num('velocity')]
    const stamp=()=>toggle.evaluate(label=>{
      const box=label.getBoundingClientRect(),row=label.closest('.ms-transport').getBoundingClientRect()
      const whole=box.left>=row.left-1&&box.right<=row.right+1&&box.left>=-1&&box.right<=innerWidth+1
      const outline=getComputedStyle(label).outlineStyle
      const left=box.x+box.width/2,top=box.y+box.height/2
      return {whole,outline,top:label.closest('[data-el=document]').scrollTop,left:label.closest('.ms-transport').scrollLeft,focus:document.activeElement===label,visible:label.contains(document.elementFromPoint(left,top)),
        ring:label.matches(':focus-visible'),open:label.parentElement.open,x:left,y:top}
    })
    await toggle.evaluate(label=>{
      const track=window.visits=[]
      document.addEventListener('keydown',event=>{
        if(!event.altKey||event.key!=='F10')return
        const action={start:performance.now(),from:event.target.dataset.el||event.target.tagName}
        track.push(action)
        window.addEventListener('keydown',e=>{
          action.used=e.defaultPrevented
          action.handled=performance.now()-action.start
          requestAnimationFrame(()=>{action.next=performance.now()-action.start})
        },{once:true})
      },true)
      label.addEventListener('focus',()=>{
        const action=track.at(-1)
        if(action&&action.ms===undefined)action.ms=performance.now()-action.start
      })
    })
    const visit=async (origin,editor)=>{
      assert(await focused(editor),origin+' should have focus')
      const before=await stamp()
      const head=await el('seek').inputValue()
      await key('Alt+F10')
      await settle(page)
      const shown=await stamp()
      const route={origin,before,shown,head}
      entries.push(route)
      console.info('TOOL_TOP '+JSON.stringify({name:trial.name,...route}))
      assert(shown.focus&&shown.whole&&shown.visible&&!shown.open&&shown.outline!=='none',JSON.stringify(route))
      await capture(page,trial,origin+'-transport')
      await key(origin==='paper'?'Enter':'Space')
      await menu.locator('input[value=repeat]').waitFor({timeout:3500})
      await key(tab)
      const inChoice=await menu.evaluate(n=>({inside:n.contains(document.activeElement),cls:document.activeElement.className,tag:document.activeElement.tagName,what:document.activeElement.value,open:n.open}))
      if(!inChoice.inside||!inChoice.open||inChoice.tag!=='INPUT')console.info('TOOL_MENU '+JSON.stringify(inChoice))
      assert(inChoice.inside&&inChoice.open&&inChoice.tag==='INPUT')
      route.item=inChoice.what
      // Two changes restore the user's setting.
      const was=await page.evaluate(()=>document.activeElement.checked)
      await key('Space')
      assert.notEqual(await page.evaluate(()=>document.activeElement.checked),was)
      await key('Space')
      assert.equal(await page.evaluate(()=>document.activeElement.checked),was)
      await key('Escape')
      const shut=await stamp()
      assert(!shut.open&&shut.focus,JSON.stringify(shut))
      await key('Escape')
      await settle(page)
      route.after=await stamp()
      route.back=await focused(editor)
      assert(Math.abs(before.top-route.after.top)<1&&Math.abs(before.left-route.after.left)<1,JSON.stringify(route))
      route.values=[await num('pitch'),await num('velocity')]
      route.playhead=await el('seek').inputValue()
      route.saved=await el('save').isDisabled()
      assert(route.back&&route.head===route.playhead&&route.saved,JSON.stringify(route))
      assert.deepEqual(route.values,values)
      await capture(page,trial,origin+'-return')
    }
    await visit('paper',paper)
    await key('i')
    await el('noteValues').waitFor()
    assert(await focused(el('pitch')))
    await key('Alt+F10')
    assert(await focused(el('pitch')))
    await key('Escape')
    await close()
    await key('v')
    await settle(page)
    const roll=el('roll').locator('canvas').first()
    await visit('roll',roll)
    await key('v')
    await settle(page)
    assert(await focused(paper))
    const visits=await page.evaluate(()=>window.visits)
    const returned=await position.textContent()
    const result={id:trial.name,mode:trial.mode,entries,visits,returned}
    console.info('TOOL_TRIP '+JSON.stringify(result))
    assert.equal(returned,'1마디 1박')
    assert.equal(visits.length,3)
    if(trial.mode==='change')assert(visits[0].ms>=0&&visits[2].ms>=0&&visits[1].ms===undefined)
    const playing=()=>page.evaluate(()=>window.__tracker.commands.play??0)
    // From here only pointer and keys drive the app; do not set focus.
    await toggle.click()
    assert((await stamp()).open)
    await key('Escape')
    await settle(page)
    const left=await stamp(),prior=await playing()
    await key('Space')
    await settle(page)
    const right=await stamp()
    if(!right.open)await app.locator('[data-el=play][data-mode=playing]').waitFor({timeout:20000})
    const after=await playing()
    const space={id:trial.name,mode:trial.mode,prior,after,left,right}
    console.info('MENU_SPACE '+JSON.stringify(space))
    assert(!left.open&&left.focus)
    if(trial.mode==='change')assert(right.open&&prior===after)
    if(right.open)await key('Escape')
    else{
      await el('stop').click()
      await toggle.click()
      await key('Escape')
    }
    // Keep focus on the chooser through Escape, two clicks and Space.
    const keyboard=await stamp()
    assert(keyboard.focus&&!keyboard.open)
    await toggle.click()
    assert((await stamp()).open)
    await toggle.click()
    const pointer=await stamp(),pre=await playing()
    assert(pointer.focus&&!pointer.open)
    const count=()=>page.evaluate(()=>window.__tracker.messages.place??0)
    const at=await count()
    await key('Space')
    await settle(page)
    const again=await stamp()
    if(!again.open){
      await app.locator('[data-el=play][data-mode=playing]').waitFor({timeout:20000})
      await page.waitForFunction(n=>(window.__tracker.messages.place??0)>n,at,{timeout:9000})
    }
    const back={id:trial.name,mode:trial.mode,keyboard,pointer,again,pre,now:await playing(),at,place:await count(),state:await el('play').getAttribute('data-mode')}
    console.info('CLICK_SPACE '+JSON.stringify(back))
    if(trial.mode==='change')assert(!again.open&&back.now===pre+1&&back.place>at&&back.state==='playing')
    if(again.open)await key('Escape')
    else await el('stop').click()
    result.back=back
    result.space=space
    trial.result=result
    return
  }
  if(trial.viewport.width===390){
    const tab=paper.locator('[data-part=tab][data-note-id].is-picked').first()
    const measure=()=>tab.evaluate(node=>{
      const b=node.getBoundingClientRect(),x=b.x+b.width/2,y=b.y+b.height/2
      const p=node.closest('[data-el=paper]'),v=p.closest('[data-el=document]'),i=v.querySelector('.ms-inspector')
      const available=i.getBoundingClientRect().top
      const row=p.getBoundingClientRect(),pane=v.getBoundingClientRect()
      return {x,y,available,paperTop:row.top,paperEnd:row.bottom,paperScroll:p.scrollTop,scroll:v.scrollTop,paneEnd:pane.bottom,
        hit:node.contains(document.elementFromPoint(x,y)),pressed:document.activeElement===p,note:node.dataset.noteId}
    })
    await tab.tap()
    await settle(page)
    const full=await measure()
    assert(full.hit&&full.pressed&&full.y<full.available)
    // Move the bottom control row 18px above the current string by reducing
    // only the height of the viewport. The paper still includes the fret.
    const height=Math.round(trial.viewport.height-(full.available-full.y)-18)
    assert(height>640&&height<844)
    await capture(page,trial,'tab-large')
    await page.setViewportSize({width:trial.viewport.width,height})
    await settle(page)
    const small=await measure()
    await capture(page,trial,'tab-short')
    console.info('TAB_RESIZE '+JSON.stringify({id:trial.name,full,height,small}))
    assert(full.y<small.paperEnd&&full.y>small.available)
    if(trial.control){
      trial.result={full,height,small,control:true}
      return
    }
    assert(small.hit&&small.note===full.note&&small.pressed&&small.y<small.available&&small.y>=small.paperTop,JSON.stringify({full,small}))
    assert((await geometry()).fits)
    // The user now leaves the picked fret just behind the controls.
    await paper.evaluate((node,top)=>{ node.scrollTop=top },full.paperScroll)
    await settle(page)
    const away=await measure()
    assert(!away.hit&&away.y>away.available&&away.y<away.paperEnd,JSON.stringify(away))
    await page.setViewportSize({width:trial.viewport.width,height:height-8})
    await settle(page)
    const stay=await measure()
    console.info('TAB_USER_SCROLL '+JSON.stringify({id:trial.name,away,stay}))
    assert(stay.pressed&&stay.note===away.note&&!stay.hit&&Math.abs(stay.paperScroll-away.paperScroll)<1)
    await page.setViewportSize(trial.viewport)
    await settle(page)
    assert((await measure()).hit)
    assert.deepEqual([await num('pitch'), await num('velocity')],[60,90])
  }
  await open(name)
  await el('timeUnit').selectOption('tick')
  assert.deepEqual(await current(),[60,0,480,90])
  await el('velocity').fill('75')
  await press(el('cancelProperties'))
  await close()
  assert.deepEqual(await current(),[60,0,480,90])
  assert(await el('save').isDisabled())
  await open(position)
  await el('pitch').fill('62')
  await el('tick').fill('601.5')
  await press(el('apply'))
  await settle(page)
  assert(await el('noteValues').isVisible())
  assert.equal(await num('tick'),601.5)
  assert.equal(trial.calls.filter(c=>c==='save').length,0)
  await el('tick').fill('601')
  await el('duration').fill('239')
  await el('velocity').fill('83')
  const expected=trial.eighth?'1마디 3박 +121틱':'1마디 2박 +121틱'
  assert.equal(await position.textContent(),'1마디 1박')
  assert((await el('notePosition').textContent()).includes(expected))
  await el('tick').focus()
  await capture(page,trial,'editing')
  if(trial.touch)await el('apply').tap()
  else await el('tick').press('Enter')
  await close()
  const second=await visible('edited')
  const note=[62,601,239,83]
  assert.deepEqual(await current(),note)
  assert.equal(await position.textContent(),expected)
  const command=async keys=>{
    if(!await focused(paper))await paper.focus()
    await page.keyboard.press(keys)
    await settle(page)
  }
  await command('Control+z')
  assert.deepEqual(await current(),[60,0,480,90])
  assert.equal(await position.textContent(),'1마디 1박')
  await command('Control+Shift+z')
  assert.deepEqual(await current(),note)
  assert.equal(await position.textContent(),expected)
  await command('v')
  await canvas.waitFor()
  assert(!await info.isVisible())
  assert(await app.locator('.ms-roll-properties').isVisible())
  await canvas.press('v')
  await paper.waitFor()
  await visible('back')
  await info.press('Enter')
  assert(await focused(el('pitch')))
  assert.deepEqual(await current(),note)
  await el('pitch').press('Escape')
  await close()
  // A second way to reach the same fields, after returning from the roll.
  const target=paper.locator('[data-part=staff][data-note-id].is-picked').first()
  const menu=app.locator('.ms-context-menu')
  const item=menu.getByRole('menuitem',{name:'음표 속성'})
  await target.evaluate(n=>n.scrollIntoView({block:'center',inline:'nearest'}))
  await settle(page)
  const context=async()=>{
    await target.click({button:'right'})
    await menu.waitFor()
    assert(await item.isEnabled())
    const box=await menu.boundingBox()
    assert(box.x>=0&&box.y>=0&&box.x+box.width<=trial.viewport.width+1&&box.y+box.height<=trial.viewport.height+1,JSON.stringify(box))
    return box
  }
  const menuAt=await context()
  await page.keyboard.press('Escape')
  await menu.waitFor({state:'hidden'})
  assert(await focused(paper))
  assert.deepEqual(await current(),note)
  await context()
  await item.scrollIntoViewIfNeeded()
  await capture(page,trial,'context')
  await item.click()
  await menu.waitFor({state:'hidden'})
  await el('noteValues').waitFor()
  assert(await focused(el('pitch')))
  assert.deepEqual(await current(),note)
  await el('velocity').fill('39')
  await el('velocity').press('Escape')
  await close()
  assert.deepEqual(await current(),note)
  const repeats=[]
  if(trial.viewport.width===1440){
    const heads=paper.locator('[data-part=staff][data-note-id]')
    for(let i=0;i<12;i++){
      const index=(i+1)%2, n=heads.nth(index)
      const gest=await observeGesture(app)
      await n.click()
      await settle(page)
      const click=await gest()
      const values=await current()
      assert.deepEqual(values,index?[60,1920,480,90]:note)
      assert(await focused(paper))
      assert((await geometry()).fits)
      repeats.push({values,click})
    }
    // Pick the later note first to distinguish the anchor from the last tick.
    await heads.nth(1).click()
    await heads.first().click({modifiers:['Shift']})
    assert.equal(await position.textContent(),'기준 '+expected)
    await info.click()
    assert.equal(await num('tick'),601)
    assert.equal(await el('velocity').inputValue(),'')
    assert.equal(await el('duration').inputValue(),'')
    await el('tick').fill('721')
    await el('tick').press('Enter')
    await close()
    assert.equal(await position.textContent(),'기준 1마디 2박 +241틱')
    await command('Control+z')
    await heads.first().click()
    assert.deepEqual(await current(),note)
  }
  console.info('MUSIC_CONTEXT_PROOF '+JSON.stringify({id:trial.name,menuAt,values:await current(),repeats}))
  await el('save').click()
  await page.waitForFunction(()=>document.querySelector('.music-studio [data-el=saved]')?.textContent==='저장됨')
  await settle(page)
  const inScore=await info.isVisible()
  if(trial.touch && inScore){
    await info.evaluate(b=>b.scrollIntoView({block:'nearest'}))
    await settle(page)
    const notice=await info.evaluate(b=>{
      const n=b.closest('.music-studio').querySelector('.ms-notice > div')
      const r=b.getBoundingClientRect(),a=n.getBoundingClientRect()
      return {message:n.textContent.slice(0,75),top:r.top,bottom:r.bottom,end:a.bottom,notice:a.height,overlap:a.top<r.bottom&&a.bottom>r.top}
    })
    console.info('NOTICE_VIEW '+JSON.stringify({id:trial.name,notice}))
    await capture(page,trial,'saved')
    if(notice.message.length>4&&notice.notice)assert(!notice.overlap,JSON.stringify(notice))
  }
  const exported=readNotes(await download(page,el,'export'))[0]
  assert.deepEqual([exported.pitch,exported.start,exported.duration,exported.velocity],note)
  assert((await download(page,el,'original')).equals(trial.bytes))
  trial.result={first,second,picked,editor:note,exported,saves:trial.calls.filter(v=>v==='save').length,meter:trial.eighth?'6/8':'4/4'}
}
return {example:midiExample,trialPage}
})(),
timingDevice:(()=>{
function midiExample(eighth=false) {
  const tracks = Array.from({ length: 12 }, (_, channel) => {
    const initial = channel === 9 ? 38 : 60 + channel
    const title = channel === 0 || channel === 11 ? 'Keys' : channel === 9 ? 'Drums' : 'Part ' + (channel + 1)
    const events = [{ kind:'meta', tick:0, type:3, data:[...new TextEncoder().encode(title)] }]
    if(eighth&&channel===0)events.push({kind:'meta',tick:0,type:0x58,data:[6,3,24,8]})
    for(let bar=0; bar<64; bar++){
      const tick=bar*1920, pitch=channel===11 ? (bar===0?36:84) : initial
      events.push({kind:'channel',tick,bytes:[0x90+channel,pitch,90]},
        {kind:'channel',tick:tick+480,bytes:[0x80+channel,pitch,0]})
    }
    events.push({ kind:'meta', tick:1920*64, type:0x2f, data:[] })
    return events
  })
  return Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, {ppq:480})))
}


async function trialPage(page,app,trial){
 const {el,canvas}=await renderMidi(page,app,trial)
 const p=await points(canvas)
 await page.mouse.click(p.x,p.y)
 await page.waitForFunction(()=>window.__tracker.messages.place>0&&window.__tracker.messages.ended>0,null,{timeout:10000})
 assert.equal(Number(await el('pitch').inputValue()),60)
 trial.result={note:60}
}
return {example:midiExample,trialPage}
})(),
nav2:(()=>{
function midiExample() {
  const tracks = Array.from({ length: 12 }, (_, channel) => {
    const pitch = channel === 9 ? 38 : 60 + channel
    const title = channel === 0 ? 'Keys' : channel === 9 ? 'Drums' : 'Part ' + (channel + 1)
    const events = [{ kind:'meta', tick:0, type:3, data:[...new TextEncoder().encode(title)] }]
    for(let bar=0; bar<64; bar++){
      const tick=bar*1920
      events.push({kind:'channel',tick,bytes:[0x90+channel,pitch,90]},
        {kind:'channel',tick:tick+480,bytes:[0x80+channel,pitch,0]})
    }
    events.push({ kind:'meta', tick:1920*64, type:0x2f, data:[] })
    return events
  })
  return Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, {ppq:480})))
}



async function staffEdit(page,app,el,trial) {
  await el('scoreView').click()
  await el('profile').selectOption('score')
  const paper=el('paper')
  await paper.press('Home')
  const head=paper.locator('[data-part=staff][data-note-id]').nth(2)
  await head.scrollIntoViewIfNeeded()
  await head.click()
  await settle(page)
  const tick=Number(await el('tick').inputValue())
  const pitch=()=>el('pitch').inputValue().then(Number)
  assert.equal(tick,8)
  assert.equal(await pitch(),60)
  const where=async()=>head.evaluate(node=>{
    const rect=node.getBoundingClientRect()
    for(const y of [0.5,0.33,0.66,0.25,0.75])for(const x of [0.5,0.1,0.9]){
      const point={x:rect.left+x*rect.width,y:rect.top+y*rect.height}
      const hit=document.elementFromPoint(point.x,point.y)
      if(hit?.closest('[data-note-id]')===node)return point
    }
    return {x:rect.left+rect.width/2,y:rect.top+rect.height/2}
  })
  const samples=[]
  for(const discard of [true,false]){
    const {x,y}=await where()
    await page.mouse.move(x,y)
    const observe=await observeGesture(app)
    await page.mouse.down()
    await page.mouse.move(x,y-14,{steps:20})
    await settle(page)
    if(discard)await page.keyboard.press('Escape')
    await page.mouse.up()
    await settle(page)
    samples.push(await observe())
    if(discard){
      assert.equal(await pitch(),60)
      assert(await el('undo').isDisabled())
    }
  }
  const moved=await pitch()
  assert(moved>60,'The staff note should rise on drop')
  assert.equal(Number(await el('tick').inputValue()),tick)
  if(trial.n<2)await capture(page,trial,'staff')
  await el('rollView').click()
  await settle(page)
  return {tick,moved,samples}
}

async function trialPage(page,app,trial){
  const {el,canvas}=await renderMidi(page,app,trial)
  const change=trial.mode==='change'
  const dimensions=async()=>app.evaluate(node=>{
    const el=id=>node.querySelector('[data-el='+id+']')
    const rect=id=>el(id).getBoundingClientRect()
    const doc=rect('document'),roll=rect('roll'),tracks=rect('tracks')
    const keys=el('roll').querySelector('.ms-key-zoom')
    const properties=['pitch','tick','duration','velocity','apply'].map(id=>{
      const box=rect(id)
      return {id,bottom:box.bottom,valid:document.elementFromPoint(box.left+box.width/2,box.bottom-1)===el(id)}
    })
    return {bottom:doc.bottom,height:roll.height,tracks:tracks.height,
      keyHeight:(roll.height-58-parseFloat(getComputedStyle(el('roll')).getPropertyValue('--ms-ruler')))/(keys?.getAttribute('aria-pressed')==='true'?13:25),properties,
      fit:properties.every(field=>field.bottom<=doc.bottom+1 && field.valid)}
  })
  const flag=async name=>el(name).inputValue().then(Number)
  const start=await dimensions()
  if(trial.n<2)await capture(page,trial,'layout')
  if(trial.touch){
    await el('roll').locator('.ms-key-zoom').tap()
    await canvas.scrollIntoViewIfNeeded()
    await settle(page)
    const large=await dimensions()
    const p=await points(canvas)
    assert(large.keyHeight>start.keyHeight)
    const x=p.x, y=p.top+p.ruler+large.keyHeight*6.5
    await page.touchscreen.tap(x,y)
    await settle(page)
    assert.equal(await flag('pitch'),60)
    assert(await el('delete').isEnabled())
    await capture(page,trial,'keys')
    let moved
    if(page.context().browser().browserType().name()==='chromium'){
      const session=await page.context().newCDPSession(page)
      try{
        const touch=(type,points)=>session.send('Input.dispatchTouchEvent',{type,touchPoints:points})
        await touch('touchStart',[{x,y}])
        for(let i=1;i<=10;i++)await touch('touchMove',[{x:x+i*p.beat/10,y:y-i*2*large.keyHeight/10}])
        await touch('touchEnd',[])
        await settle(page)
        moved=[await flag('pitch'),await flag('tick')]
        assert.deepEqual(moved,[62,1])
        await capture(page,trial,'touch-drop')
      }finally{await session.detach()}
    }
    trial.result={start,large,moved}
    return
  }
  const tracks=el('tracks').locator('.ms-track-row')
  const key=async name=>page.keyboard.press(name)
  const trackSamples=[]
  for(const [n,t] of [[11,'Part 12'],[9,'Drums'],[0,'Keys']]){
    const row=tracks.nth(n)
    await row.scrollIntoViewIfNeeded()
    const observe=await observeGesture(app)
    await row.getByRole('button',{name:t,exact:true}).click()
    await settle(page)
    trackSamples.push(await observe())
    assert.equal(await el('trackName').textContent(),t)
    if(n===11){
      const solo=row.getByRole('button',{name:t+' 솔로',exact:true})
      await solo.click()
      assert.equal(await solo.getAttribute('aria-pressed'),'true')
      await solo.click()
      assert.equal(await solo.getAttribute('aria-pressed'),'false')
    }
  }
  assert(await el('save').isDisabled())
  const staff=await staffEdit(page,app,el,trial)
  const focused=await canvas.evaluate(node=>node===document.activeElement)
  const p=await points(canvas)
  if(trial.n<2)await capture(page,trial,'return')
  await page.mouse.click(p.x,p.y-(staff.moved-60)*p.row)
  const returned={tick:await flag('tick'),pitch:await flag('pitch'),focused}
  if(change){
    assert(focused)
    assert.equal(returned.tick,staff.tick)
    assert.equal(returned.pitch,staff.moved)
    await el('roll').locator('.ms-key-zoom').click()
    await settle(page)
    returned.large=await dimensions()
    assert(returned.large.keyHeight>start.keyHeight)
    assert(start.fit && returned.large.fit,JSON.stringify({start,large:returned.large}))
    if(trial.n<2)await capture(page,trial,'large')
    await key('z')
    await settle(page)
    assert.equal(await el('roll').locator('.ms-key-zoom').getAttribute('aria-pressed'),'false')
    await key('Shift+ArrowUp')
    await key('Shift+ArrowRight')
    assert.equal(await flag('pitch'),staff.moved+12)
    assert.equal(await flag('duration'),1.25)
    await key('Shift+ArrowDown')
    await el('velocity').fill('73')
    await el('zoom').selectOption('8')
    assert.equal(await flag('velocity'),73)
    await el('apply').click()
    await canvas.focus()
    await key('PageDown')
    await key('f')
    await key('=')
    assert.equal(await flag('zoom'),4)
    await canvas.scrollIntoViewIfNeeded()
    const q=await points(canvas)
    await page.mouse.move(q.x,q.y)
    const wheel=async (mod,dy)=>{
      await page.keyboard.down(mod)
      await page.mouse.wheel(0,dy)
      await page.keyboard.up(mod)
      await settle(page)
    }
    await wheel('Alt',120)
    await page.waitForFunction(()=>document.querySelector('.music-studio [data-el=zoom]').value==='8')
    await wheel('Shift',100)
    await key('f')
    const onScreen = await canvas.evaluate(node=>{
      const context=node.getContext('2d')
      const box=node.getBoundingClientRect()
      const draw=context.strokeRect
      let hit
      context.strokeRect=function(x,y,w,h){
        hit ??= { x:box.left+x+w/3, y:box.top+y+h/2 }
        return draw.call(this,x,y,w,h)
      }
      try{node.closest('.music-studio').querySelector('[data-el=zoom]').dispatchEvent(new Event('change'))}
      finally{delete context.strokeRect}
      return hit
    })
    assert(onScreen,'The edited note needs to be painted after navigating')
    await page.mouse.click(onScreen.x,onScreen.y)
    assert.equal(await flag('pitch'),staff.moved)
    assert.equal(await flag('tick'),8)
    await key('ArrowRight')
    const after=await download(page,el,'export')
    assert.deepEqual(readNotes(after).filter(n=>n.start>=3840&&n.start<5760).map(n=>[n.start,n.pitch,n.duration,n.velocity]),
      [[3960,staff.moved,600,73]])
    await canvas.focus()
    await key('Control+z')
    assert.equal(await flag('tick'),8)
    await key('Control+Shift+z')
    assert.equal(await flag('tick'),8.25)
    if(trial.n<2)await capture(page,trial,'navigated')
  }
  trial.result={start,staff,trackSamples,returned,p}
}

return {example:midiExample,trialPage}
})(),
inspect3:(()=>{
function midiExample() {
  const tracks = Array.from({ length: 12 }, (_, channel) => {
    const pitch = channel === 9 ? 38 : 60 + channel
    const title = channel === 0 ? 'Keys' : channel === 9 ? 'Drums' : 'Part ' + (channel + 1)
    const events = [{ kind:'meta', tick:0, type:3, data:[...new TextEncoder().encode(title)] }]
    for(let bar=0; bar<64; bar++){
      const tick=bar*1920
      events.push({kind:'channel',tick,bytes:[0x90+channel,pitch,90]},
        {kind:'channel',tick:tick+480,bytes:[0x80+channel,pitch,0]})
    }
    events.push({ kind:'meta', tick:1920*64, type:0x2f, data:[] })
    return events
  })
  return Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, {ppq:480})))
}


async function visibleReadout(app){
  return app.locator('.ms-roll-readout').evaluate(bar=>{
    const bbox=bar.getBoundingClientRect()
    const doc=bar.closest('[data-el=document]').getBoundingClientRect()
    const sample=(x,y)=>{const hit=document.elementFromPoint(x,y);return {bar:bar.contains(hit),where:hit?.className||hit?.nodeName}}
    const cells=[...bar.querySelectorAll('button,span')].filter(span=>span.offsetWidth>0&&span.textContent)
    const seen=cells.map(span=>{
      const text=document.createRange()
      text.selectNodeContents(span)
      const r=text.getBoundingClientRect()
      return {text:span.textContent,cut:span.scrollWidth>span.clientWidth+1,hit:sample((r.left+r.right)/2,(r.top+r.bottom)/2)}
    })
    const edges=[bbox.left+3,bbox.right-3].flatMap(x=>[bbox.top+2,bbox.bottom-2].map(y=>sample(x,y)))
    const roll=bar.previousElementSibling.getBoundingClientRect()
    const fits=bbox.bottom<=doc.bottom+1&&bbox.top>=doc.top-1&&bbox.left>=doc.left-1&&bbox.right<=doc.right+1
    const hits=seen.length>=5&&seen.every(c=>c.hit.bar&&!c.cut)
    return {hits,fits,top:roll.top,left:roll.left,bottom:bbox.bottom,height:roll.height,seen,edges}
  })
}

async function trialPage(page,app,trial){
  const {el,canvas}=await renderMidi(page,app,trial)
  const flag=async name=>el(name).inputValue().then(Number)
  const key=value=>page.keyboard.press(value)
  const properties=app.locator('.ms-roll-properties')
  const focus=locator=>locator.evaluate(node=>node===document.activeElement)
  const inspect=async()=>[await flag('pitch'),await flag('tick'),await flag('duration'),await flag('velocity')]
  const saves=()=>trial.calls.filter(call=>call==='save').length
  const saved=async()=>page.waitForFunction(()=>{
    const studio=document.querySelector('.music-studio')
    return studio.querySelector('[data-el=saved]')?.textContent==='저장됨'&&!studio.querySelector('[data-el=editor]').inert
  })
  const onScreen=locator=>locator.evaluate(node=>{
    const r=node.getBoundingClientRect()
    return node.contains(document.elementFromPoint((r.left+r.right)/2,(r.top+r.bottom)/2))
  })
  assert(await properties.isHidden())
  if(trial.touch){
    await el('roll').locator('.ms-key-zoom').tap()
    await settle(page)
    const p=await points(canvas)
    const ph=(p.height-58-p.ruler)/13
    await page.touchscreen.tap(p.x,p.top+p.ruler+ph*6.5)
    await settle(page)
    const original=await inspect()
    assert.deepEqual(original,[60,0,1,90])
    const shown=await visibleReadout(app)
    console.info('PHONE_INSPECT',JSON.stringify(shown))
    await capture(page,trial,'properties')
    assert(shown.fits&&shown.hits)
    const opening = async () => {
      await properties.tap()
      await settle(page)
      const pitch=await onScreen(el('pitch')),unit=await onScreen(el('timeUnit'))
      const scroll=await el('properties').evaluate(r=>r.scrollLeft)
      const hit=await focus(el('pitch'))
      console.info('ROLL_REOPEN '+JSON.stringify({pitch,unit,scroll,hit}))
      assert(pitch&&unit&&hit)
      return {pitch,unit,scroll,hit}
    }
    const firstField=await opening()
    await capture(page,trial,'inspector')
    await el('pitch').fill('61')
    await el('cancelProperties').tap()
    await settle(page)
    assert(await focus(canvas))
    assert(await onScreen(canvas))
    assert(await el('save').isDisabled())
    assert.deepEqual(await inspect(),original)
    const cancelled=await opening()
    await el('pitch').fill('62')
    if(trial.viewport.width===320)await el('apply').tap()
    else await key('Enter')
    assert(await focus(canvas))
    await settle(page)
    assert.deepEqual(await inspect(),[62,0,1,90])
    await capture(page,trial,'returned')
    const back=await visibleReadout(app)
    assert(back.fits&&back.hits)
    assert(await onScreen(canvas))
    const applied=await opening()
    await el('velocity').fill('84')
    await el('save').tap()
    await saved()
    const out=readNotes(await download(page,el,'export'))
    assert.deepEqual([out[0].pitch,out[0].velocity],[62,84])
    trial.result={shown,back,first:out[0].pitch,velocity:out[0].velocity,saves:saves(),firstField,cancelled,applied}
    return
  }
  const p=await points(canvas)
  await page.mouse.click(p.x,p.y)
  await settle(page)
  assert(await onScreen(properties))
  if(trial.n===0)await capture(page,trial,'properties')
  await properties.click()
  assert(await focus(el('pitch')))
  await el('pitch').fill('129')
  await key('Enter')
  assert(await focus(el('pitch')))
  assert(await el('undo').isDisabled())
  await el('pitch').fill('60')
  await el('tick').fill('4')
  await key('Control+s')
  await settle(page)
  assert.equal(saves(),0)
  assert.match(await el('message').textContent(),/겹/)
  assert(await focus(el('tick')))
  await key('Escape')
  assert(await focus(canvas))
  assert.deepEqual(await inspect(),[60,0,1,90])
  assert(await el('save').isDisabled())
  await key('i')
  assert(await focus(el('pitch')))
  assert.equal(await page.locator('[aria-modal=true][role=dialog]').count(),0)
  await el('pitch').fill('63')
  await key('Tab')
  assert(await focus(el('tick')))
  await el('tick').fill('1.25')
  await key('Tab')
  assert(await focus(el('duration')))
  await el('duration').fill('1.5')
  await key('Tab')
  assert(await focus(el('velocity')))
  await el('velocity').fill('75')
  await key('Enter')
  assert(await focus(canvas))
  const roll=await inspect()
  let restored
  if(trial.n===1){
    await key('i')
    await el('velocity').fill('77')
    await el('up').click()
    await el('down').click()
    assert.equal(await flag('velocity'),77)
    await el('libraryMenu').locator('summary').click()
    const id=await el('library').inputValue()
    assert(id.length>0)
    await el('title').fill('Switching')
    await el('create').click()
    await page.waitForFunction(()=>document.querySelector('.music-studio [data-el=name]').textContent==='Switching')
    await page.waitForFunction(id=>Array.from(document.querySelector('.music-studio [data-el=library]').options).some(opt=>opt.value===id),id)
    assert(await el('save').isDisabled())
    await el('libraryMenu').locator('summary').click()
    await el('library').selectOption(id)
    await page.waitForFunction(()=>document.querySelector('.music-studio [data-el=name]').textContent==='Workroom')
    await settle(page)
    restored=await inspect()
    assert.deepEqual(restored,[63,1.25,1.5,77])
    assert(await el('cancelProperties').isDisabled())
    assert(await el('undo').isEnabled())
    assert.equal(saves(),0)
    await el('undo').click()
    assert.deepEqual(await inspect(),roll)
    await canvas.focus()
  }
  assert.deepEqual(roll,[63,1.25,1.5,75])
  await key('Control+z')
  assert.deepEqual(await inspect(),[60,0,1,90])
  await key('Control+Shift+z')
  assert.deepEqual(await inspect(),roll)
  await el('scoreView').click()
  await el('profile').selectOption('score')
  await settle(page)
  const sheet=el('paper')
  const button=el('scoreTools').locator('[data-tool=properties]')
  assert(await button.isEnabled())
  if(trial.n===0)await capture(page,trial,'staff')
  await button.click()
  assert(await focus(el('pitch')))
  await el('pitch').fill('65')
  await key('Enter')
  assert(await focus(sheet))
  assert.equal(await flag('pitch'),65)
  await key('i')
  assert(await focus(el('pitch')))
  await el('velocity').fill('0')
  await key('Meta+s')
  await settle(page)
  assert.equal(saves(),0)
  assert(await focus(el('velocity')))
  await el('velocity').fill('83')
  await key(trial.n?'Control+s':'Meta+s')
  await saved()
  assert.equal(saves(),1)
  const kept=await inspect()
  console.info('AFTER_SAVING',JSON.stringify(kept),await focus(el('velocity')))
  assert.deepEqual(kept,[65,1.25,1.5,83])
  assert(await focus(el('velocity')))
  await el('undo').click()
  assert.equal(await flag('velocity'),75)
  await el('redo').click()
  assert.equal(await flag('velocity'),83)
  await el('fileMenu').locator('summary').click()
  const rq=page.waitForResponse(r=>r.url().endsWith('/command')&&r.request().postDataJSON().op==='open')
  await el('reload').click()
  await (await rq).finished()
  await saved()
  const out=readNotes(await download(page,el,'export'))
  const first=out[0]
  assert.deepEqual([first.start,first.pitch,first.duration,first.velocity],[600,65,720,83])
  assert.equal(out.length,64)
  assert((await download(page,el,'original')).equals(trial.bytes))
  await el('rollView').click()
  await canvas.focus()
  await key('Control+a')
  await key('Escape')
  await el('zoom').selectOption('4')
  await el('stop').click()
  await settle(page)
  // Moving the lane selection across a page boundary clears the old properties.
  await canvas.press('Control+a')
  await key('i')
  await el('velocity').fill('54')
  const lane=el('tracks').locator('canvas[data-range]').first()
  await lane.press('ArrowRight')
  if(await el('apply').isEnabled())await lane.press('ArrowLeft')
  assert(await el('apply').isDisabled())
  assert(await el('cancelProperties').isDisabled())
  assert(await el('save').isDisabled())
  trial.result={roll,kept,restored,first:[first.start,first.pitch,first.duration,first.velocity],saves:saves(),count:out.length}
}

return {example:midiExample,trialPage}
})(),
ruler:(()=>{
function midiExample() {
  const tracks = Array.from({ length: 12 }, (_, channel) => {
    const pitch = channel === 9 ? 38 : 60 + channel
    const title = channel === 0 ? 'Keys' : channel === 9 ? 'Drums' : 'Part ' + (channel + 1)
    const events = [{ kind:'meta', tick:0, type:3, data:[...new TextEncoder().encode(title)] }]
    for(let bar=0; bar<64; bar++){
      const tick=bar*1920
      events.push({kind:'channel',tick,bytes:[0x90+channel,pitch,90]},
        {kind:'channel',tick:tick+480,bytes:[0x80+channel,pitch,0]})
    }
    events.push({ kind:'meta', tick:1920*64, type:0x2f, data:[] })
    return events
  })
  return Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, {ppq:480})))
}



async function trialPage(page,app,trial) {
 const {el,canvas}=await renderMidi(page,app,trial)
 const p=await points(canvas)
 const x=t=>p.x-p.beat/3+p.beat*t
 const y=p.top+12
 const bounds=async()=>[Number(await el('loopA').inputValue()),Number(await el('loopB').inputValue())]
 const active=async()=>await el('loop').getAttribute('aria-pressed')==='true'
 const hop=async (from,to,cancel=false)=>{
   await page.mouse.move(x(from),y)
   const observe=await observeGesture(app)
   await page.mouse.down()
   await page.mouse.move(x(to),y,{steps:24})
   await settle(page)
   const before=await bounds()
   const preview=await readout(app)
   if(cancel)await page.keyboard.press('Escape')
   await page.mouse.up()
   await settle(page)
   return {before,preview,sample:await observe()}
 }
 const cancelled=await hop(.25,2.25,true)
 assert.equal(await active(),false)
 assert.deepEqual(await bounds(),[0,4])
 const loop=await hop(1.75,.25)
 assert.deepEqual(loop.before,[0,4])
 assert.equal(await active(),true)
 assert.deepEqual(await bounds(),[.25,1.75])
 assert.equal(Number(await el('seek').inputValue()),120)
 const band=app.locator('.ms-roll-loop')
 const rect=await band.boundingBox()
 assert(rect&&Math.abs(rect.x-x(.25))<1.5&&Math.abs(rect.width-1.5*p.beat)<1.5)
 const positions=await readout(app)
 assert.deepEqual(positions.text.slice(0,3),['반복 구간','A 1마디 1박 +120틱','B 1마디 2박 +360틱'])
 assert.deepEqual(positions.cuts,[])
 assert.equal(Number(await el('tick').inputValue()),.25)
 if(trial.n===0)await capture(page,trial,'ab')
 await page.keyboard.press('Space')
 const play=el('play')
 await app.locator('[data-el=play][data-mode=playing]').waitFor({timeout:20000})
 const lap=await el('seek').evaluate(async seek=>{
   const ticks=[]
   const began=performance.now()
   let last=-1,wraps=0
   while(performance.now()-began<4500 && wraps<2) {
     await new Promise(requestAnimationFrame)
     const now=Number(seek.value)
     if(now!==last){
       if(last-now>200)wraps++
       ticks.push(now)
       last=now
     }
   }
   return {first:ticks[0],lo:Math.min(...ticks),hi:Math.max(...ticks),frames:ticks.length,wraps,ms:performance.now()-began}
 })
 console.info('LOOP_PLAYED',JSON.stringify(lap))
 assert.equal(lap.wraps,2)
 assert(lap.lo>=120&&lap.hi<=840)
 const update=await hop(.5,2)
 assert.deepEqual(await bounds(),[.5,2])
 assert.equal(await play.getAttribute('data-mode'),'playing')
 await page.keyboard.press('Space')
 await el('loopMenu').locator('summary').click()
 await el('loopB').fill('.25')
 await el('loopB').blur()
 if(await el('loopMenu').evaluate(n=>n.open))await el('loopMenu').locator('summary').click()
 assert.deepEqual(await bounds(),[.5,2])
 assert(await active())
 await canvas.focus()
 await page.keyboard.press('l')
 assert.equal(await active(),false)
 assert.equal(await band.isVisible(),false)
 await el('stop').click()
 await el('next').click()
 const q=await points(canvas)
 await page.mouse.click(q.x,q.y)
 assert.equal(Number(await el('tick').inputValue()),4)
 await page.keyboard.press('Shift+l')
 await app.locator('[data-el=play][data-mode=playing]').waitFor({timeout:20000})
 assert.deepEqual(await bounds(),[4,8])
 if(trial.n===0)await capture(page,trial,'selected')
 await el('stop').click()
 await el('scoreView').click()
 assert(await active())
 assert(await el('paper').evaluate(node=>node===document.activeElement))
 // Score L is the tie command. Shift+L toggles the same selected bar.
 await page.keyboard.press('Shift+l')
 assert.equal(await active(),false)
 assert(await el('save').isDisabled())
 assert(await el('undo').isDisabled())
 console.info('RULER_SCORE '+JSON.stringify({id:trial.name,from:[4,8],active:await active(),saved:await el('save').isDisabled(),clean:await el('undo').isDisabled()}))
 trial.result={p,lap,positions,preview:loop.preview,samples:[cancelled.sample,loop.sample,update.sample],rect}
}

return {example:midiExample,trialPage}
})(),
storm:(()=>{
function midiExample(single=false,multi=false) {
  const count=single?24576:2048
  const tracks = Array.from({ length: single?1:12 }, (_, channel) => {
    const pitch = channel === 9 ? 38 : 60 + channel
    const title = channel === 0 ? 'Keys' : channel === 9 ? 'Drums' : 'Part ' + (channel + 1)
    const events = [{ kind:'meta', tick:0, type:3, data:[...new TextEncoder().encode(title)] }]
    for(let event=0; event<count; event++){
      const tick=event*240
      const key=multi&&event>1?pitch-event%7:pitch
      events.push({kind:'channel',tick,bytes:[0x90+channel,key,90]},
        {kind:'channel',tick:tick+120,bytes:[0x80+channel,key,0]})
    }
    events.push({ kind:'meta', tick:count*240, type:0x2f, data:[] })
    return events
  })
  return Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, {ppq:480})))
}


async function trialPage(page,app,trial) {
 const capability=await page.evaluate(scenario=>{
   const support=typeof window.requestIdleCallback==='function'&&typeof window.cancelIdleCallback==='function'
   if(!scenario)return support
   const waiting=new Map(),tasks={waiting,attempts:0,cancelled:0,executed:[],rescheduled:0}
   window.__idleControl=tasks
   function install(key,value){
     Object.defineProperty(window,key,{configurable:true,writable:true,value})
   }
   install('requestIdleCallback',scenario==='absent'?undefined:fn=>{
     const ticket=tasks.attempts++
     waiting.set(ticket,fn)
     return ticket
   })
   install('cancelIdleCallback',scenario==='absent'?undefined:n=>{
      if(waiting.delete(n))tasks.cancelled++
   })
   return support
 },trial.idle)
 const start=Date.now()
 const {el,canvas}=await renderMidi(page,app,trial)
 const openMs=Date.now()-start
 let queue
 if(trial.idle){
   if(trial.idle==='switch'){
     const menu=el('trackChoice')
     const ids=await menu.locator('option').evaluateAll(list=>list.slice(0,2).map(n=>n.value))
     assert.equal(ids.length,2)
     for(const value of [ids[1],ids[0]]){
       await menu.evaluate((m,id)=>{m.value=id;m.dispatchEvent(new Event('change',{bubbles:true}))},value)
       await settle(page)
       assert.equal(await menu.inputValue(),value)
     }
   }
   queue=await page.evaluate(mode=>{
     const state=window.__idleControl,waiting=state.waiting
     const initial=waiting.size
     if(mode!=='absent'&&mode!=='switch'){
       for(const [id,fn] of [...waiting]){
         if(!waiting.delete(id))continue
         let budget=0
         fn({didTimeout:false,timeRemaining:()=>++budget===1||mode==='complete'?5:0})
         state.executed.push(budget)
       }
     }
     return {mode,initial,api:typeof window.requestIdleCallback,submitted:state.attempts,ran:state.executed,cancelled:state.cancelled,pending:waiting.size}
   },trial.idle)
   console.info('IDLE_QUEUE '+JSON.stringify({name:trial.name,...queue}))
   if(trial.idle==='absent')assert(queue.api==='undefined'&&!queue.initial)
   if(trial.idle==='partial')assert(queue.ran.some(v=>v>=2)&&queue.pending>0)
   if(trial.idle==='complete')assert(queue.ran.some(v=>v>=2))
   if(trial.idle==='switch')assert(queue.cancelled>=2&&queue.pending>0)
 }
 const p=await points(canvas)
 await canvas.evaluate(c=>{
   const state=window.__activity={down:[],up:[]}
   const log=window.__release={entries:[],times:[],downs:[],presses:[]}
   c.addEventListener('pointerdown',e=>log.presses.push(e.timeStamp),true)
   c.addEventListener('pointerup',e=>{
      const t=e.timeStamp,r={stamp:t,arrived:performance.now(),...window.__phase}
      log.times.push(r)
      requestAnimationFrame(()=>{r.next=performance.now();setTimeout(()=>{r.task=performance.now()},0)})
   },true)
   if(globalThis.PerformanceObserver?.supportedEntryTypes.includes('event')){
     window.__eventsAll=new PerformanceObserver(list=>{
       for(const item of list.getEntries()){
         if(!item.target?.closest?.('.ms-roll'))continue
         if(item.name==='pointerup')log.entries.push({duration:item.duration,stamp:item.startTime,process:item.processingStart,done:item.processingEnd})
         if(item.name==='pointerdown')log.downs.push({duration:item.duration,stamp:item.startTime,process:item.processingStart,done:item.processingEnd})
       }
     })
     window.__eventsAll.observe({type:'event',durationThreshold:16})
   }
   let current
   const raw=c.getBoundingClientRect
   c.getBoundingClientRect=function(){
     if(current)current.reads++
     return raw.apply(this,arguments)
   }
   for(const t of ['down','up']){
     addEventListener('pointer'+t,e=>{
       if(e.target===c)current={reads:0}
     },true)
     addEventListener('pointer'+t,()=>{
       if(current)state[t].push(current.reads)
       current=undefined
     })
   }
 })
 const note=async key=>Number(await el(key).inputValue())
 const x=p.x-p.beat/3+p.beat*0.10
 const samples=[]
 const idle=()=>page.evaluate(()=>new Promise(resolve=>{
   const gaps=[]
   let prev
   function mark(now){
     if(prev!==undefined)gaps.push(now-prev)
     prev=now
     if(gaps.length===24)resolve(gaps)
     else requestAnimationFrame(mark)
   }
   requestAnimationFrame(mark)
 }))
 let resting
 for(let i=0;i<12;i++){
   if(i===6)resting=await idle()
   const direction=i%2===0?1:-1
   const a=direction===1?{x,y:p.y}:{x:x+p.beat/4,y:p.y-3*p.row}
   await page.mouse.move(a.x,a.y)
   const stop=await observeGesture(app)
   await page.mouse.down()
   if(i<6)await page.mouse.move(a.x+direction*p.beat/4,a.y-direction*p.row*3,{steps:12})
   else for(let j=1;j<=12;j++){
     await page.evaluate(()=>new Promise(requestAnimationFrame))
     await page.mouse.move(a.x+direction*p.beat/4*j/12,a.y-direction*p.row*3*j/12)
   }
   await settle(page)
   const offset=[0,8,4,12,4,0,12,8,8,4,0,12][(i+trial.nudge)%12]
   await page.evaluate(ms=>new Promise(resolve=>requestAnimationFrame(()=>{
     window.__phase={target:ms,scheduled:performance.now()}
     if(ms===0)resolve()
     else setTimeout(resolve,ms)
   })),offset)
   await page.mouse.up()
   await settle(page)
   samples.push(await stop())
   assert.equal(await note('pitch'),direction===1?63:60)
   assert.equal(await note('tick'),direction===1?0.25:0)
 }
 const after=await idle()
 assert.equal(samples.length,12)
 const releases=await page.evaluate(()=>{window.__eventsAll?.disconnect();return window.__release})
 console.info((trial.idle?'IDLE_DRAG ':'DROP_WINDOW ')+JSON.stringify({name:trial.name,...releases}))
 assert.equal(releases.presses.length,12)
 assert.equal(releases.times.length,12)
 for(const s of samples){
    assert.equal(s.dispatch.pointerdown.length,1)
    assert.equal(s.dispatch.pointerup.length,1)
    assert(s.dispatch.pointermove.length>0&&s.gaps.length>0)
 }
 const edits=await canvas.evaluate(async c=>{
  const stats={pitch:[],nudge:[],velocity:[]}
  const app=c.closest('.music-studio')
  const field=k=>app.querySelector('[data-el='+k+']')
  for(let i=0;i<10;i++){
   for(const prop of Object.keys(stats)){
     await new Promise(requestAnimationFrame)
     const odd=i%2
     if(prop==='velocity')field('velocity').value=odd?'90':'85'
     const key=prop==='pitch' ? odd?'ArrowDown':'ArrowUp':odd?'ArrowLeft':'ArrowRight'
     const began=performance.now()
     if(prop==='velocity')field('apply').click()
     else c.dispatchEvent(new KeyboardEvent('keydown',{bubbles:true,cancelable:true,key}))
     stats[prop].push(performance.now()-began)
     if(prop==='pitch'&&Number(field('pitch').value)!==(odd?60:61))throw Error('pitch edit did not land')
     if(prop==='nudge'&&Number(field('tick').value)!==(odd?0:0.25))throw Error('nudge did not land')
   }
  }
  return stats
 })
 if(await el('tracks').isHidden())await el('toggleTracks').click()
 await el('tracks').locator('.ms-track-lane canvas').first().waitFor()
 await settle(page)
 const paint=await canvas.evaluate(c=>{
   const root=c.closest('.music-studio'),field=k=>root.querySelector('[data-el='+k+']')
   const lane=field('tracks').querySelector('.ms-track-lane canvas')
   const ctx=lane.getContext('2d'),w=lane.width,h=lane.height
   let clears=0
   const draw=ctx.clearRect
   ctx.clearRect=function(){clears++;return draw.apply(this,arguments)}
   const rows=()=>{
     const data=ctx.getImageData(0,0,w,h).data
     const strong=[]
     for(let y=Math.round(devicePixelRatio*6);y<h;y++){
       let n=0
       for(let x=0;x<w;x++)if(data[(w*y+x)*4+3]>=135)n++
       if(n>w/2)strong.push(y)
     }
     return strong
   }
   const step=(k,action)=>{
     const before=clears
     action()
     return {value:field(k).valueAsNumber,clears:clears-before,ink:rows()}
   }
   try{
     const original=rows()
     const velocity=step('velocity',()=>{field('velocity').value='54';field('apply').click()})
     const previous=step('velocity',()=>field('undo').click())
     const raised=step('pitch',()=>c.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowUp',bubbles:true,cancelable:true})))
     const undo=step('pitch',()=>field('undo').click())
     return {w,h,original,velocity,previous,raised,undo}
   }finally{delete ctx.clearRect}
 })
 console.info((trial.idle?'IDLE_PIXELS ':'LANE_SAMPLE ')+JSON.stringify({name:trial.name,mode:trial.mode,single:trial.single,...paint}))
 assert.deepEqual([paint.velocity.value,paint.previous.value,paint.raised.value,paint.undo.value],[54,90,61,60])
 assert(paint.original.length>0&&paint.raised.ink.length>0&&paint.raised.ink[0]>paint.original[0])
 for(const item of [paint.velocity,paint.previous,paint.undo])assert.deepEqual(item.ink,paint.original)
 assert.equal(paint.velocity.clears+paint.previous.clears,0)
 assert(paint.raised.clears>0&&paint.undo.clears>0)
 const last=await download(page,el,'export')
 const notes=readNotes(last)
 assert.equal(notes.length,trial.single?24576:2048)
 for(let i=0;i<notes.length;i++){
   const n=notes[i]
   assert(n.pitch===(trial.multi&&i>1?60-i%7:60)&&n.start===240*i&&n.duration===120&&n.velocity===90)
 }
 assert.deepEqual(notes.slice(0,2).map(v=>[v.pitch,v.start,v.duration,v.velocity]),[[60,0,120,90],[60,240,120,90]])
 if(trial.n<2)await capture(page,trial,'dense')
 const geometry=await canvas.evaluate(()=>window.__activity)
 assert.equal(geometry.down.length,12)
 assert.equal(geometry.up.length,12)
 if(trial.idle){
   const finish=await page.evaluate(()=>{
     const state=window.__idleControl
     return {cancelled:state.cancelled,pending:state.waiting.size}
   })
   console.info('IDLE_FINAL '+JSON.stringify({name:trial.name,...finish}))
   if(trial.idle==='partial'||trial.idle==='switch')assert(finish.cancelled>queue.cancelled)
   queue.finish=finish
 }
 trial.result={capability,queue,openMs,p,samples,edits,geometry,single:trial.single,pair:trial.pair,resting,after,exported:notes.length}
}

return {example:midiExample,trialPage}
})(),
mix3:(()=>{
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



async function trialPage(page,app,trial){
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
    const device=(window.__deviceCalls||[]).filter(r=>(r.end??Infinity)>=t.started&&r.start<=posted.at).map(r=>({...r,relative:+(r.start-t.started).toFixed(2)}))
    return {device,n:gaps.length,max:Math.max(0,...gaps),pauses:gaps.filter(v=>v>50),elapsed,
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

return {example:midiExample,trialPage}
})(),
seq2:(()=>{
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



async function trialPage(page,app,trial){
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
 const paint=await canvas.evaluateHandle(c=>{
    const counters={clears:0,strokes:0}
    const ctx=c.getContext('2d')
    const clear=ctx.clearRect,paint=ctx.fillRect
    ctx.clearRect=function(...args){counters.clears++;return clear.apply(this,args)}
    ctx.fillRect=function(...args){counters.strokes++;return paint.apply(this,args)}
    return counters
 })
 const initial=await readout(app)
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
 const repaints=await paint.jsonValue()
 await paint.dispose()
 const release=await readout(app)
 console.info('LOOP_PAINT '+JSON.stringify({id:trial.name,repaints,initial,release}))
 if(trial.mode==='change'){
   assert.deepEqual(repaints,{clears:0,strokes:0})
   assert.deepEqual(release.text.slice(0,3),['반복 구간','A 1마디 2박 +120틱','B 1마디 4박'])
   assert.deepEqual(release.cuts,[])
 }else assert(repaints.clears>=6&&repaints.strokes>0)
 if(!trial.n)await capture(page,trial,'live')
 await el('stop').click()
 await settle(page)
 console.info('PLAYER_POST',JSON.stringify(switches))

 trial.result={samples,switches,steady,release,repaints}
}

return {example:midiExample,trialPage}
})(),
wave2:(()=>{
function waveExample(){
  const frames=96000,sampleRate=48000
  const bytes=Buffer.alloc(44+2*frames)
  bytes.write('RIFF',0);bytes.writeUInt32LE(bytes.length-8,4);bytes.write('WAVEfmt ',8)
  bytes.writeUInt32LE(16,16);bytes.writeUInt16LE(1,20);bytes.writeUInt16LE(1,22)
  bytes.writeUInt32LE(sampleRate,24);bytes.writeUInt32LE(sampleRate*2,28)
  bytes.writeUInt16LE(2,32);bytes.writeUInt16LE(16,34)
  bytes.write('data',36);bytes.writeUInt32LE(frames*2,40)
  // A reproducible low-level test signal. No recordings are read.
  let seed=20261230
  for(let n=0;n<frames;n++){
    seed=(Math.imul(1664525,seed)+1013904223)>>>0
    bytes.writeInt16LE((seed>>>22)-512,44+n*2)
  }
  return bytes
}



async function trialPage(page,app,trial){
 const el=k=>app.locator('[data-el="'+k+'"]'),a=k=>el('audio').locator('[data-a="'+k+'"]')
 await el('file').setInputFiles({name:'Edge.wav',mimeType:'audio/wav',buffer:trial.bytes})
 const canvas=a('canvas')
 await canvas.waitFor()
 await canvas.scrollIntoViewIfNeeded()
 await settle(page)
 const box=await canvas.boundingBox()
 const px=f=>box.x+box.width*f
 const y=box.y+box.height/2
 const selection=async()=>[Number(await a('from').inputValue()),Number(await a('to').inputValue())]
 if(trial.mode==='change'){
    await page.mouse.click(px(.31),y)
    assert.deepEqual(await selection(),[0,96000])
    const ends=await a('plot').evaluate(node=>{
      const width=node.clientWidth
      return [...node.querySelectorAll('.ms-wave-edge')].map(el=>{
        const cap=getComputedStyle(el,'::after'),x=parseFloat(cap.left),w=parseFloat(cap.width)
        return x>=0 && x+w<=width+.01 && w>0
      })
    })
    assert.deepEqual(ends,[true,true])
 }
 const read=async()=>a('ruler').evaluate(node=>{
   const result=node._edits
   node._observer.disconnect()
   return result
 })
 const start=async()=>a('ruler').evaluate(node=>{
   node._edits=0
   node._observer=new MutationObserver(r=>{node._edits+=r.length})
   node._observer.observe(node,{childList:true})
 })
 const samples=[],rulers=[],paced=[]
 for(const [from,to] of [[.1,.7],[.8,.25],[.32,.62],[.73,.13],[.2,.6]]){
    await page.mouse.move(px(from),y)
    await start()
    const finish=await observeGesture(app)
    await page.mouse.down()
    await page.mouse.move(px(to),y,{steps:24})
    await page.mouse.up()
    await settle(page)
    samples.push(await finish())
    rulers.push(await read())
    const [lo,hi]=await selection()
    const dx=2*96000/box.width
    assert(Math.abs(lo-96000*Math.min(from,to))<=dx)
    assert(Math.abs(hi-96000*Math.max(from,to))<=dx)
 }
 // Send one new pointer position per requested frame as well as the unpaced bursts.
 for(const [from,to] of [[.12,.78],[.67,.21],[.32,.92],[.2,.6]]){
   await page.mouse.move(px(from),y)
   await start()
   const finish=await observeGesture(app)
   await page.mouse.down()
   for(let i=1;i<=30;i++){
      await page.evaluate(()=>new Promise(requestAnimationFrame))
      await page.mouse.move(px(from+(to-from)*i/30),y)
   }
   await page.mouse.up()
   await settle(page)
   paced.push(await finish())
   rulers.push(await read())
   const [lo,hi]=await selection()
   assert(Math.abs(lo-96000*Math.min(from,to))<=2*96000/box.width)
   assert(Math.abs(hi-96000*Math.max(from,to))<=2*96000/box.width)
 }
 let [from,to]=await selection()
 if(trial.mode==='change'){
   assert(rulers.every(n=>n===0))
   await page.mouse.move(px(.6),y)
   await page.mouse.down()
   await page.mouse.move(px(.85),y,{steps:12})
   await settle(page)
   assert((await selection())[1]>to)
   await page.keyboard.press('Escape')
   await page.mouse.up()
   assert.deepEqual(await selection(),[from,to])
   await page.mouse.move(px(.3),y)
   await page.keyboard.down('Shift')
   await page.mouse.down()
   await page.mouse.move(px(.42),y,{steps:6})
   await page.mouse.up()
   await page.keyboard.up('Shift')
   const [before,after]=await selection()
   assert.equal(after-before,to-from)
   assert(before>from)
   await page.keyboard.press('ArrowLeft')
   await page.keyboard.press('Shift+ArrowRight')
   ;[from,to]=await selection()
   assert.deepEqual([from,to],[before-1,after])
   const zoom=page.waitForResponse(r=>r.url().endsWith('/command')&&r.request().postDataJSON().op==='waveform')
   await page.keyboard.press('z')
   const detail=(await (await zoom).json()).value
   assert.deepEqual([detail.startFrame,detail.endFrame],[from,to])
   await a('waveStatus').waitFor({state:'hidden'})
   await page.keyboard.press('z')
   assert(await a('fit').isDisabled())
   if(trial.n===1){
     await page.keyboard.press('Enter')
     await page.waitForFunction(()=>!document.querySelector('[data-a=head]').hidden,null,{timeout:8000})
     await a('stop').click()
   }
 }
 if(trial.n<2)await capture(page,trial,'wave')
 assert(await el('save').isDisabled())
 await a('trim').click()
 await a('undo').click()
 assert(await a('reset').isDisabled())
 await a('redo').click()
 assert(await a('reset').isEnabled())
 await el('save').click()
 await page.waitForFunction(()=>document.querySelector('.music-studio [data-el=saved]')?.textContent==='저장됨')
 await el('fileMenu').locator('summary').click()
 const request=page.waitForResponse(r=>r.url().endsWith('/command')&&r.request().postDataJSON().op==='open')
 await el('reload').click()
 const saved=(await (await request).json()).value.audio.edit
 assert.deepEqual([saved.startFrame,saved.endFrame],[from,to])
 const bytes=await download(page,el,'export')
 assert.equal(bytes.subarray(0,4).toString(),'RIFF')
 assert.equal(bytes.readUInt32LE(40),2*(to-from))
 assert(bytes.subarray(44).equals(trial.bytes.subarray(44+2*from,44+2*to)))
 assert((await download(page,el,'original')).equals(trial.bytes))
 trial.result={samples,paired:paced,rulers,box,from,to,frames:to-from,verified:true}
}

return {example:waveExample,trialPage}
})(),
pick:(()=>{
function midiExample() {
  const tracks = Array.from({ length: 12 }, (_, channel) => {
    const initial = channel === 9 ? 38 : 60 + channel
    const title = channel === 0 || channel === 11 ? 'Keys' : channel === 9 ? 'Drums' : 'Part ' + (channel + 1)
    const events = [{ kind:'meta', tick:0, type:3, data:[...new TextEncoder().encode(title)] }]
    for(let bar=0; bar<64; bar++){
      const tick=bar*1920, pitch=channel===11 ? (bar===0?36:84) : initial
      events.push({kind:'channel',tick,bytes:[0x90+channel,pitch,90]},
        {kind:'channel',tick:tick+480,bytes:[0x80+channel,pitch,0]})
    }
    events.push({ kind:'meta', tick:1920*64, type:0x2f, data:[] })
    return events
  })
  return Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, {ppq:480})))
}



async function trialPage(page,app,trial){
  const {el,canvas}=await renderMidi(page,app,trial)
  const {touch,mode}=trial
  const use=target=>touch?target.tap():target.click()
  const flag=async field=>Number(await el(field).inputValue())
  const visible=async()=>el('tracks').evaluate(list=>{
    const row=list.querySelector('.is-selected'),r=row.getBoundingClientRect(),bounds=list.getBoundingClientRect()
    return {scroll:list.scrollTop,shown:r.top>=bounds.top-1&&r.bottom<=bounds.bottom+1,row:row.querySelector('.ms-track-number').textContent}
  })
  const saved=async()=>page.waitForFunction(()=>{
    const studio=document.querySelector('.music-studio')
    return studio.querySelector('[data-el=saved]')?.textContent==='저장됨'&&!studio.querySelector('[data-el=editor]').inert
  })
  const go=async(x,y)=>touch?page.touchscreen.tap(x,y):page.mouse.click(x,y)
  if(!touch) {
    const p=await points(canvas)
    await go(p.x,p.y)
    assert.equal(await flag('pitch'),60)
    await canvas.press('Escape')
  }
  await use(el('next'))
  await settle(page)
  const rows=el('tracks').locator('.ms-track-row')
  const menu=el('trackChoice')
  let location, keys, restored, timing=[]
  const index=()=>menu.evaluate(node=>node.selectedIndex)
  const selected=async()=>app.evaluate(root=>{
    const el=id=>root.querySelector('[data-el='+id+']')
    const row=root.querySelector('.ms-track-row.is-selected')
    const menu=el('trackChoice')
    const box=menu.getBoundingClientRect()
    return {n:menu.selectedIndex,row:row.querySelector('.ms-track-number').textContent,
      text:menu.options[menu.selectedIndex]?.text,document:el('document').scrollTop,menuX:box.left,width:box.width,inside:box.right<=innerWidth&&box.left>=0,
      hit:document.elementFromPoint(box.left+box.width/2,box.top+box.height/2)===menu}
  })
  if(mode==='base'){
    await rows.nth(11).locator('button[aria-current]').click()
  }else{
    await use(el('toggleTracks'))
    await menu.scrollIntoViewIfNeeded()
    await settle(page)
    const before=await selected()
    await menu.selectOption({index:11})
    await settle(page)
    location=await selected()
    console.info('TRACK_CHOICE',trial.n,JSON.stringify({before,location}))
    assert.equal(location.row,'12')
    assert.notEqual(location.text,before.text)
    assert.equal(location.n,11)
    assert(location.inside&&location.hit&&location.width>40)
    assert.equal(location.document,before.document)
    assert(await el('tracks').isHidden())
    if(touch)await capture(page,trial,'choice')
    await use(el('toggleTracks'))
    await settle(page)
    restored=await visible()
    console.info('TRACK_RESTORED',JSON.stringify(restored))
    assert(restored.shown)
    assert.equal(restored.row,'12')
    if(!touch){
      const name=n=>rows.nth(n).locator('button[aria-current]')
      const lane=n=>rows.nth(n).locator('canvas[data-range]')
      for(const [target,key,to] of [[name(11),'ArrowUp',10],[name(10),'Home',0],[lane(0),'ArrowDown',1],[lane(1),'End',11]]){
        const finish=await observeGesture(app)
        await target.press(key)
        await settle(page)
        timing.push(await finish())
        assert.equal(await index(),to)
        assert(await rows.nth(to).evaluate(row=>row.contains(document.activeElement)))
      }
      keys=await visible()
      assert(keys.shown)
      assert.equal(keys.row,'12')
    }
  }
  assert.equal(await flag('seek'),0)
  await canvas.scrollIntoViewIfNeeded()
  if(touch)await el('roll').locator('.ms-key-zoom').tap()
  await settle(page)
  const p=await points(canvas)
  if(!touch)await page.mouse.move(p.x,p.y)
  await settle(page)
  const hover=await readout(app)
  console.info('ROLL_BAND',trial.n,JSON.stringify(hover))
  if(trial.n<2)await capture(page,trial,'passage')
  if(mode==='base'){
    assert(!hover.text.some(s=>s.includes('(84)')))
    trial.result={hover}
    return
  }
  await go(p.x,p.y)
  await settle(page)
  assert.equal(await flag('pitch'),84)
  assert.equal(await flag('tick'),4)
  if(touch){
    await app.locator('.ms-roll-properties').tap()
    await el('pitch').fill('85')
    await el('apply').tap()
  }else{
    await canvas.press('ArrowUp')
  }
  assert.equal(await flag('pitch'),85)
  assert.equal(await index(),11)
  await use(el('save'))
  await saved()
  assert.equal(await index(),11)
  const notes=midiSourcePattern(importMidiSource(await download(page,el,'export'))).notes
  const samples=notes.filter(note=>[0,11].includes(note.channel)&&note.start<3840).map(n=>[n.channel,n.start,n.pitch])
  assert.deepEqual(samples,[[0,0,60],[11,0,36],[0,1920,60],[11,1920,85]])
  assert((await download(page,el,'original')).equals(trial.bytes))
  trial.result={location,keys,restored,hover,samples,timing}
}
return {example:midiExample,trialPage}
})(),
units2:(()=>{
function midiExample(eighth=false) {
  const tracks = Array.from({ length: 12 }, (_, channel) => {
    const initial = channel === 9 ? 38 : 60 + channel
    const title = channel === 0 || channel === 11 ? 'Keys' : channel === 9 ? 'Drums' : 'Part ' + (channel + 1)
    const events = [{ kind:'meta', tick:0, type:3, data:[...new TextEncoder().encode(title)] }]
    if(eighth&&channel===0)events.push({kind:'meta',tick:0,type:0x58,data:[6,3,24,8]})
    for(let bar=0; bar<64; bar++){
      const tick=bar*1920, pitch=channel===11 ? (bar===0?36:84) : initial
      events.push({kind:'channel',tick,bytes:[0x90+channel,pitch,90]},
        {kind:'channel',tick:tick+480,bytes:[0x80+channel,pitch,0]})
    }
    events.push({ kind:'meta', tick:1920*64, type:0x2f, data:[] })
    return events
  })
  return Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, {ppq:480})))
}


async function visibleReadout(app){
  return app.locator('.ms-roll-readout').evaluate(bar=>{
    const bbox=bar.getBoundingClientRect()
    const doc=bar.closest('[data-el=document]').getBoundingClientRect()
    const sample=(x,y)=>{const hit=document.elementFromPoint(x,y);return {bar:bar.contains(hit),where:hit?.className||hit?.nodeName}}
    const cells=[...bar.querySelectorAll('button,span')].filter(span=>span.offsetWidth>0&&span.textContent)
    const seen=cells.map(span=>{
      const text=document.createRange()
      text.selectNodeContents(span)
      const r=text.getBoundingClientRect()
      return {text:span.textContent,cut:span.scrollWidth>span.clientWidth+1,hit:sample((r.left+r.right)/2,(r.top+r.bottom)/2)}
    })
    const edges=[bbox.left+3,bbox.right-3].flatMap(x=>[bbox.top+2,bbox.bottom-2].map(y=>sample(x,y)))
    const roll=bar.previousElementSibling.getBoundingClientRect()
    const fits=bbox.bottom<=doc.bottom+1&&bbox.top>=doc.top-1&&bbox.left>=doc.left-1&&bbox.right<=doc.right+1
    const hits=seen.length>=5&&seen.every(c=>c.hit.bar&&!c.cut)
    return {hits,fits,top:roll.top,left:roll.left,bottom:bbox.bottom,height:roll.height,seen,edges}
  })
}

async function trialPage(page,app,trial){
  const {el,canvas}=await renderMidi(page,app,trial)
  const flag=async name=>el(name).inputValue().then(Number)
  const key=value=>page.keyboard.press(value)
  const properties=app.locator('.ms-roll-properties')
  const focus=locator=>locator.evaluate(node=>node===document.activeElement)
  const inspect=async()=>[await flag('pitch'),await flag('tick'),await flag('duration'),await flag('velocity')]
  const saves=()=>trial.calls.filter(call=>call==='save').length
  const saved=async()=>page.waitForFunction(()=>{
    const studio=document.querySelector('.music-studio')
    return studio.querySelector('[data-el=saved]')?.textContent==='저장됨'&&!studio.querySelector('[data-el=editor]').inert
  })
  const onScreen=locator=>locator.evaluate(node=>{
    const r=node.getBoundingClientRect()
    return node.contains(document.elementFromPoint((r.left+r.right)/2,(r.top+r.bottom)/2))
  })

  if(trial.touch)await el('roll').locator('.ms-key-zoom').tap()
  await canvas.scrollIntoViewIfNeeded()
  await settle(page)
  const p=await points(canvas)
  if(trial.touch)await page.touchscreen.tap(p.x,p.y)
  else await page.mouse.click(p.x,p.y)
  assert.deepEqual(await inspect(),[60,0,1,90])
  if(trial.mode==='base'){
    assert.equal(await el('timeUnit').count(),0)
    trial.result={original:await inspect()}
    return
  }
  if(trial.touch)await properties.tap()
  else await canvas.press('i')
  const unit=el('timeUnit')
  const choose=async value=>{await unit.selectOption(value);await settle(page)}
  const point=()=>el('notePosition').evaluate(n=>{
    const rect=e=>e.getBoundingClientRect()
    const ink=document.createRange()
    ink.selectNodeContents(n)
    const r=ink.getBoundingClientRect(), root=n.closest('.music-studio'),viewport=rect(root.querySelector('[data-el=document]'))
    const frame=rect(n.closest('.ms-inspector'))
    const inkFits=r.left>=frame.left-1&&r.right<=frame.right+1
    const hit=[...root.querySelectorAll('.ms-roll-readout span:not(.ms-roll-hint),.ms-inspector input,.ms-inspector select,.ms-inspector button')].filter(other=>{
      const b=rect(other)
      return b.width&&b.height&&b.bottom>r.top+.1&&r.bottom-.1>b.top&&r.right>b.left+.1&&b.right-.1>r.left
    }).map(e=>e.dataset.el||e.textContent)
    return {x:r.x,y:r.y,w:r.width,h:r.height,text:n.textContent,fit:r.width>0&&r.top>=viewport.top-1&&r.bottom<=viewport.bottom+1&&r.right<=viewport.right+1&&r.x>=viewport.x-1&&inkFits&&getComputedStyle(n).visibility==='visible',hit}
  })
  assert(await focus(el('pitch')))
  await choose('tick')
  assert.deepEqual(await inspect(),[60,0,480,90])
  assert(await el('save').isDisabled())
  assert(await el('undo').isDisabled())
  await el('tick').fill('601.5')
  await choose('beat')
  assert.equal(await unit.inputValue(),'tick')
  await el('save').click()
  await settle(page)
  assert.equal(saves(),0)
  assert.equal(await flag('tick'),601.5)
  assert((await el('message').textContent()).includes('정수 틱'))
  await el('tick').fill('601')
  await el('duration').fill('239')
  const stage=await point()
  assert(stage.text.startsWith('입력 중'))
  assert(!(await el('message').textContent()).includes('정수 틱'))
  await capture(page,trial,trial.eighth?'ticks-68':'ticks')
  console.info('LIVE_TICK_POSITION',trial.n,JSON.stringify(stage))
  assert(stage.fit&&!stage.hit.length)
  assert(stage.text.includes(trial.eighth?'1마디 3박 +121틱':'1마디 2박 +121틱'))
  assert(stage.text.includes('601틱'))
  await choose('beat')
  assert.equal(Math.round(480*await flag('tick')),601)
  assert.equal(Math.round(480*await flag('duration')),239)
  if(!trial.touch){
    await el('scoreView').click()
    await el('scoreTools').locator('[data-tool=properties]').click()
    assert(await focus(el('pitch')))
  }
  await choose('tick')
  assert.deepEqual(await inspect(),[60,601,239,90])
  await el('tick').focus()
  const other=await point()
  console.info('AFTER_TICK_SWITCH',trial.n,JSON.stringify(other))
  if(!trial.touch)await capture(page,trial,trial.eighth?'paper-68':'paper')
  assert(other.fit&&!other.hit.length)
  assert.equal(stage.text,other.text)
  if(trial.touch)await el('apply').tap()
  else await key('Enter')
  await settle(page)
  assert(!(await el('notePosition').textContent()).includes('입력 중'))
  await el('undo').click()
  assert.deepEqual(await inspect(),[60,0,480,90])
  await el('redo').click()
  assert.deepEqual(await inspect(),[60,601,239,90])
  await el('save').click()
  await saved()
  assert.equal(await unit.inputValue(),'tick')
  assert.equal(saves(),1)
  const edited=readNotes(await download(page,el,'export'))
  assert.deepEqual([edited[0].pitch,edited[0].start,edited[0].duration],[60,601,239])
  assert((await download(page,el,'original')).equals(trial.bytes))
  let clicked
  if(trial.n===1){
    await el('rollView').click()
    await el('stop').click()
    await settle(page)
    const lane=el('tracks').locator('.ms-track-lane canvas').nth(11)
    await lane.scrollIntoViewIfNeeded()
    const box=await lane.boundingBox()
    await page.mouse.click(box.x+box.width*2160/(1920*64),box.y+box.height/2)
    await settle(page)
    const near=await points(canvas)
    await page.mouse.click(near.x,near.y)
    clicked=await inspect()
    console.info('LANE_JUMP',clicked)
    assert.deepEqual(clicked,[84,1920,480,90])
    assert(await el('save').isDisabled())
  }
  trial.result={meter:trial.eighth?'6/8':'4/4',stage,other,clicked,savedNotes:edited.length,first:[edited[0].start,edited[0].duration]}
}
return {example:midiExample,trialPage}
})(),
fine2:(()=>{
function midiExample() {
  const tracks = Array.from({ length: 12 }, (_, channel) => {
    const pitch = channel === 9 ? 38 : 60 + channel
    const title = channel === 0 ? 'Keys' : channel === 9 ? 'Drums' : 'Part ' + (channel + 1)
    const events = [{ kind:'meta', tick:0, type:3, data:[...new TextEncoder().encode(title)] }]
    for(let bar=0; bar<64; bar++){
      const tick=bar*384
      events.push({kind:'channel',tick,bytes:[0x90+channel,pitch,90]},
        {kind:'channel',tick:tick+96,bytes:[0x80+channel,pitch,0]})
    }
    events.push({ kind:'meta', tick:384*64, type:0x2f, data:[] })
    return events
  })
  return Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, {ppq:96})))
}


async function visibleReadout(app){
  return app.locator('.ms-roll-readout').evaluate(bar=>{
    const bbox=bar.getBoundingClientRect()
    const doc=bar.closest('[data-el=document]').getBoundingClientRect()
    const sample=(x,y)=>{const hit=document.elementFromPoint(x,y);return {bar:bar.contains(hit),where:hit?.className||hit?.nodeName}}
    const cells=[...bar.querySelectorAll('button,span')].filter(span=>span.offsetWidth>0&&span.textContent)
    const seen=cells.map(span=>{
      const text=document.createRange()
      text.selectNodeContents(span)
      const r=text.getBoundingClientRect()
      return {text:span.textContent,cut:span.scrollWidth>span.clientWidth+1,hit:sample((r.left+r.right)/2,(r.top+r.bottom)/2)}
    })
    const edges=[bbox.left+3,bbox.right-3].flatMap(x=>[bbox.top+2,bbox.bottom-2].map(y=>sample(x,y)))
    const roll=bar.previousElementSibling.getBoundingClientRect()
    const fits=bbox.bottom<=doc.bottom+1&&bbox.top>=doc.top-1&&bbox.left>=doc.left-1&&bbox.right<=doc.right+1
    const hits=seen.length>=5&&seen.every(c=>c.hit.bar&&!c.cut)
    return {hits,fits,top:roll.top,left:roll.left,bottom:bbox.bottom,height:roll.height,seen,edges}
  })
}
async function trialPage(page,app,trial){
  const {el,canvas}=await renderMidi(page,app,trial)
  const change=trial.mode==='change'
  const dimensions=async()=>app.evaluate(node=>{
    const el=id=>node.querySelector('[data-el='+id+']')
    const rect=id=>el(id).getBoundingClientRect()
    const doc=rect('document'),roll=rect('roll'),tracks=rect('tracks')
    const keys=el('roll').querySelector('.ms-key-zoom')
    const properties=['pitch','tick','duration','velocity','apply'].map(id=>{
      const box=rect(id)
      return {id,bottom:box.bottom,valid:document.elementFromPoint(box.left+box.width/2,box.bottom-1)===el(id)}
    })
    return {bottom:doc.bottom,height:roll.height,tracks:tracks.height,
      keyHeight:(roll.height-58-parseFloat(getComputedStyle(el('roll')).getPropertyValue('--ms-ruler')))/(keys?.getAttribute('aria-pressed')==='true'?13:25),properties,
      fit:properties.every(field=>field.bottom<=doc.bottom+1 && field.valid)}
  })
  const flag=async name=>el(name).inputValue().then(Number)
  const start=await dimensions()
  if(trial.n<2)await capture(page,trial,'layout')
  if(trial.touch){
    await el('roll').locator('.ms-key-zoom').tap()
    await settle(page)
    const frame=await el('document').boundingBox()
    const shownAtZoom=await app.locator('.ms-roll-readout').boundingBox()
    assert(shownAtZoom.y+shownAtZoom.height<=frame.y+frame.height+1)
    const large=await dimensions()
    const p=await points(canvas)
    assert(large.keyHeight>start.keyHeight)
    const x=p.x, y=p.top+p.ruler+large.keyHeight*6.5
    await page.touchscreen.tap(x,y)
    await settle(page)
    assert.equal(await flag('pitch'),60)
    assert(await el('delete').isEnabled())
    await capture(page,trial,'keys')
    const shown=await visibleReadout(app)
    const read=await readout(app)
    let moved
    if(page.context().browser().browserType().name()==='chromium'){
      const session=await page.context().newCDPSession(page)
      try{
        const touch=(type,points)=>session.send('Input.dispatchTouchEvent',{type,touchPoints:points})
        await touch('touchStart',[{x,y}])
        for(let i=1;i<=10;i++)await touch('touchMove',[{x:x+i*p.beat/10,y:y-i*2*large.keyHeight/10}])
        await touch('touchEnd',[])
        await settle(page)
        moved=[await flag('pitch'),await flag('tick')]
        assert.deepEqual(moved,[62,1])
        await capture(page,trial,'touch-drop')
      }finally{await session.detach()}
    }
    console.info('TOUCH',JSON.stringify({shown,read,moved}))
    assert(shown.fits&&shown.hits&&read.fit,'The note coordinates must be in the visible area')
    assert.deepEqual(read.cuts,[])
    trial.result={start,large,moved,read,shown}
    return
  }

  const p=await points(canvas)
  const x=p.x-p.beat/3+3, y=p.top+12
  await page.mouse.click(p.x,p.y)
  assert(await el('delete').isEnabled())
  const moved=await canvas.evaluate((node,{x,y})=>{
    for(let i=0;i<13;i++){
      const wheel=new WheelEvent('wheel',{deltaY:1,clientX:x,clientY:y,shiftKey:true,bubbles:true,cancelable:true})
      if(node.dispatchEvent(wheel))return false
    }
    return true
  },{x,y})
  assert(moved)
  await page.mouse.click(x,y)
  const here=await flag('seek')
  const expected=Math.trunc(13*96/p.beat)+Math.round(3*96/p.beat)
  if(change)assert(Math.abs(expected-here)<=1,JSON.stringify({here,expected,p}))
  await el('prev').click()
  const before=await points(canvas)
  await page.mouse.move(before.x+1.25*before.beat,before.y)
  await page.mouse.down()
  const shift=offset=>el('roll').evaluate((node,by)=>node.style.transform='translateY('+by+'px)',offset)
  await shift(21)
  await settle(page)
  await page.mouse.up()
  await settle(page)
  const placed=[await flag('tick'),await flag('pitch')]
  console.info('FINE', JSON.stringify({here,expected,placed}))
  await shift(0)
  if(change){
    assert.deepEqual(placed,[1.5,60])
    await settle(page)
    const q=await points(canvas)
    await page.mouse.move(q.x+1.25*q.beat,q.y)
    await page.mouse.down()
    await page.mouse.move(q.x+1.5*q.beat,q.y-3*q.row,{steps:9})
    await shift(24)
    await settle(page)
    await page.mouse.up()
    await shift(0)
    assert.match(await el("message").textContent(),/건반 위치/)
    assert.deepEqual([await flag('tick'),await flag('pitch')],placed)
    const bytes=await download(page,el,'export')
    assert.deepEqual(readNotes(bytes).slice(0,2).map(n=>[n.start,n.pitch,n.duration]),[[0,60,96],[144,60,24]])
  }
  trial.result={here,expected,placed,p}
}

return {example:midiExample,trialPage}
})(),
mixSolo:(()=>{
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



async function trialPage(page,app,trial){
 const {el,canvas}=await renderMidi(page,app,trial)
 const rows=el('tracks').locator('.ms-track-row')
 if(await el('tracks').isHidden())await el('toggleTracks').click()
 await rows.first().waitFor()
 const total=12
 const all=Array.from({length:total},(_,i)=>i)
 const on=async()=>app.locator('[data-el=play][data-mode=playing]').waitFor({timeout:25000})
 const state=()=>page.evaluate(()=>window.__mix)
 const p=await points(canvas)
 const reports=[]
 await page.evaluate(()=>window.__mix.inspect=true)
 await page.mouse.click(p.x-p.beat/3+p.beat/10,p.y)
 assert.equal(await el('pitch').inputValue(),'60')
 await canvas.focus()
 await el('play').click()
 await on()
 await settle(page)
 assert.equal((await state()).kind.at(-1).n,49152)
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
    const device=(window.__deviceCalls||[]).filter(r=>(r.end??Infinity)>=t.started&&r.start<=posted.at).map(r=>({...r,relative:+(r.start-t.started).toFixed(2)}))
    return {device,n:gaps.length,max:Math.max(0,...gaps),pauses:gaps.filter(v=>v>50),elapsed,
     bytes:t.deliveries.at(-1)?.bytes,
     prepare:t.deliveries.at(-1)?.at-t.posts.at(-1)?.at||null,
     key:posted.key,events:posted.n,channels:posted.channels,kind:posted.kind}
 })

 async function action(name, channels, perform, key=60, event='click'){
   const previous=await state()
   await begin(event)
   await perform()
   await page.waitForFunction(n=>window.__mix.kind.length>n,previous.kind.length,{timeout:22000})
   await settle(page)
   const report=await stats()
   const result=await state()
   assert.equal(report.kind,'change',name)
   assert.equal(result.opened,1)
   assert.equal(result.deliveries.length,previous.deliveries.length+1)
   assert.equal(report.events,4096*channels.length,name)
   assert.deepEqual(report.channels,all.map(i=>channels.includes(i)?4096:0),name)
   if(channels.includes(0))assert.equal(report.key,key,name)
   else assert.equal(report.key,undefined,name)
   assert.equal(await el('play').getAttribute('data-mode'),'playing',name)
   reports.push({name,...report})
 }
 const button=(index,letter)=>rows.nth(index).locator('button').filter({hasText:new RegExp('^'+letter+'$')})
 async function toggle(name, channels, index, letter, key){
    const control=button(index,letter)
    const pressed=await control.getAttribute('aria-pressed')
    await action(name,channels,()=>control.click(),key)
    assert.equal(await control.getAttribute('aria-pressed'),String(pressed!=='true'),name)
 }
 await toggle('mute',all.slice(1),0,'M')
 await toggle('restore',all,0,'M')
 await toggle('solo',[1],1,'S')
 if(trial.n===1)await capture(page,trial,'solo')
 await toggle('both',[0,1],0,'S')
 await toggle('soloMute',[1],0,'M')
 await canvas.focus()
 await action('hiddenEdit',[1],()=>page.keyboard.press('ArrowUp'),undefined,'keydown')
 assert.equal(await el('pitch').inputValue(),'61')
 await toggle('revealEdit',[0,1],0,'M',61)
 await toggle('oneAgain',[0],1,'S',61)
 await toggle('allAgain',all,0,'S',61)
 await el('stop').click()
 await el('undo').click()
 assert.equal(await el('pitch').inputValue(),'60')
 assert(await el('save').isDisabled())
 await el('redo').click()
 assert.equal(await el('pitch').inputValue(),'61')
 if(trial.n<2){
   const notes=midiSourcePattern(importMidiSource(await download(page,el,'export'))).notes
   assert.equal(notes.length,24576)
   assert.equal(notes.find(n=>n.channel===0).pitch,61)
   assert((await download(page,el,'original')).equals(trial.bytes))
 }
 trial.result={reports,partial:!!trial.partial}
}

return {example:midiExample,trialPage}
})(),
overlap:(()=>{
function midiExample(tail=0,length=512) {
  const tracks = Array.from({ length: 12 }, (_, channel) => {
    const pitch = channel === 9 ? 38 : 60 + channel
    const title = channel === 0 ? 'Keys' : channel === 9 ? 'Drums' : 'Part ' + (channel + 1)
    const events = [{ kind:'meta', tick:0, type:3, data:[...new TextEncoder().encode(title)] }]

    if(!channel){
      for(const [tick,status,velocity] of [[0,144,90],[240,144,68],[480,128,7],[720,128,9],[1200,144,76],[1320,128,3]]){
        events.push({kind:'channel',tick,bytes:[status,pitch,velocity]})
      }
    }
    for(let event=channel?0:8; event<length; event++){
      const tick=event*240
      events.push({kind:'channel',tick,bytes:[0x90+channel,pitch,90]},
        {kind:'channel',tick:tick+120,bytes:[0x80+channel,pitch,0]})
    }
    events.push({ kind:'meta', tick:length*240-tail, type:0x2f, data:[] })
    return events
  })
  return Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, {ppq:480})))
}


async function trialPage(page,app,trial){
  const {el,canvas}=await renderMidi(page,app,trial)
  const p=await points(canvas)
  const x=beats=>p.x-p.beat/3+p.beat*beats
  await page.mouse.click(x(0.2),p.y)
  assert.equal(await el("velocity").inputValue(),"90")
  await page.keyboard.down('Shift')
  try{await page.mouse.click(x(1.25),p.y)}finally{await page.keyboard.up('Shift')}
  assert.equal(await el('velocity').inputValue(),'')
  const samples=[]
  const drag=async(a,b)=>{
    await page.mouse.move(x(a),p.y)
    const finish=await observeGesture(app)
    await page.mouse.down()
    await page.mouse.move(x(b),p.y,{steps:12})
    await settle(page)
    await page.mouse.up()
    await settle(page)
    samples.push(await finish())
  }
  await page.mouse.move(x(.2),p.y)
  await page.mouse.down()
  await page.mouse.move(x(.7),p.y,{steps:9})
  await settle(page)
  const moving=await readout(app)
  assert.equal(Number(await el('tick').inputValue()),0)
  await capture(page,trial,'moving')
  await page.keyboard.press('Escape')
  await page.mouse.up()
  await settle(page)
  assert(await el('save').isDisabled())
  assert.equal(Number(await el('tick').inputValue()),0)
  assert.equal(await el('velocity').inputValue(),'')
  await drag(.2,.7)
  assert.equal(Number(await el('tick').inputValue()),.5)
  assert.equal(await el('velocity').inputValue(),'')
  const moved=await readout(app)
  // Moving the same pair again would put their second release across a third attack.
  await drag(.7,1.7)
  assert.equal(Number(await el('tick').inputValue()),.5)
  await el('undo').click()
  assert(await el('save').isDisabled())
  await el('redo').click()
  assert.equal(Number(await el('tick').inputValue()),.5)
  await capture(page,trial,'pair')
  const notes=readNotes(await download(page,el,'export'))
  const first=notes.slice(0,3).map(n=>[n.start,n.duration,n.velocity,n.pitch])
  assert.deepEqual(first,[[240,480,90,60],[480,480,68,60],[1200,120,76,60]])
  assert.equal(notes.length,507)
  assert((await download(page,el,'original')).equals(trial.bytes))
  trial.result={first,moving,moved,samples}
}
return {example:midiExample,trialPage}
})(),
recoverStep:(()=>{
function midiExample(tail=0,length=2048,basePitch=60) {
  const tracks = Array.from({ length: 12 }, (_, channel) => {
    const pitch = channel === 9 ? 38 : basePitch + channel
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



async function trialPage(page,app,trial){
 const warnings=[]
 page.on('console',msg=>{if(msg.type()==='warning'&&msg.text().includes('Preparing MIDI on the page'))warnings.push(msg.text())})
 const {el,canvas}=await renderMidi(page,app,trial)
 const p=await points(canvas)
 const x=p.x-p.beat/3+p.beat/10
 const waiting='[data-el=play][data-mode=playing]'
 const playing=()=>app.locator(waiting).waitFor({timeout:30000})
 const state=()=>page.evaluate(()=>window.__mix)

 let dropped=0
 const blocked=trial.fault==='startup'||trial.fault==='permanent'
 await page.evaluate(fault=>{
   window.__mix.deny=fault==='startup'||fault==='permanent'
   window.__mix.denyPost=fault==='dispatch'
 },trial.fault)
 if(trial.fault==='delivery'){
   await page.route('**/playback-worker.mjs',route=>{
     dropped++
     return route.fulfill({status:503,contentType:'text/javascript',body:''})
   },{times:1})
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
    const device=(window.__deviceCalls||[]).filter(r=>(r.end??Infinity)>=t.started&&r.start<=posted.at).map(r=>({...r,relative:+(r.start-t.started).toFixed(2)}))
    return {device,n:gaps.length,max:Math.max(0,...gaps),pauses:gaps.filter(v=>v>50),elapsed,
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

 assert.equal(shown.opened,1)
 assert.equal(shown.posted,trial.fault==='delivery'?1:0)
 assert.equal(shown.kind.at(-1).n,49152)
 assert.equal(warnings.length,1)
 assert(warnings[0].includes('during '+(blocked?'startup':trial.fault)))
 assert.equal(dropped,trial.fault==='delivery'?1:0)
 await page.evaluate(permanent=>{
   window.__mix.deny=permanent
   window.__mix.denyPost=false
 },trial.fault==='permanent')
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

 assert.equal(current.opened,1)
 assert.equal(current.deliveries.length,0)
 assert.equal(warnings.length,1)
 await el('stop').click()
 await el('undo').click()
 assert(await el('save').isDisabled())
 if(trial.n<2) assert((await download(page,el,'original')).equals(trial.bytes))
 // A different file must not wait for a stale request, reuse a prior track,
 // or force the already open song to retry the worker on every input.
 const second=midiExample(60,1024,63)
 await el('file').setInputFiles({name:'Return.mid',mimeType:'audio/midi',buffer:second})
 await el('name').filter({hasText:'Return'}).waitFor({timeout:30000})
 await el('roll').locator('canvas').waitFor()
 await settle(page)
 assert.equal((await state()).opened,1)
 await begin('click')
 await el('play').click()
 await playing()
 await settle(page)
 const after=await state()
 const again=await stats()
 console.info('RECOVERED_PROJECT',JSON.stringify({mode:trial.mode,fault:trial.fault,opened:after.opened,posts:after.posted,warnings,again}))
 assert.equal(again.key,63)
 assert.equal(again.events,24576)
 if(trial.mode==='change'){
    assert.equal(after.opened,2)
    const available=trial.fault!=='permanent'
    assert.equal(after.posted,current.posted+Number(available))
    assert.equal(after.deliveries.length,Number(available))
    if(available)assert(again.bytes>0)
    assert.equal(warnings.length,available?1:2)
 }else{
    assert.equal(after.opened,1)
    assert.equal(after.deliveries.length,0)
    assert.equal(warnings.length,1)
 }
 await el('stop').click()
 if(trial.n<2){
    await capture(page,trial,'return')
    assert((await download(page,el,'original')).equals(second))
 }
 trial.result={fault:trial.fault,warnings,partial:!!trial.partial,start,warm,edited,again,opens:after.opened,posts:after.posted,finished:after.deliveries.length}
}

return {example:midiExample,trialPage}
})()
}
function midiLongRange() {
  const tracks = Array.from({ length: 12 }, (_, channel) => {
    const pitch = channel === 9 ? 38 : 60 + channel
    const title = channel === 0 ? 'Keys' : channel === 9 ? 'Drums' : 'Part ' + (channel + 1)
    const events = [{ kind:'meta', tick:0, type:3, data:[...new TextEncoder().encode(title)] }]
    for(let event=0; event<2048; event++){
      const tick=event===2047 ? 10003.5*480 : event*240
      events.push({kind:'channel',tick,bytes:[0x90+channel,pitch,90]},
        {kind:'channel',tick:tick+120,bytes:[0x80+channel,pitch,0]})
    }
    events.push({ kind:'meta', tick:10004*480, type:0x2f, data:[] })
    return events
  })
  return Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, {ppq:480})))
}
tests.loopBoxes={
  example:midiLongRange,
  async trialPage(page,app,trial){
    const {el,canvas}=await renderMidi(page,app,trial)
    const A=el('loopA'),B=el('loopB'),button=el('loop')
    const click=async button=>trial.touch?button.tap():button.click()
    const change=trial.mode==='change'
    const section=app.locator('.ms-loop')
    const open=async value=>{
       if(value!==await section.evaluate(node=>node.open))await click(section.locator('summary'))
       await settle(page)
       assert.equal(await section.evaluate(node=>node.open),value)
    }
    await open(true)
    const strip=app.locator('.ms-roll-readout')
    const measure=async name=>{
       await open(true)
       await section.locator("summary").scrollIntoViewIfNeeded()
       await settle(page)
       const metrics=await section.evaluate(node=>{
         const box=el=>el.getBoundingClientRect()
         const doc=box(node.closest('.ms-document'))
         const transport=box(node.closest('.ms-transport'))
         const inputs=Array.from(node.querySelectorAll('input'),el=>{
           const styles=getComputedStyle(el),b=box(el)
           const center=document.elementFromPoint(b.left+b.width/2,b.top+b.height/2)
           const font=document.createElement('canvas').getContext('2d')
           font.font=styles.fontSize+' '+styles.fontFamily
           const text=font.measureText(el.value).width
           const usable=el.clientWidth-parseFloat(styles.paddingLeft)-parseFloat(styles.paddingRight)
           return {n:Number(el.value),width:b.width,top:b.top,bottom:b.bottom,left:b.left,right:b.right,text,usable,client:el.clientWidth,scroll:el.scrollWidth,
             fit:b.left>=doc.left&&b.right<=doc.right&&b.top>=0&&b.bottom<=innerHeight,hit:center===el}
         })
         return {inputs,bounds:[doc.width,transport.height,box(node).width],viewport:innerWidth}
       })
       await capture(page,trial,name+'-fields')
       await open(false)
       const scroll=()=>strip.evaluate(node=>node.scrollIntoView({block:'center',inline:'nearest'}))
       await scroll()
       await settle(page)
       const pos=await readout(app)
       await capture(page,trial,name+'-position')
       const info={name,metrics,pos}
       console.info('LOOP_BOX '+JSON.stringify({id:trial.name,...info}))
       if(change){
         assert(metrics.inputs.every(b=>b.fit&&b.hit&&b.usable>b.text&&b.scroll<=b.client+1),JSON.stringify(info))
         const [a,b]=metrics.inputs
         assert(a.bottom<=b.top,JSON.stringify(metrics))
         assert(a.right<=b.right+5&&a.right>=b.right-5,JSON.stringify(metrics))
         assert.deepEqual(pos.cuts,[])
         assert(pos.fit,JSON.stringify(pos))
       }
       return info
    }
    const initialPosition=await el('notePosition').evaluate(n=>{
       const span=document.createRange()
       span.selectNodeContents(n)
       const line=span.getBoundingClientRect(),frame=n.closest('.ms-inspector').getBoundingClientRect()
       return {left:line.left,right:line.right,width:line.width,available:frame.width,text:n.textContent,
               intact:line.width>0&&line.left>=frame.left-1&&line.right<=frame.right+1}
    })
    if(trial.touch) {
        console.info('EMPTY_POSITION '+JSON.stringify(initialPosition))
        if(change)assert(initialPosition.intact,JSON.stringify(initialPosition))
    }
    await A.fill('0.25')
    await B.fill('1.75')
    await B.blur()
    await click(button)
    assert.equal(await button.getAttribute('aria-pressed'),'true')
    const short=await measure('short')
    if(change)assert.deepEqual(short.pos.text.slice(0,3),['반복 구간','A 1마디 1박 +120틱','B 1마디 2박 +360틱'])
    await open(true)
    await B.fill('10003.75')
    await B.blur()
    await A.fill('10002.25')
    await A.blur()
    const extended=await measure('extended')
    assert.deepEqual(extended.metrics.inputs.map(i=>i.n),[10002.25,10003.75])
    if(change)assert.deepEqual(extended.pos.text.slice(0,3),['반복 구간','A 2501마디 3박 +120틱','B 2501마디 4박 +360틱'])
    await open(true)
    await A.fill('0.25')
    await A.blur()
    await B.fill('1023.75')
    await B.blur()
    await A.fill('1022.25')
    await A.blur()
    const large=await measure('long')
    assert.deepEqual(large.metrics.inputs.map(x=>x.n),[1022.25,1023.75])
    if(change)assert.deepEqual(large.pos.text.slice(0,3),['반복 구간','A 256마디 3박 +120틱','B 256마디 4박 +360틱'])
    await app.evaluate(root=>{
      window.pointerTrace=[]
      const roll=root.querySelector('[data-el=roll] canvas')
      for(const type of ['pointermove','pointerleave','pointerdown','pointerup','pointercancel','change','scroll']){
        document.addEventListener(type,e=>{
          const node=e.target
          window.pointerTrace.push([type,node===roll?'roll':node?.dataset?.el||node.nodeName,e.pointerType,e.clientX,e.clientY,Math.round(roll.getBoundingClientRect().top),root.querySelector('.ms-roll-mode')?.innerText])
        },true)
      }
    })
    await open(true)
    await A.fill('1023.75')
    await A.blur()
    await settle(page)
    assert.deepEqual([Number(await A.inputValue()),Number(await B.inputValue())],[1022.25,1023.75])
    assert((await el('message').textContent()).includes('A보다 B'))
    await open(false)
    await page.mouse.move(1,1)
    await settle(page)
    const restored=await readout(app)
    console.info('ROLL_POINTER '+JSON.stringify({id:trial.name,trace:await page.evaluate(()=>window.pointerTrace)}))
    console.info('RESTORED_LOOP '+JSON.stringify({large:large.pos,restored}))
    if(change)assert.deepEqual(restored.text,large.pos.text)
    await strip.evaluate(node=>node.scrollIntoView({block:'center',inline:'nearest'}))
    await settle(page)
    const seen=await readout(app)
    console.info('RESTORED_SHOWN '+JSON.stringify({name:trial.name,seen}))
    if(change){assert(seen.fit);assert.deepEqual(seen.text,large.pos.text)}
    await open(true)
    await click(button)
    await open(false)
    assert.equal(await button.getAttribute('aria-pressed'),'false')
    assert(!(await readout(app)).text.includes('반복 구간'))
    assert(await el('undo').isDisabled())
    assert(await el('save').isDisabled())
    const closed=await readout(app)
    trial.result={short,large,extended,initialPosition,restored,closed}
  },
}

tests.flip={
  example:tests.ruler.example,
  async trialPage(page,app,trial) {
    const {el,canvas}=await renderMidi(page,app,trial)
    const mode=trial.mode, change=mode==='change'
    const on=async button=>await el(button).getAttribute('aria-pressed')==='true'
    const marks=()=>app.evaluate(root=>['rollView','scoreView'].map(k=>{
       const rect=root.querySelector('[data-el='+k+']').getBoundingClientRect()
       return [rect.left,rect.top,rect.width,rect.height]
    }))
    const state=async()=>[Number(await el('pitch').inputValue()),Number(await el('tick').inputValue()),Number(await el('velocity').inputValue())]
    const visible=()=>app.evaluate(root=>{
      const doc=root.querySelector('[data-el=document]'), box=doc.getBoundingClientRect()
      const b=root.querySelector('.ms-roll-properties'), band=root.querySelector('.ms-roll-readout')
      const c=root.querySelector('.ms-roll canvas'),r=c.getBoundingClientRect()
      const top=parseFloat(getComputedStyle(c.parentNode).getPropertyValue('--ms-ruler'))
      const hit=node=>{const rect=node.getBoundingClientRect();return node.contains(document.elementFromPoint(rect.x+rect.width/2,rect.y+rect.height/2))}
      const row=band.getBoundingClientRect()
      const pos=Number(root.querySelector('[data-el=zoom]').value)
      const x=r.left+62+(r.width-62)/pos/3,y=r.top+top+(r.height-top-58)/2
      const keyHit=document.elementFromPoint(x,y)===c
      const props=hit(b)
      const fits=row.bottom<=box.bottom+1&&row.top>=box.top-1
      return {scroll:doc.scrollTop,top:box.top,end:box.bottom,readTop:row.top,readEnd:row.bottom,keyHit,props,fits,ok:props&&fits&&keyHit}
    })
    await canvas.focus()
    await canvas.press('PageDown')
    await canvas.press('PageDown')
    await canvas.scrollIntoViewIfNeeded()
    await settle(page)
    const p=await points(canvas)
    if(trial.touch)await page.touchscreen.tap(p.x,p.y)
    else await page.mouse.click(p.x,p.y)
    await settle(page)
    assert.deepEqual(await state(),[60,8,90])
    const anchor=await marks()
    const captures=[]
    for(const key of ['v','v','v','v']){
      const before=await on('rollView')
      const view=before?canvas:el('paper')
      await view.focus()
      const measure=await observeGesture(app)
      await page.keyboard.press(key)
      await settle(page)
      const event=await measure()
      assert.equal(await on('scoreView'),before)
      assert.equal(await on('rollView'),!before)
      assert.deepEqual(await state(),[60,8,90])
      const after=await marks()
      if(!trial.touch)for(let i=0;i<2;i++)for(let j=0;j<2;j++)assert(Math.abs(anchor[i][j]-after[i][j])<=1,JSON.stringify({anchor,after}))
      const shown=before?null:await visible()
      captures.push({after,event,score:before,shown})
      if(captures.length<=2)await capture(page,trial,before?'score':'roll')
      if(!before&&change)assert(shown.ok,JSON.stringify(shown))
    }
    await el('document').evaluate(doc=>{doc.scrollTop=0})
    await settle(page)
    const start=await visible()
    await page.keyboard.press('f')
    await settle(page)
    const afterF=await visible()
    console.info('ROLL_FIND '+JSON.stringify({mode,trial:trial.name,start,afterF}))
    if(change)assert(afterF.ok,JSON.stringify(afterF))
    assert.deepEqual(await state(),[60,8,90])
    assert.equal(p.ruler,trial.touch?44:25)
    await canvas.press('ArrowUp')
    assert.deepEqual(await state(),[61,8,90])
    await canvas.press('Control+z')
    assert.deepEqual(await state(),[60,8,90])
    assert(await el('save').isDisabled())
    await el('document').evaluate(doc=>{doc.scrollTop=0})
    await el('rollView').scrollIntoViewIfNeeded()
    await el('scoreView').click()
    await el('rollView').scrollIntoViewIfNeeded()
    await settle(page)
    const beforeClick=await marks()
    await el('rollView').click()
    await settle(page)
    const afterClick=await marks()
    if(change)for(let i=0;i<2;i++)for(let j=0;j<2;j++)assert(Math.abs(beforeClick[i][j]-afterClick[i][j])<=1,JSON.stringify({beforeClick,afterClick}))
    assert.deepEqual(await state(),[60,8,90])
    assert(await canvas.evaluate(c=>c===document.activeElement))
    trial.result={anchor,captures,ruler:p.ruler,selected:await state(),start,afterF,beforeClick,afterClick}
  }
}
tests.menuFlow={
  example:tests.ruler.example,
  async trialPage(page,app,trial) {
    const {el}=await renderMidi(page,app,trial)
    const tool=name=>app.locator('[data-tool="'+name+'"]')
    const edit=name=>app.locator('[data-edit="'+name+'"]')
    const click=target=>trial.touch?target.tap():target.click()
    const state=async()=>({
       open:await tool('jump').evaluate(n=>n.open),
       values:[Number(await el('loopA').inputValue()),Number(await el('loopB').inputValue())],
       meter:await edit('meterNow').textContent(),dirty:await el('save').isEnabled(),
       events:await page.evaluate(()=>window.__nv.slice()),posted:await page.evaluate(()=>window.__nv.filter(x=>x[0]==='submit').map(e=>e[1])),
    })
    const open=async popup=>{
      if(await popup.evaluate(n=>n.open))return
      await click(popup.locator(':scope > summary'))
      await settle(page)
      assert(await popup.evaluate(n=>n.open),'expected menu to open')
    }
    await app.evaluate(root=>{
       window.__nv=[]
       const id=n=>n?.dataset?.tool||n?.dataset?.edit||n?.dataset?.el||n?.nodeName
       for(const e of ['pointerdown','focusout','pointerup','click','submit']){
          document.addEventListener(e,ev=>{
             window.__nv.push([e,id(ev.target),id(ev.relatedTarget),id(document.activeElement)])
          },true)
       }
    })
    const range=async (a,b,keyboard=false)=>{
       await open(tool('jump'))
       await tool('from').fill(a)
       await tool('until').fill(b)
       await page.evaluate(()=>window.__nv=[])
       if(keyboard)await tool('until').press('Enter')
       else await click(tool('chooseBars').locator('button[type=submit]'))
       await settle(page)
       return state()
    }
    const pass=trial.mode==='change'
    const wrong=await range('3','2')
    console.info('MENU_WRONG '+JSON.stringify({name:trial.name,wrong}))
    if(pass){assert.deepEqual(wrong.posted,['chooseBars']);assert(wrong.open);assert.equal(wrong.dirty,false)}
    const valid=await range('3','')
    console.info('MENU_PICK '+JSON.stringify({name:trial.name,valid}))
    if(pass){
       assert.deepEqual(valid.posted,['chooseBars']);assert(!valid.open);assert.deepEqual(valid.values,[8,12]);assert.equal(valid.dirty,false)
    }
    const keyboard=await range('2','2',true)
    assert.deepEqual(keyboard.posted,['chooseBars'])
    assert.deepEqual(keyboard.values,[4,8])
    assert.equal(keyboard.dirty,false)
    await open(tool('jump'))
    await tool('from').fill('4')
    await tool('from').press('Escape')
    await settle(page)
    const cancelled=await state()
    assert(!cancelled.open)
    assert.deepEqual(cancelled.values,[4,8])
    await open(tool('jump'))
    await tool('from').focus()
    await el('play').focus()
    assert(!await tool('jump').evaluate(n=>n.open))
    await open(edit('meterMenu'))
    await edit('beats').fill('3')
    await page.evaluate(()=>window.__nv=[])
    await click(edit('meterOn'))
    await settle(page)
    const meter=await state()
    console.info('MENU_METER '+JSON.stringify({name:trial.name,meter}))
    if(pass){assert.deepEqual(meter.posted,['meterForm']);assert(meter.dirty);assert.equal(meter.meter,'3/4')}
    if(meter.dirty)await click(el('undo'))
    await settle(page)
    const undo=await state()
    assert(!undo.dirty)
    assert.equal(undo.meter,'4/4')
    if(pass)await capture(page,trial,'undo')
    const pressInner=async label=>{
       const jump=tool('jump')
       await open(jump)
       await tool('until').focus()
       const block=label?jump.locator('label').first():jump.locator(':scope > div')
       await block.scrollIntoViewIfNeeded()
       await settle(page)
       const hit=await block.evaluate((node,label)=>{
          const rect=node.getBoundingClientRect()
          let x=rect.left+rect.width/2, y=rect.top+5
          if(label){
             const text=document.createRange()
             text.selectNodeContents(node.firstChild)
             const word=text.getBoundingClientRect()
             x=word.left+word.width/2
             y=word.top+word.height/2
          }
          return {x,y,target:document.elementFromPoint(x,y)===node}
       },label)
       assert(hit.target,JSON.stringify(hit))
       if(trial.touch)await page.touchscreen.tap(hit.x,hit.y)
       else await page.mouse.click(hit.x,hit.y)
       await settle(page)
       const openAfter=await jump.evaluate(n=>n.open)
       const focused=await page.evaluate(()=>document.activeElement?.dataset?.tool||document.activeElement?.nodeName)
       if(pass)assert(openAfter,JSON.stringify({label,focused,hit}))
       return {openAfter,focused,hit}
    }
    const space=await pressInner(false)
    const label=await pressInner(true)
    if(await tool('jump').evaluate(n=>n.open))await tool('from').press('Escape')
    console.info('MENU_TEXT '+JSON.stringify({name:trial.name,space,label}))
    trial.result={wrong,valid,keyboard,cancelled,meter,undo,space,label}
  }
}
const scenarios=[["scorePoint",1,1440],["scorePoint",2,970,{"eighth":true}],["scorePoint",3,390,{"eighth":true}],["scorePoint",4,320],["storm",0,1440,{"mode":"base","pair":0,"single":true,"multi":false,"nudge":0}],["storm",1,1440,{"mode":"change","pair":0,"single":true,"multi":false,"nudge":0}],["storm",2,1440,{"mode":"change","pair":1,"single":true,"multi":true,"nudge":0}],["storm",3,1440,{"mode":"base","pair":1,"single":true,"multi":true,"nudge":0}],["storm",4,1440,{"mode":"base","pair":2,"single":false,"multi":false,"nudge":0}],["storm",5,1440,{"mode":"change","pair":2,"single":false,"multi":false,"nudge":0}],["storm",6,1440,{"mode":"change","pair":3,"single":true,"multi":false,"nudge":1}],["storm",7,1440,{"mode":"base","pair":3,"single":true,"multi":false,"nudge":1}],["storm",8,1440,{"mode":"base","pair":4,"single":true,"multi":true,"nudge":1}],["storm",9,1440,{"mode":"change","pair":4,"single":true,"multi":true,"nudge":1}],["storm",10,1440,{"mode":"change","pair":5,"single":true,"multi":true,"nudge":2}],["storm",11,1440,{"mode":"base","pair":5,"single":true,"multi":true,"nudge":2}],["storm",12,1440,{"mode":"base","pair":6,"single":true,"multi":false,"nudge":2}],["storm",13,1440,{"mode":"change","pair":6,"single":true,"multi":false,"nudge":2}],["storm",14,1440,{"mode":"change","pair":7,"single":false,"multi":false,"nudge":1}],["storm",15,1440,{"mode":"base","pair":7,"single":false,"multi":false,"nudge":1}],["storm",16,1440,{"mode":"base","pair":8,"single":true,"multi":true,"nudge":3}],["storm",17,1440,{"mode":"change","pair":8,"single":true,"multi":true,"nudge":3}],["storm",18,1440,{"mode":"change","pair":9,"single":true,"multi":false,"nudge":3}],["storm",19,1440,{"mode":"base","pair":9,"single":true,"multi":false,"nudge":3}],["storm",20,1440,{"mode":"base","pair":10,"single":true,"multi":false,"nudge":1}],["storm",21,1440,{"mode":"change","pair":10,"single":true,"multi":false,"nudge":1}],["storm",22,1440,{"mode":"change","pair":11,"single":true,"multi":true,"nudge":1}],["storm",23,1440,{"mode":"base","pair":11,"single":true,"multi":true,"nudge":1}],["storm",24,1440,{"mode":"base","pair":12,"single":false,"multi":false,"nudge":2}],["storm",25,1440,{"mode":"change","pair":12,"single":false,"multi":false,"nudge":2}],["storm",26,1440,{"mode":"change","pair":13,"single":true,"multi":false,"nudge":0}],["storm",27,1440,{"mode":"base","pair":13,"single":true,"multi":false,"nudge":0}],["storm",28,1440,{"mode":"base","pair":14,"single":true,"multi":true,"nudge":0}],["storm",29,1440,{"mode":"change","pair":14,"single":true,"multi":true,"nudge":0}],["storm",30,1440,{"mode":"change","pair":15,"single":true,"multi":true,"nudge":3}],["storm",31,1440,{"mode":"base","pair":15,"single":true,"multi":true,"nudge":3}],["storm",32,1440,{"mode":"base","pair":16,"single":true,"multi":false,"nudge":3}],["storm",33,1440,{"mode":"change","pair":16,"single":true,"multi":false,"nudge":3}],["storm",34,1440,{"mode":"change","pair":17,"single":false,"multi":false,"nudge":3}],["storm",35,1440,{"mode":"base","pair":17,"single":false,"multi":false,"nudge":3}],["storm",36,1440,{"mode":"base","pair":18,"single":true,"multi":true,"nudge":2}],["storm",37,1440,{"mode":"change","pair":18,"single":true,"multi":true,"nudge":2}],["storm",38,1440,{"mode":"change","pair":19,"single":true,"multi":false,"nudge":2}],["storm",39,1440,{"mode":"base","pair":19,"single":true,"multi":false,"nudge":2}],["flip",1,1440,{"mode":"change"}],["flip",2,390,{"mode":"change"}],["flip",3,320,{"mode":"change"}],["inspect3",1,1440],["inspect3",3,320],["units2",1,1440],["units2",2,970,{"eighth":true}],["units2",4,390,{"eighth":true}],["units2",5,320],["seq2",0,1440],["loopBoxes",1,1440,{"mode":"change"}],["loopBoxes",1,970,{"mode":"change"}],["loopBoxes",1,390,{"mode":"change"}],["loopBoxes",1,320,{"mode":"change"}],["ruler",0,1440],["nav2",1,1440],["mix3",1,1440],["mix3",2,1440,{"partial":true}],["mix3",3,1440,{"blocked":true}],["mix3",4,1440,{"cancel":true}],["wave2",1,1440],["pick",1,1440],["fine2",2,390],["pick",5,320],["mixSolo",1,1440,{"partial":false}],["mixSolo",4,1440,{"partial":true}],["overlap",1,1440],["recoverStep",1,1440,{"mode":"change","partial":false,"fault":"startup"}],["recoverStep",8,1440,{"mode":"change","partial":true,"fault":"delivery"}],["recoverStep",9,1440,{"mode":"change","partial":false,"fault":"permanent"}],["recoverStep",10,1440,{"mode":"change","partial":false,"fault":"dispatch"}],["menuFlow",1,1440,{"mode":"change"}],["menuFlow",1,390,{"mode":"change"}],["menuFlow",1,320,{"mode":"change"}],["tabBaseline",10,1440,{"navigation":"trip","mode":"change"}],["tabBaseline",11,970,{"navigation":"trip","mode":"change"}],["tabBaseline",12,390,{"navigation":"trip","mode":"change"}],["tabBaseline",13,320,{"navigation":"trip","mode":"change"}],["tabBaseline",15,1440,{"mode":"change","navigation":"pointer"}],["tabBaseline",16,1440,{"navigation":"scoreKeys","mode":"change"}],["attack",0,1440,{"experiment":"fresh","single":true}],["attack",1,1440,{"experiment":"missing-program","single":true}],["attack",2,1440,{"experiment":"missing-processor","single":true}],["idlePick",0,1440,{"mode":"change","single":true,"multi":true,"pair":0,"nudge":0,"idle":"absent"}],["idlePick",1,1440,{"mode":"change","single":true,"multi":true,"pair":1,"nudge":1,"idle":"partial"}],["idlePick",2,1440,{"mode":"change","single":true,"multi":true,"pair":2,"nudge":2,"idle":"complete"}],["idlePick",3,1440,{"mode":"change","single":false,"multi":false,"pair":3,"nudge":3,"idle":"switch"}]]
const verified={"head":"9cd802a6e788288667edd3deef929a7a66814ada","base":"ea024641f0c6434bed861aaf1553ca9dd4054a3f","files":{"dashboard/src/lib/music-player/player.ts":"5a9eaf7e00ce2fd19b7cca574f7fb251c6b9c7f0","dashboard/src/lib/music-player/smf.ts":"25eec977af4866f89775a08f75d370ccfddfdb57","dashboard/src/lib/music-player/song.ts":"56c5dc8d815739d0f783a9f0d0aa998dd22e5b37","lib/server/server_routes_http_routes_music.ml":"35d1282116d8348c54b47920d0fd8fee69782dde","lib/server/server_routes_http_routes_music.mli":"950d082b569e330f114d24bdb72ce25f413742bf","tools/alphatex/bundle-studio-package.mjs":"162b588784b46f68256999b8da1c0f53d38ef120","tools/alphatex/midi-source.mjs":"55715597be295fc2c5f61ebc4d718eea1a11d1aa","tools/alphatex/studio-performance.mjs":"c332201a51f25fc764fd79826617041111f58747","tools/alphatex/studio-web/audio-editor.mjs":"3b6e94d40f50a842de28a1f09332d4d5a85fb0b6","tools/alphatex/studio-web/note-edits.mjs":"db8faca72d2a69ee516349fc2d31937f5c6a95a5","tools/alphatex/studio-web/note-index.mjs":"4ca1a039e7cd25725b47b9dfcef41af804f804a0","tools/alphatex/studio-web/piano-roll.mjs":"d73de9aac0514a943ef1730a3a424af560cb28fe","tools/alphatex/studio-web/playback-worker.mjs":"661d75e20c3a3268be0ea99f502feecd46bc5f6e","tools/alphatex/studio-web/playback.mjs":"a551c08ed111a1173d19dd022400694ebd300e3f","tools/alphatex/studio-web/roll-readout.css":"2c45d38d1a6b1566c7afec044a22232f15ea3b89","tools/alphatex/studio-web/roll-readout.mjs":"217c31df370f26f6b510c85fe98a58dce95cd2fe","tools/alphatex/studio-web/score-tools.mjs":"eae0f8f196f64fd633ef4bb9efa0b036d64c6cbf","tools/alphatex/studio-web/studio.css":"e5ab3de4cae371cc90cdf18614730cf8a3da5548","tools/alphatex/studio-web/studio.mjs":"3d1ad77bb77e5b1b723ea8c4d6ca7f1be2987c41","tools/alphatex/studio-web/track-panel.mjs":"121b21669d2a50319808ba79783b1038e87b902d","tools/alphatex/studio-web/menu-place.mjs":"63545c8830e3828cd04cd1e5a73ea3716cce780b","tools/alphatex/studio-web/score-workspace.mjs":"1cfbb9ec9b3b05965fd767d4d5277c17621f9b5c","tools/alphatex/studio-web/studio-labels.mjs":"69735a23d1bada23ea9f1fd3724cc604fa9d23b3","dashboard/src/lib/music-player/instruments.ts":"0de1768b3193e1b985e80e07a0416019eda74253","dashboard/src/workspaces/runtime/music-studio.ts":"b63ad835efbca1b8135beb67c40b7a4f2a6161e7","tools/alphatex/studio-web/score-edit-bar.mjs":"44e7a431017fe11341f02c4904dff87b1df16ba8","tools/alphatex/studio-web/score-engraving.mjs":"12d407a6717c87a9797d1ec34a5b7c6af00e6d91","tools/alphatex/studio-web/score-layout.mjs":"c95c855ca2b6d9a08a3068a7879a015b2acff23c","tools/alphatex/studio-web/take-buttons.mjs":"36469fd56a1d52975c26c1fbf4966b43d256f954","tools/alphatex/studio-web/bar-takes.mjs":"0a37fd445d7ce1050e0beeb0cf72084cf4419bcb","tools/alphatex/studio-web/score-surface.mjs":"b7cf878a0c30c202cb769eac899ab94cc6cc079b","tools/alphatex/studio-web/score-tools.css":"8a6d1a978b0ff0f4507f08bc35e86d6b759d2898","tools/alphatex/studio-web/context-menu.mjs":"25cbda6620d3dc6a5b26a0d2fe5256345e929086","tools/alphatex/studio-web/context-menu.css":"b78637fd55cb2f95a3e364f8fb313e1b2bfb8b12","tools/alphatex/studio-web/score-surface.css":"875a36559ea691bb23c2f7fb7bc470ed5563747b","tools/alphatex/studio-web/studio-manual.mjs":"5dd0e69bc54e72c5478f96e9987128c212fe2c24","dashboard/package.json":"7db14d8d40a0a8542b0a6d35c1121a12fb15622d","dashboard/pnpm-lock.yaml":"a13e458816326938469bd49c73f6348e2e1009bb","dashboard/src/lib/music-player/worklet.ts":"bc3074a1d228a914d553f311a127920059b2319a","dashboard/src/lib/music-player/core.ts":"ad0822bda4e04a63fab81c275f23d9fc928cbb7b","tools/alphatex/studio-web/tool-choice.mjs":"6d3e0fc4e2ff1cef0662505bc01e034817d87e03","tools/alphatex/studio-web/tool-choice.css":"15c8aa2a26e13c3a06bc7e8464eac305490345d6","tools/alphatex/studio-web/bar-clip.mjs":"b76d1c354fb16dbf1b042b3a7926e78c84e5f35a","tools/alphatex/studio-web/gp-command-list.mjs":"6a3e519fbce6c9336222afd4671be3a907b821b0","tools/alphatex/studio-web/gp-command-palette.mjs":"4f31fcda9469a32a1ab2eab42dad167e3912d835","tools/alphatex/studio-web/gp-editor.mjs":"f823075129987c8e9ece6a93c8b030a9f20e244d","tools/alphatex/studio-web/gp-entry.mjs":"4971b75fd90dd03e17c263b1c4943cb77d664ee2","tools/alphatex/studio-web/gp-repeat-beat.mjs":"fadd8221d93c853509b46b462d968bc5196bf34c","tools/alphatex/studio-web/midi-transcription.mjs":"727561ecb2c4a399d680c297f7af7b81215ff106","tools/alphatex/studio-web/note-beats.mjs":"62c7812ffa95d27ebf2312cfaca4c43a3657f9fe","tools/alphatex/studio-web/note-joins.mjs":"cb43a07e329fb156b3443cc81a777f0558c8af13","tools/alphatex/studio-web/score-bars.mjs":"fda9d8b7ae08a0931683673932f88559ee08b6e9","tools/alphatex/studio-web/score-draft.mjs":"c5acb8414ea8d74439eb2798f0a79d7ba3ec6d3b","tools/alphatex/studio-web/score-fingering.mjs":"a28c4e51356ef168ccd02a9384da165f184f0ed5","dashboard/e2e/theme-music-canvases.mjs":"3409da6271b3843875686246c12b401fb93fc2b7","dashboard/e2e/studio-gesture.mjs":"7becf5c8d2b8599f254878bbb3ad9e1fb574fac0"},"prs":[64813,64834,64857,64843,64850,64864,64855,64871,64868,64872,64878,64885,64886,64889,64905,64911,64916,64895,64947,64958,64940,64969,64987,64988,65024,64998,65038,65050,65049,65079,65115,65116,65142,65151,65170,65190,65223,65772,65766,65804,65856]}

tests.tabBaseline=tests.scorePoint
tests.idlePick=tests.storm
export async function trialPage(page,app,trial){
  await tests[trial.test].trialPage(page,app,trial)
  if(['ruler','seq2'].includes(trial.test)){
    const worker=await page.evaluate(()=>window.__mix)
    assert(worker.posts.length>0&&worker.deliveries.some(m=>m.bytes>0),'Expected a completed MIDI worker request')
  }
}
export async function benchmark(directory,run,engine){
  for(const [name,blob] of Object.entries(verified.files)){
    const bytes=await readFile(new URL('../../'+name,import.meta.url))
    assert.equal(execFileSync('git',['hash-object','--stdin'],{input:bytes,encoding:'utf8'}).trim(),blob)
  }
  console.info('DAW_INPUTS '+JSON.stringify(verified))
  const out=await mkdtemp(join(tmpdir(),'daw-release-'))
  try{
    execFileSync('pnpm',['install','--frozen-lockfile'],{cwd:root,stdio:'inherit'})
    const builds=await bundle(await versions())
    const {studioCommand}=await import('../../tools/alphatex/studio-command.mjs')
    const errors=[]
    const models=[["android",{"agent":"Mozilla/5.0 (Android 16; Mobile; rv:162.0) Gecko/162.0 Firefox/162.0","expectDevice":true}],["fixed",{"agent":"Mozilla/5.0 (X11; Linux x86_64; rv:164.0) Gecko/20100101 Firefox/164.0","expectDevice":true}],["issue",{"agent":"Mozilla/5.0 (X11; Ubuntu; Linux x86_64; rv:162.0) Gecko/20100101 Firefox/162.0","expectDevice":false}],["other",{"agent":"Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/162.0.0.0 Safari/537.36","expectDevice":true}]]
    const extra=engine==='chromium'?models.map(([id,opt])=>['timingDevice',1,1440,{...opt,id}]):[]
    for(const [step,[test,n,width,options={}]] of [...scenarios,...extra].entries()){
      const work=await mkdtemp(join(tmpdir(),'daw-smoke-'))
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

      const touch=width<650
      const height=({320:568,390:844,970:760,1440:900})[width]
      const viewport={width,height}
      const name=[test,n,width].join('-')+(options.id?'-'+options.id:'')
      const bytes=(test==='storm'||test==='idlePick')?tests.storm.example(options.single,options.multi):test==='attack'&&options.single?tests.storm.example(true):tests[test].example((test==='mix3'||test==='mixSolo'||test==='recoverStep')?(options.partial?60:0):(test==='units2'||test==='scorePoint'||test==='tabBaseline')?!!options.eighth:undefined)
      const trial={n,directory,name,mode:'change',test,touch,expectAudio:!touch&&test!=='wave2'&&test!=='loopBoxes'&&test!=='flip',viewport,assets:builds[options.mode??'change'],bytes,command,calls,...options}
      try{
        let limit
        try {
          await Promise.race([run(trial),new Promise((_,reject)=>{
            limit=setTimeout(()=>reject(new Error("Timed out in "+name)),85000)
          })])
        }finally{clearTimeout(limit)}
        const row={name,test,step,n,mode:trial.mode,width,calls,...trial.result}
        await appendFile(join(directory,'daw.jsonl'),JSON.stringify(row)+'\n')
        console.info((trial.id?'UA_RESULT ':'DAW_RESULT ')+JSON.stringify(row))
      }catch(error){errors.push(name);console.error('DAW_FAILED',name,error)}
      finally{await rm(work,{recursive:true,force:true})}
    }
    assert.deepEqual(errors,[])
  }finally{await rm(out,{recursive:true,force:true})}
}
