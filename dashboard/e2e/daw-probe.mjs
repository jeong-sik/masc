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
    for(const [mode,folder] of Object.entries({change:current})){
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


async function trialPage(page,app,trial) {
 const start=Date.now()
 const {el,canvas}=await renderMidi(page,app,trial)
 const openMs=Date.now()-start
 const p=await points(canvas)
 const note=async key=>Number(await el(key).inputValue())
 const x=p.x-p.beat/3+p.beat*0.10
 const samples=[],paced=[],idle=[]
 for(let i=0;i<12;i++){
   const space=(Math.floor(i/2)+trial.n)%2===0
   const direction=i%2===0?1:-1
   const a=direction===1?{x,y:p.y}:{x:x+p.beat/4,y:p.y-3*p.row}
   await page.mouse.move(a.x,a.y)
   const stop=await observeGesture(app)
   await page.mouse.down()
   if(space){
     for(let step=1;step<=12;step++){
       await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(resolve)))
       await page.mouse.move(a.x+direction*p.beat*step/48,a.y-direction*p.row*step/4)
     }
   }else await page.mouse.move(a.x+direction*p.beat/4,a.y-direction*p.row*3,{steps:12})
   await settle(page)
   await page.mouse.up()
   await settle(page)
   const record=await stop()
   if(space)paced.push(record)
   else samples.push(record)
   idle.push(...await page.evaluate(async()=>{
     const times=[]
     for(let j=0;j<21;j++)times.push(await new Promise(resolve=>requestAnimationFrame(resolve)))
     return times.slice(1).map((n,j)=>n-times[j])
   }))
   assert.equal(await note('pitch'),direction===1?63:60)
   assert.equal(await note('tick'),direction===1?0.25:0)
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
 assert.equal(notes.length,2048)
 assert.deepEqual(notes.slice(0,2).map(v=>[v.pitch,v.start,v.duration,v.velocity]),[[60,0,120,90],[60,240,120,90]])
 if(trial.n<2)await capture(page,trial,'dense')
 const proof=null
 assert.equal(paced.length,6);assert.equal(samples.length,6);trial.result={openMs,p,samples,edits,proof,paced,idle}
}

return {example:midiExample,trialPage}
})(),
}
const scenarios=[["storm",1,1440],["storm",2,1440],["storm",3,1440]]
const verified={"head":"17ae11587ddf6f898de8fcb0041a34210fd1a9f0","base":"17ae11587ddf6f898de8fcb0041a34210fd1a9f0","files":{"dashboard/src/lib/music-player/player.ts":"be4d983959b296cc8a7d4963d149844606d07d8b","dashboard/src/lib/music-player/smf.ts":"25eec977af4866f89775a08f75d370ccfddfdb57","dashboard/src/lib/music-player/song.ts":"56c5dc8d815739d0f783a9f0d0aa998dd22e5b37","lib/server/server_routes_http_routes_music.ml":"3858c4c3891705f53e35b779edd0d0e46f8a7616","lib/server/server_routes_http_routes_music.mli":"950d082b569e330f114d24bdb72ce25f413742bf","tools/alphatex/bundle-studio-package.mjs":"162b588784b46f68256999b8da1c0f53d38ef120","tools/alphatex/midi-source.mjs":"55715597be295fc2c5f61ebc4d718eea1a11d1aa","tools/alphatex/studio-performance.mjs":"cd1acdf60989e83302b175a40ea16e1cf7bf726a","tools/alphatex/studio-web/audio-editor.mjs":"3b6e94d40f50a842de28a1f09332d4d5a85fb0b6","tools/alphatex/studio-web/note-edits.mjs":"27872f181dbf3a5303a93f78946bbcbd8f88b3d2","tools/alphatex/studio-web/note-index.mjs":"ed5584d388da4da0b54271250c5866db0fc108d2","tools/alphatex/studio-web/piano-roll.mjs":"b34038bf03d82af9c98a1262d2704ed6a78fbac6","tools/alphatex/studio-web/playback-worker.mjs":"661d75e20c3a3268be0ea99f502feecd46bc5f6e","tools/alphatex/studio-web/playback.mjs":"16740019c51b3ba390e02f6a2257bb858c95094d","tools/alphatex/studio-web/roll-readout.css":"2c45d38d1a6b1566c7afec044a22232f15ea3b89","tools/alphatex/studio-web/roll-readout.mjs":"2733eafe985a689ded1a9ef971965c1404f9e49a","tools/alphatex/studio-web/score-tools.mjs":"d445ff9b12a8848aadce1b2447af11c867a28700","tools/alphatex/studio-web/studio.css":"0c2b9de346b4201a82a33486f2f2e570d015bc56","tools/alphatex/studio-web/studio.mjs":"8e4d089a019a8fc8b825f1fdcc47a7a6adb0a5e0","tools/alphatex/studio-web/track-panel.mjs":"121b21669d2a50319808ba79783b1038e87b902d","tools/alphatex/studio-web/menu-place.mjs":"63545c8830e3828cd04cd1e5a73ea3716cce780b","tools/alphatex/studio-web/score-workspace.mjs":"c365f8d2d9f335b2b930c95ecd6a512e7f972a44","tools/alphatex/studio-web/studio-labels.mjs":"69735a23d1bada23ea9f1fd3724cc604fa9d23b3","dashboard/src/lib/music-player/instruments.ts":"0de1768b3193e1b985e80e07a0416019eda74253","dashboard/src/workspaces/runtime/music-studio.ts":"1e2839e21ccc6777e3cd1d6e90a4c1c99eba4222","tools/alphatex/studio-web/score-edit-bar.mjs":"1a7b3216c44bf26e4088cb763012e9005b5a7025","tools/alphatex/studio-web/score-engraving.mjs":"04000ea654a946dae3e2c39482939dbc418a5e81","tools/alphatex/studio-web/score-layout.mjs":"60d3a995aabda290e98d2fdb092b0bc38a1fd3c9","tools/alphatex/studio-web/take-buttons.mjs":"36469fd56a1d52975c26c1fbf4966b43d256f954","tools/alphatex/studio-web/bar-takes.mjs":"1b9f2d5b05421dbde6873f4a958871bf2a355865","tools/alphatex/studio-web/score-surface.mjs":"bc14cb67a677280f4f810500fe2ccc6c99526e85","tools/alphatex/studio-web/score-tools.css":"f28aaa3010f4f85491dfdf77a75893d1a56a173c"},"prs":[64813,64834,64857,64843,64850,64864,64855,64871,64868,64872,64878,64885,64886,64889,64905,64911,64916,64895,64947,64958,64940]}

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
    const builds=await bundle(await versions())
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
      const name=[test,n,width].join('-')
      const bytes=tests[test].example((test==='mix3'||test==='mixSolo'||test==='recoverStep')?(options.partial?60:0):test==='units2'?!!options.eighth:undefined)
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
        console.info('DAW_RESULT '+JSON.stringify(row))
      }catch(error){errors.push(name);console.error('DAW_FAILED',name,error)}
      finally{await rm(work,{recursive:true,force:true})}
    }
    assert.deepEqual(errors,[])
  }finally{await rm(out,{recursive:true,force:true})}
}
