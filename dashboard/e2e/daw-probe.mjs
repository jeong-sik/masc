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
  await el('tracks').locator('.ms-track-row').nth(0).waitFor({state:'attached',timeout:60000})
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

export async function controls(page,url,trial){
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
 await installPhases(page)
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

import ts from 'typescript'
async function timeSectors(root){
 const wanted={
  'studio': 'pick markRange pickAll soundAt previewNote pickUnder updateProposalPanel markPickedBars pickedSpan drawRoll drawInspector drawNotation writtenLength drawScore onset onPort applyChanges keptNotation changeNotes setNotes changeBy editFromRoll applyDraft refreshSound inKeyToTheEnd takeStep render updateArrangement keepPicked showView drawSound drawSoundText showSaveState updateTime stepTo',
  'piano-roll':'metrics paint redraw visibleNotes nameDrums sameLane paintLaneNotes paintLane paintRows draw drawLoop selectRange drawSelection position paintRuler refresh resize',
  'roll-readout':'show selection label',
  'score-draft':'keptNotation editList sourceEditsFor stringsFor',
  'score-bars':'writtenEnd selectionSpan',
  'note-index':'notesFor noteById noteCandidates positionsOf boundsOf replaceNoteValues',
  'note-edits':'shifted',
  'score-tools':'update draw'
 }
 for(const [file,items] of Object.entries(wanted)){
   const path=join(root,'studio-web',file+'.mjs')
   const body=await readFile(path,'utf8')
   const tree=ts.createSourceFile(path,body,ts.ScriptTarget.ESNext,true,ts.ScriptKind.JS)
   const spans=[]
   function walk(n){
     if((ts.isFunctionDeclaration(n)||ts.isMethodDeclaration(n)||ts.isArrowFunction(n))&&n.body&&ts.isBlock(n.body)&&!n.asteriskToken){
       const name=n.name?.getText(tree)??(ts.isVariableDeclaration(n.parent)?n.parent.name.getText(tree):null)
       if(name&&items.split(' ').includes(name)){
         const tag=[file,name,tree.getLineAndCharacterOfPosition(n.getStart()).line+1].join('/')
         spans.push([n.body.getStart()+1,'\nconst __closeMeasuredWindow=globalThis.__beginDawPhase?.('+JSON.stringify(tag)+');try{\n'])
         spans.push([n.body.end-1,'\n}finally{__closeMeasuredWindow?.()}\n'])
       }
     }
     ts.forEachChild(n,walk)
   }
   walk(tree)
   let out=body
   for(const [i,x] of spans.sort(([i],[j])=>j-i))out=out.slice(0,i)+x+out.slice(i)
   if(spans.length)await writeFile(path,out)
   console.info("DAW_PHASES "+JSON.stringify([file,spans.length/2]))
 }
}

async function installPhases(page){
 await page.addInitScript(()=>{
   const events=window.__dawEvents=[]
   let current
   window.__beginDawPhase=tag=>{
     if(!current)return
     const ctx=current
     const start=performance.now()
     const path=[...ctx.stack,tag].join('|')
     ctx.stack.push(tag)
     return ()=>{
       const end=performance.now()
       ctx.stack.pop()
       const name=ctx.stack.at(-1)||'top'
       const m=ctx.own[tag]??=[0,0]
       m[0]++
       m[1]+=end-start
       if(end>start)(ctx.measures??=[]).push([name,tag,start-ctx.start,end-ctx.start])
     }
   }
   const mark=(proto,method,source)=>{
     const original=proto[method]
     if(!original)return
     proto[method]=function(...args){
       if(!current)return Reflect.apply(original,this,args)
       const which=source?method+':'+(this.getAttribute('data-el')||this.classList[0]||this.nodeName):method
       const done=window.__beginDawPhase(which)
       try{return Reflect.apply(original,this,args)}finally{done?.()}
     }
   }
   mark(Element.prototype,'getBoundingClientRect',true)
   mark(HTMLElement.prototype,'focus',true)
   mark(AudioContext.prototype,'resume',false)
   for(const method of ['fillText','getTransform','measureText','clearRect','clip','drawImage','strokeRect','setTransform'])
      mark(CanvasRenderingContext2D.prototype,method,false)
   const seen=window.__allInput=[]
   if(PerformanceObserver.supportedEntryTypes.includes('event')){
     window.__observer = new PerformanceObserver(list=>{
       for(const item of list.getEntries())if(item.name==='pointerup'&&item.target?.closest?.('.ms-roll'))seen.push({duration:item.duration,began:item.startTime,process:item.processingStart,done:item.processingEnd})
     })
     window.__observer.observe({type:'event',durationThreshold:16})
   }
   for(const type of ['pointerdown','pointerup']){
     window.addEventListener(type,e=>{
       if(e.target.tagName!=='CANVAS'||!e.target.closest('.ms-roll'))return
       const frame=current={type,own:{},stack:[],start:performance.now(),number:events.length}
       frame.stamp=e.timeStamp
       performance.mark('trace-'+type+'-'+frame.number+'-start')
       events.push(frame)
       requestAnimationFrame(()=>{
         frame.next=performance.now()-frame.start
         setTimeout(()=>{frame.task=performance.now()-frame.start},0)
         requestAnimationFrame(()=>{frame.later=performance.now()-frame.start})
       })
     },true)
     window.addEventListener(type,e=>{
       if(!current)return
       current.end=performance.now()-current.start
       performance.mark('trace-'+type+'-'+current.number+'-end')
       current=undefined
     })
   }
 })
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
    await timeSectors(prior)
    const builds={}
    const file=join(prior,'studio-web','piano-roll.mjs'),idx=join(prior,'studio-web','note-index.mjs')
    const orig=(await readFile(file,'utf8')).replace('if (ended?.change) {','if (ended?.change && restore) {')
       .replace('if (start.change && state === before) redraw()','if (start.change && state === before) {redraw();showSelection()}')
    const index=await readFile(idx,'utf8')
    const original="    let low = 127,\n      high = 0,\n      start = Infinity,\n      end = 0\n    for (const n of track.notes) {\n      low = Math.min(low, n.pitch)\n      high = Math.max(high, n.pitch)\n      start = Math.min(start, n.tick)\n      end = Math.max(end, n.tick + n.duration)\n    }\n"
    const indexed=index.replace('before.tick !== after.tick || before.duration !== after.duration','before.pitch!==after.pitch||before.tick !== after.tick || before.duration !== after.duration').replace('let latest = 0','let latest=0,low=127,high=0,start=Infinity,end=0')
      .replace('const { tick, duration } = notes[i]','const { tick, duration, pitch } = notes[i];low=Math.min(low,pitch);high=Math.max(high,pitch);start=Math.min(start,tick);end=Math.max(end,tick+duration)')
      .replace('const edges = { releases, attacks, latest }','const edges = {releases,attacks,latest,low,high,start,end}')+'\nexport const pitchBoundaries = notes => boundsOf(notes)\n'
    for(const [mode,folder] of Object.entries({inline:prior,compare:prior,integrated:prior,packed:prior})){
      let body=orig,part=original
      if(mode==='compare') part="    let low = 127, high = 0, start = Infinity, end = 0\n    for (const {tick,pitch,duration} of track.notes) {\n      if(pitch<low)low=pitch\n      if(pitch>high)high=pitch\n      if(tick<start)start=tick\n      if(tick+duration>end)end=tick+duration\n    }\n"
      if(mode==='packed'){
        part="    const notes=track.notes\n    if(!row.buffer||row.buffer.length!==notes.length*3){row.buffer=new Float64Array(notes.length*3);row.layoutInput=null}\n    const buffer=row.buffer, previous=row.layoutInput\n    let low=127,high=0,start=Infinity,end=0\n    for(let i=0,j=0;i<notes.length;i++,j+=3){\n      const n=notes[i]\n      if(!previous||previous[i]!==n){\n        buffer[j]=n.pitch\n        buffer[j+1]=n.tick\n        buffer[j+2]=n.duration\n      }\n      low=Math.min(low,buffer[j])\n      high=Math.max(high,buffer[j])\n      start=Math.min(start,buffer[j+1])\n      end=Math.max(end,buffer[j+1]+buffer[j+2])\n    }\n    row.layoutInput=notes\n"
        body=body.replace("  // When even the shortest marks cannot fit side by side, keep one\n  // overlapping span per pixel row. An edit can move a note backwards\n  // in time, so check both ends before joining. Never fill a gap.\n  const minWidth = 1.5\n  const spans = notes.length * minWidth > width ? new Map() : null\n  for (const n of notes) {\n    const y = Math.round(height - 7 - (high === low ? 0.5 : (n.pitch - low) / (high - low)) * (height - 15))\n    const x = n.tick * scale\n    const size = Math.max(minWidth, n.duration * scale - 0.6)\n    if (!spans) {\n      ctx.fillRect(x, y, size, 2)\n      continue\n    }\n","  // When even the shortest marks cannot fit side by side, keep one\n  // overlapping span per pixel row. An edit can move a note backwards\n  // in time, so check both ends before joining. Never fill a gap.\n  const minWidth = 1.5\n  const spans = notes.length / 3 * minWidth > width ? new Map() : null\n  for (let j=0;j<notes.length;j+=3) {\n    const y = Math.round(height - 7 - (high === low ? 0.5 : (notes[j] - low) / (high - low)) * (height - 15))\n    const x = notes[j+1] * scale\n    const size = Math.max(minWidth, notes[j+2] * scale - 0.6)\n    if (!spans) {\n      ctx.fillRect(x, y, size, 2)\n      continue\n    }\n").replace('paintLaneNotes(result, track.notes, scale','paintLaneNotes(result, buffer, scale')
        assert(body.includes('notes.length / 3 * minWidth'))
      }
      if(mode==='integrated'){
        part='    const {low,high,start,end}=pitchBoundaries(track.notes)\n'
        body="import {pitchBoundaries} from './note-index.mjs'\n"+body
      }
      const block="    const closeEdges=globalThis.__beginDawPhase?.('edges')\n"+part+"    closeEdges?.()\n"
      assert(body.includes(original))
      await writeFile(file,body.replace(original,block))
      await writeFile(idx,mode==='integrated'?indexed:index)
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
storm:(()=>{
function midiExample() {
  const tracks = Array.from({ length: 1 }, (_, channel) => {
    const pitch = channel === 9 ? 38 : 60 + channel
    const title = channel === 0 ? 'Keys' : channel === 9 ? 'Drums' : 'Part ' + (channel + 1)
    const events = [{ kind:'meta', tick:0, type:3, data:[...new TextEncoder().encode(title)] }]
    for(let event=0; event<24576; event++){
      const tick=event*240
      events.push({kind:'channel',tick,bytes:[0x90+channel,pitch,90]},
        {kind:'channel',tick:tick+120,bytes:[0x80+channel,pitch,0]})
    }
    events.push({ kind:'meta', tick:24576*240, type:0x2f, data:[] })
    return events
  })
  return Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, {ppq:480})))
}


async function startTrace(page,trial){
  if(trial.pair!==1)return async()=>{}
  const session=await page.context().newCDPSession(page)
  const trace=[]
  const complete=Promise.withResolvers()
  const wanted=new Set(['UpdateLayoutTree','Layout','PrePaint','Layerize','Paint','RasterTask','HitTest','RunTask','EventDispatch','GCEvent','MinorGC','MajorGC','UpdateLayerTree','Commit','FunctionCall','FireAnimationFrame','AnimationFrame::Presentation','ScheduleStyleRecalculation','UpdateCounters'])
  session.on('Tracing.dataCollected',({value})=>{
     for(const item of value)if(wanted.has(item.name)||item.name.startsWith('trace-pointerup-'))trace.push({thread:item.pid+'-'+item.tid,name:item.name,ts:item.ts,dur:item.dur??0,event:item.args?.data?.type})
  })
  session.once('Tracing.tracingComplete',()=>complete.resolve())
  await session.send('Tracing.start',{transferMode:'ReportEvents',categories:'devtools.timeline,blink.user_timing,disabled-by-default-devtools.timeline.frame'})
  return async()=>{
    await session.send('Tracing.end')
    await complete.promise
    await session.detach()
    const marks=trace.filter(o=>o.name.startsWith('trace-pointerup-')&&o.name.endsWith('start'))
    for(const entry of marks){
      const stop=trace.find(o=>o.name===entry.name.replace(/start$/,'end'))
      const after=trace.filter(o=>o.ts>=entry.ts&&o.ts<entry.ts+45000&&o.thread===entry.thread&&o.dur>=20)
      const times={}
      for(const r of after){
        const row=times[r.name]??=[0,0,0,0]
        row[0]++
        row[1]+=r.dur
        if(stop&&r.ts<stop.ts)row[2]+=r.dur
        row[3]=Math.max(row[3],r.dur)
      }
      console.info('BROWSER_PAINT '+JSON.stringify({name:trial.name,key:entry.name,drop:stop?.ts-entry.ts,times}))
    }
  }
}

async function trialPage(page,app,trial) {
 const start=Date.now()
 const {el,canvas}=await renderMidi(page,app,trial)
 const openMs=Date.now()-start
 const mute=el('tracks').locator('[data-mix="mute"]').first()
 if(trial.muted){
   await mute.click()
   assert.equal(await mute.getAttribute('aria-pressed'),'true')
   await canvas.scrollIntoViewIfNeeded()
   await settle(page)
 }
 const p=await points(canvas)
 const complete=await startTrace(page,trial)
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
   await page.mouse.up()
   await settle(page)
   samples.push(await stop())
   assert.equal(await note('pitch'),direction===1?63:60)
   assert.equal(await note('tick'),direction===1?0.25:0)
 }
 const after=await idle()
 await complete()
 console.info('ALL_INPUT '+JSON.stringify({name:trial.name,rows:await page.evaluate(()=>window.__allInput)}))
 assert.equal(samples.length,12)
 for(const s of samples){
    assert.equal(s.dispatch.pointerdown.length,1)
    assert.equal(s.dispatch.pointerup.length,1)
    assert(s.dispatch.pointermove.length>0&&s.gaps.length>0)
 }
 const events=await page.evaluate(()=>window.__dawEvents)
 for(const event of events)console.info("POINTER_PHASE "+JSON.stringify({name:trial.name,muted:trial.muted,...event}))
 assert.equal(events.length,24)
 if(trial.muted){
   await mute.click()
   assert.equal(await mute.getAttribute('aria-pressed'),'false')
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
 const last=await download(page,el,'export')
 const notes=readNotes(last)
 assert.equal(notes.length,24576)
 assert.deepEqual(notes.slice(0,2).map(v=>[v.pitch,v.start,v.duration,v.velocity]),[[60,0,120,90],[60,240,120,90]])
 if(trial.n<2)await capture(page,trial,'dense')
 const proof=null
 trial.result={openMs,p,samples,edits,pair:trial.pair,resting,after,exported:notes.length}
}

return {example:midiExample,trialPage}
})(),
}
const scenarios=[["storm",0,1440,{"mode":"inline","muted":false,"expectAudio":true,"pair":0}],["storm",1,1440,{"mode":"compare","muted":false,"expectAudio":true,"pair":0}],["storm",2,1440,{"mode":"integrated","muted":false,"expectAudio":true,"pair":0}],["storm",3,1440,{"mode":"packed","muted":false,"expectAudio":true,"pair":0}],["storm",4,1440,{"mode":"packed","muted":false,"expectAudio":true,"pair":1}],["storm",5,1440,{"mode":"integrated","muted":false,"expectAudio":true,"pair":1}],["storm",6,1440,{"mode":"compare","muted":false,"expectAudio":true,"pair":1}],["storm",7,1440,{"mode":"inline","muted":false,"expectAudio":true,"pair":1}],["storm",8,1440,{"mode":"integrated","muted":false,"expectAudio":true,"pair":2}],["storm",9,1440,{"mode":"inline","muted":false,"expectAudio":true,"pair":2}],["storm",10,1440,{"mode":"packed","muted":false,"expectAudio":true,"pair":2}],["storm",11,1440,{"mode":"compare","muted":false,"expectAudio":true,"pair":2}]]
const verified={"head":"9f5a3ce1d8953162479c44774d45fcf0025fe8da","base":"9f5a3ce1d8953162479c44774d45fcf0025fe8da","files":{"dashboard/src/lib/music-player/player.ts":"5a9eaf7e00ce2fd19b7cca574f7fb251c6b9c7f0","dashboard/src/lib/music-player/smf.ts":"25eec977af4866f89775a08f75d370ccfddfdb57","dashboard/src/lib/music-player/song.ts":"56c5dc8d815739d0f783a9f0d0aa998dd22e5b37","lib/server/server_routes_http_routes_music.ml":"35d1282116d8348c54b47920d0fd8fee69782dde","lib/server/server_routes_http_routes_music.mli":"950d082b569e330f114d24bdb72ce25f413742bf","tools/alphatex/bundle-studio-package.mjs":"162b588784b46f68256999b8da1c0f53d38ef120","tools/alphatex/midi-source.mjs":"55715597be295fc2c5f61ebc4d718eea1a11d1aa","tools/alphatex/studio-performance.mjs":"c332201a51f25fc764fd79826617041111f58747","tools/alphatex/studio-web/audio-editor.mjs":"3b6e94d40f50a842de28a1f09332d4d5a85fb0b6","tools/alphatex/studio-web/note-edits.mjs":"db8faca72d2a69ee516349fc2d31937f5c6a95a5","tools/alphatex/studio-web/note-index.mjs":"0922781221faa83af09bff857101d7d3f791a3be","tools/alphatex/studio-web/piano-roll.mjs":"bb8b82eb59cbcf275527b963cb1642df49f67124","tools/alphatex/studio-web/playback-worker.mjs":"661d75e20c3a3268be0ea99f502feecd46bc5f6e","tools/alphatex/studio-web/playback.mjs":"a551c08ed111a1173d19dd022400694ebd300e3f","tools/alphatex/studio-web/roll-readout.css":"2c45d38d1a6b1566c7afec044a22232f15ea3b89","tools/alphatex/studio-web/roll-readout.mjs":"217c31df370f26f6b510c85fe98a58dce95cd2fe","tools/alphatex/studio-web/score-tools.mjs":"eae0f8f196f64fd633ef4bb9efa0b036d64c6cbf","tools/alphatex/studio-web/studio.css":"e5ab3de4cae371cc90cdf18614730cf8a3da5548","tools/alphatex/studio-web/studio.mjs":"503b8d92b718c6eebf7ce74dbf07eeb8ba7b3ea8","tools/alphatex/studio-web/track-panel.mjs":"121b21669d2a50319808ba79783b1038e87b902d","tools/alphatex/studio-web/menu-place.mjs":"63545c8830e3828cd04cd1e5a73ea3716cce780b","tools/alphatex/studio-web/score-workspace.mjs":"1cfbb9ec9b3b05965fd767d4d5277c17621f9b5c","tools/alphatex/studio-web/studio-labels.mjs":"69735a23d1bada23ea9f1fd3724cc604fa9d23b3","dashboard/src/lib/music-player/instruments.ts":"0de1768b3193e1b985e80e07a0416019eda74253","dashboard/src/workspaces/runtime/music-studio.ts":"b63ad835efbca1b8135beb67c40b7a4f2a6161e7","tools/alphatex/studio-web/score-edit-bar.mjs":"44e7a431017fe11341f02c4904dff87b1df16ba8","tools/alphatex/studio-web/score-engraving.mjs":"12d407a6717c87a9797d1ec34a5b7c6af00e6d91","tools/alphatex/studio-web/score-layout.mjs":"c95c855ca2b6d9a08a3068a7879a015b2acff23c","tools/alphatex/studio-web/take-buttons.mjs":"36469fd56a1d52975c26c1fbf4966b43d256f954","tools/alphatex/studio-web/bar-takes.mjs":"0a37fd445d7ce1050e0beeb0cf72084cf4419bcb","tools/alphatex/studio-web/score-surface.mjs":"b7cf878a0c30c202cb769eac899ab94cc6cc079b","tools/alphatex/studio-web/score-tools.css":"8a6d1a978b0ff0f4507f08bc35e86d6b759d2898","tools/alphatex/studio-web/context-menu.mjs":"25cbda6620d3dc6a5b26a0d2fe5256345e929086","tools/alphatex/studio-web/context-menu.css":"b78637fd55cb2f95a3e364f8fb313e1b2bfb8b12","tools/alphatex/studio-web/score-surface.css":"875a36559ea691bb23c2f7fb7bc470ed5563747b","tools/alphatex/studio-web/studio-manual.mjs":"5dd0e69bc54e72c5478f96e9987128c212fe2c24","dashboard/package.json":"7db14d8d40a0a8542b0a6d35c1121a12fb15622d","dashboard/pnpm-lock.yaml":"a13e458816326938469bd49c73f6348e2e1009bb","dashboard/src/lib/music-player/worklet.ts":"bc3074a1d228a914d553f311a127920059b2319a","dashboard/src/lib/music-player/core.ts":"ad0822bda4e04a63fab81c275f23d9fc928cbb7b","tools/alphatex/studio-web/tool-choice.mjs":"6d3e0fc4e2ff1cef0662505bc01e034817d87e03","tools/alphatex/studio-web/tool-choice.css":"15c8aa2a26e13c3a06bc7e8464eac305490345d6","tools/alphatex/studio-web/bar-clip.mjs":"b76d1c354fb16dbf1b042b3a7926e78c84e5f35a","tools/alphatex/studio-web/gp-command-list.mjs":"6a3e519fbce6c9336222afd4671be3a907b821b0","tools/alphatex/studio-web/gp-command-palette.mjs":"4f31fcda9469a32a1ab2eab42dad167e3912d835","tools/alphatex/studio-web/gp-editor.mjs":"f823075129987c8e9ece6a93c8b030a9f20e244d","tools/alphatex/studio-web/gp-entry.mjs":"4971b75fd90dd03e17c263b1c4943cb77d664ee2","tools/alphatex/studio-web/gp-repeat-beat.mjs":"fadd8221d93c853509b46b462d968bc5196bf34c","tools/alphatex/studio-web/midi-transcription.mjs":"727561ecb2c4a399d680c297f7af7b81215ff106","tools/alphatex/studio-web/note-beats.mjs":"62c7812ffa95d27ebf2312cfaca4c43a3657f9fe","tools/alphatex/studio-web/note-joins.mjs":"cb43a07e329fb156b3443cc81a777f0558c8af13","tools/alphatex/studio-web/score-bars.mjs":"fda9d8b7ae08a0931683673932f88559ee08b6e9","tools/alphatex/studio-web/score-draft.mjs":"c5acb8414ea8d74439eb2798f0a79d7ba3ec6d3b","tools/alphatex/studio-web/score-fingering.mjs":"a28c4e51356ef168ccd02a9384da165f184f0ed5","dashboard/e2e/theme-music-canvases.mjs":"3409da6271b3843875686246c12b401fb93fc2b7","dashboard/e2e/studio-gesture.mjs":"7becf5c8d2b8599f254878bbb3ad9e1fb574fac0"},"prs":[64813,64834,64857,64843,64850,64864,64855,64871,64868,64872,64878,64885,64886,64889,64905,64911,64916,64895,64947,64958,64940,64969,64987,64988,65024,64998,65038,65050,65049,65079,65115,65116,65142,65151,65170,65190,65223,65766,65772]}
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
    const builds=await bundle({})
    const {studioCommand}=await import('../../tools/alphatex/studio-command.mjs')
    const errors=[]
    for(const [step,[test,n,width,options={}]] of scenarios.entries()){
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
      const bytes=tests[test].example((test==='mix3'||test==='mixSolo'||test==='recoverStep')?(options.partial?60:0):(test==='units2'||test==='scorePoint'||test==='tabBaseline')?!!options.eighth:undefined)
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
