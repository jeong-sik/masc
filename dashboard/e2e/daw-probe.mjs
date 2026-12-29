let outputMode='default'
const pactl=(...args)=>execFileSync('pactl',args,{encoding:'utf8'}).trim()
async function chooseOutput(control) {
  assert.equal(process.env.RUNNER_ENVIRONMENT,'github-hosted')
  assert.equal(process.env.PULSE_SINK,'StudioCI')
  const type=control==='short'?'short':'default'
  if(type!==outputMode){
    const module=pactl('list','short','modules').split('\n').find(s=>s.includes('module-null-sink')&&s.includes('sink_name=StudioCI'))
    assert(module,'own module missing')
    const id=module.split(/\s+/)[0]
    assert(/^\d+$/.test(id))
    pactl('unload-module',id)
    pactl('load-module','module-null-sink','sink_name=StudioCI','channels=2','rate=48000','norewinds='+(type==='short'?'1':'0'))
    pactl('set-default-sink','StudioCI')
    outputMode=type
  }
  const finish=control==='active-output'?await playSilence():null
  console.info('PULSE_CONTROL',control,outputMode,pactl('list','short','modules').split('\n').filter(s=>s.includes('sink_name=StudioCI')).join(','))
  return async ()=>{
    try {
     console.info('PULSE_RESULT',control,JSON.stringify(pactl('list','sinks').split('\n').filter(s=>/Latency|Name: |State: /.test(s)).map(v=>v.trim())))
    } finally {await finish?.()}
  }
}
import {spawn} from 'node:child_process'
import {once} from 'node:events'
async function playSilence() {
  assert.equal(process.env.RUNNER_ENVIRONMENT,'github-hosted')
  assert.equal(process.env.PULSE_SINK,'StudioCI')
  const pacat=spawn('pacat',['--playback','--raw','--format=s16le','--rate=48000','--channels=2','--latency-msec=20','--device=StudioCI','/dev/zero'],{stdio:['ignore','ignore','inherit']})
  const end=once(pacat,'close')
  await once(pacat,'spawn')
  return async ()=>{
    if(pacat.exitCode!==null||pacat.signalCode) throw Error('The silent PulseAudio control stopped unexpectedly')
    try { execFileSync('pactl',['list','short','sink-inputs'],{stdio:'inherit'}) }
    finally { pacat.kill('SIGTERM');await end }
  }
}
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
  await el('tracks').locator('.ms-track-row').nth(11).waitFor({state:'attached',timeout:60000})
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

async function traceWorkers(page, url, trial) {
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

export async function controls(page,url,trial){
 if(['mix3','mixSolo','recoverStep'].includes(trial.test)){
  await page.addInitScript(()=>{
   const history=window.__deviceCalls=[]
   const proto=window.AudioContext.prototype
   for(const op of ['resume','suspend']){
    const original=proto[op]
    proto[op]=function(...args){
      const row={op,state:this.state,start:performance.now(),initial:this.currentTime,base:this.baseLatency,output:this.outputLatency}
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

const tests={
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
})()
}
const scenarios=[["mix3",5,1440,{"control":"idle"}],["mix3",6,1440,{"control":"active-output"}],["mix3",7,1440,{"control":"short"}],["mix3",8,1440,{"control":"short"}],["mix3",9,1440,{"control":"active-output"}],["mix3",10,1440,{"control":"idle"}],["mix3",11,1440,{"control":"idle"}],["mix3",12,1440,{"control":"short"}],["mix3",13,1440,{"control":"active-output"}]]
const verified={"head":"0f912ae0951d035a25f68613815177f5f7467a66","files":{"dashboard/src/lib/music-player/player.ts":"be4d983959b296cc8a7d4963d149844606d07d8b","dashboard/src/lib/music-player/smf.ts":"25eec977af4866f89775a08f75d370ccfddfdb57","dashboard/src/lib/music-player/song.ts":"56c5dc8d815739d0f783a9f0d0aa998dd22e5b37","lib/server/server_routes_http_routes_music.ml":"3858c4c3891705f53e35b779edd0d0e46f8a7616","lib/server/server_routes_http_routes_music.mli":"950d082b569e330f114d24bdb72ce25f413742bf","tools/alphatex/bundle-studio-package.mjs":"162b588784b46f68256999b8da1c0f53d38ef120","tools/alphatex/midi-source.mjs":"55715597be295fc2c5f61ebc4d718eea1a11d1aa","tools/alphatex/studio-performance.mjs":"cd1acdf60989e83302b175a40ea16e1cf7bf726a","tools/alphatex/studio-web/audio-editor.mjs":"3b6e94d40f50a842de28a1f09332d4d5a85fb0b6","tools/alphatex/studio-web/note-edits.mjs":"27872f181dbf3a5303a93f78946bbcbd8f88b3d2","tools/alphatex/studio-web/note-index.mjs":"ed5584d388da4da0b54271250c5866db0fc108d2","tools/alphatex/studio-web/piano-roll.mjs":"162def0b864a115787845a9f3bd6837e3243610c","tools/alphatex/studio-web/playback-worker.mjs":"661d75e20c3a3268be0ea99f502feecd46bc5f6e","tools/alphatex/studio-web/playback.mjs":"6c94afbfb05690e32c90ed41169ef851b9e9b133","tools/alphatex/studio-web/roll-readout.css":"b6dc708c8dc4065b55bb21887e79a64e9fa078de","tools/alphatex/studio-web/roll-readout.mjs":"cbb70f86096b33533c5523e9894b7dc3b1f1619b","tools/alphatex/studio-web/score-tools.mjs":"0b612777bdf0a035331de7124bd6eaf5d27aa638","tools/alphatex/studio-web/studio.css":"3156d1c2baa7c22655c8b3a43bf9c478abab4426","tools/alphatex/studio-web/studio.mjs":"b51c6257a3168e0641f25e0730c3d7aa432fca9e","tools/alphatex/studio-web/track-panel.mjs":"121b21669d2a50319808ba79783b1038e87b902d"},"prs":[64813,64834,64857,64843,64850,64864,64855,64871,64868,64872,64878,64885,64886,64889,64905],"base":"7fb082ec901e80b5d2b168db0f28997e55640a60"}

export async function trialPage(page,app,trial){
  await tests[trial.test].trialPage(page,app,trial)
  if(['ruler','seq2'].includes(trial.test)){
    const worker=await page.evaluate(()=>window.__mix)
    assert(worker.posts.length>0&&worker.deliveries.some(m=>m.bytes>0),'Expected a completed MIDI worker request')
  }
}
export async function benchmark(directory,run){
  for(const [name,blob] of Object.entries(verified.files)){
    const bytes=await readFile(new URL('../../'+name,import.meta.url))
    assert.equal(execFileSync('git',['hash-object','--stdin'],{input:bytes,encoding:'utf8'}).trim(),blob)
  }
  console.info('DAW_INPUTS '+JSON.stringify(verified))
  const out=await mkdtemp(join(tmpdir(),'daw-release-'))
  try{
    execFileSync('pnpm',['install','--frozen-lockfile'],{cwd:root,stdio:'inherit'})
    execFileSync(process.execPath,[fileURLToPath(new URL('bundle-studio-package.mjs',root)),out],{cwd:root,stdio:'inherit'})
    const assets={}
    for(const file of ['studio.css','studio.mjs','playback-worker.mjs'])assets[file]=await readFile(join(out,file))
    console.info('STUDIO_FILES',Object.entries(assets).map(([file,bytes])=>[file,bytes.length]))
    const {studioCommand}=await import('../../tools/alphatex/studio-command.mjs')
    const errors=[]
    const runlist=scenarios.slice()
    for(const [step,[test,n,width,options={}]] of runlist.entries()){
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
      const name=[test,n,width].join('-')
      const bytes=tests[test].example(test==='mix3'?(options.partial?60:0):test==='units2'?!!options.eighth:undefined)
      const trial={n,directory,name,mode:'change',test,touch,expectAudio:!touch&&test!=='wave2',viewport,assets,bytes,command,calls,...options}
      const finishAudio=await chooseOutput(options.control)
      try{
        await run(trial)
        const row={name,test,step,n,mode:'change',control:options.control,width,calls,...trial.result}
        await appendFile(join(directory,'daw.jsonl'),JSON.stringify(row)+'\n')
        console.info('DAW_RESULT '+JSON.stringify(row))
      }catch(error){errors.push(name);console.error('DAW_FAILED',name,error)}
      finally{await finishAudio?.();await rm(work,{recursive:true,force:true})}
    }
    assert.deepEqual(errors,[])
  }finally{await rm(out,{recursive:true,force:true})}
}
