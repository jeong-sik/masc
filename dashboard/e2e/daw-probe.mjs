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

let known
export async function controls(page, url, trial) {
  await page.addInitScript(({assets,mode})=>{
    const trace=window.__soundStart={mode,events:[],worklets:[],ready:[],requestFrames:[],creation:[]}
    const samePlace=u=>u && new URL(u,document.baseURI).origin===location.origin
    const parse=x=>new URL(typeof x==='string'||x instanceof URL?x:x.url,document.baseURI).href
    const now=()=>performance.now()
    const nativeFetch=window.fetch.bind(window)
    let warm
    const get=(args,source)=>{
      const u=parse(args[0])
      const wasm=u.includes('.wasm')
      if(!wasm)return nativeFetch(...args)
      const event={url:u,start:now(),source}
      trace.events.push(event)
      const response=nativeFetch(...args)
      response.then(r=>{event.response=now();event.ok=r.ok},()=>{event.error=true})
      return response
    }
    window.fetch=function(...args){
      if(assets?.wasm&&parse(args[0])===assets.wasm&&warm){
         const response=warm
         trace.useWarm=now()
         warm=undefined
         return response
      }
      return get(args,'player')
    }
    const AC=window.AudioContext
    window.AudioContext=class extends AC{
      constructor(...args){
        const i={begin:now()}
        super(...args)
        trace.creation.push(i)
        i.end=now()
        const outlet=this.audioWorklet
        const original=outlet.addModule.bind(outlet)
        let prepared=null,woken=false
        const load=(u,rest,how)=>{
          const mark={url:parse(u),begin:now(),how}
          trace.worklets.push(mark)
          const value=original(u,...rest)
          mark.sent=now()
          value.then(()=>mark.ready=now(),e=>{mark.failed=e.name})
          return value
        }
        outlet.addModule=(u,...rest)=>{
          if(prepared&&parse(u)===assets.module){
             trace.useModule=now()
             return prepared
          }
          return load(u,rest,'play')
        }
        const resume=this.resume.bind(this),suspend=this.suspend.bind(this)
        this.resume=(...args)=>{
          woken=true
          const mark={state:this.state,begin:now()}
          trace.ready.push(mark)
          const value=resume(...args)
          mark.sent=now()
          value.then(()=>mark.end=now(),e=>mark.error=e.name)
          return value
        }
        this.suspend=(...args)=>{
          const value=suspend(...args)
          value.then(()=>{
            if(!woken&&!prepared&&this.state==='suspended'&&!document.hidden&&mode!=='plain'&&samePlace(assets?.module)){
               prepared=load(assets.module,[],'prepare')
               prepared.catch(()=>{prepared=null})
               if(mode==='both'&&samePlace(assets?.wasm)){
                 warm=get([assets.wasm],'prepare')
                 warm.catch(()=>{warm=undefined})
               }
            }
          },()=>{})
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
  },{assets:known,mode:trial.experiment})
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
 assert(trace.requestFrames.length===2)
 assert(trace.requestFrames.every(s=>s.play>=s.begin&&s.place>=s.play))
 assert(await el('save').isDisabled())
 await el('play').click()
 await app.locator('[data-el=play][data-mode=playing]').waitFor()
 await page.waitForFunction(()=>window.__tracker.commands.play===3)
 await el('stop').click()
 trial.result={open,experiment:trial.experiment,heard,trace,idle}
}

return {example:midiExample,trialPage}
})(),
}
const scenarios=[["attack",0,1440,{"experiment":"plain"}],["attack",1,1440,{"experiment":"plain"}],["attack",2,1440,{"experiment":"module"}],["attack",3,1440,{"experiment":"both"}],["attack",4,1440,{"experiment":"both"}],["attack",5,1440,{"experiment":"module"}],["attack",6,1440,{"experiment":"plain"}],["attack",7,1440,{"experiment":"plain"}],["attack",8,1440,{"experiment":"module"}],["attack",9,1440,{"experiment":"both"}],["attack",10,1440,{"experiment":"both"}],["attack",11,1440,{"experiment":"module"}],["attack",12,1440,{"experiment":"plain"}]]
const verified={"head":"5e15b18c2e7d33ae0e0d6fb4d4823f4de69e9781","base":"5e15b18c2e7d33ae0e0d6fb4d4823f4de69e9781","files":{"dashboard/src/lib/music-player/player.ts":"3b20d3b86ffb09293b683d4473e728c8e997a638","dashboard/src/lib/music-player/smf.ts":"25eec977af4866f89775a08f75d370ccfddfdb57","dashboard/src/lib/music-player/song.ts":"56c5dc8d815739d0f783a9f0d0aa998dd22e5b37","lib/server/server_routes_http_routes_music.ml":"3858c4c3891705f53e35b779edd0d0e46f8a7616","lib/server/server_routes_http_routes_music.mli":"950d082b569e330f114d24bdb72ce25f413742bf","tools/alphatex/bundle-studio-package.mjs":"162b588784b46f68256999b8da1c0f53d38ef120","tools/alphatex/midi-source.mjs":"55715597be295fc2c5f61ebc4d718eea1a11d1aa","tools/alphatex/studio-performance.mjs":"c332201a51f25fc764fd79826617041111f58747","tools/alphatex/studio-web/audio-editor.mjs":"3b6e94d40f50a842de28a1f09332d4d5a85fb0b6","tools/alphatex/studio-web/note-edits.mjs":"db8faca72d2a69ee516349fc2d31937f5c6a95a5","tools/alphatex/studio-web/note-index.mjs":"0922781221faa83af09bff857101d7d3f791a3be","tools/alphatex/studio-web/piano-roll.mjs":"b888899bf322914dbbe200d52237bdc9d2e3d90b","tools/alphatex/studio-web/playback-worker.mjs":"661d75e20c3a3268be0ea99f502feecd46bc5f6e","tools/alphatex/studio-web/playback.mjs":"a551c08ed111a1173d19dd022400694ebd300e3f","tools/alphatex/studio-web/roll-readout.css":"2c45d38d1a6b1566c7afec044a22232f15ea3b89","tools/alphatex/studio-web/roll-readout.mjs":"217c31df370f26f6b510c85fe98a58dce95cd2fe","tools/alphatex/studio-web/score-tools.mjs":"eae0f8f196f64fd633ef4bb9efa0b036d64c6cbf","tools/alphatex/studio-web/studio.css":"e5ab3de4cae371cc90cdf18614730cf8a3da5548","tools/alphatex/studio-web/studio.mjs":"503b8d92b718c6eebf7ce74dbf07eeb8ba7b3ea8","tools/alphatex/studio-web/track-panel.mjs":"121b21669d2a50319808ba79783b1038e87b902d","tools/alphatex/studio-web/menu-place.mjs":"63545c8830e3828cd04cd1e5a73ea3716cce780b","tools/alphatex/studio-web/score-workspace.mjs":"1cfbb9ec9b3b05965fd767d4d5277c17621f9b5c","tools/alphatex/studio-web/studio-labels.mjs":"69735a23d1bada23ea9f1fd3724cc604fa9d23b3","dashboard/src/lib/music-player/instruments.ts":"0de1768b3193e1b985e80e07a0416019eda74253","dashboard/src/workspaces/runtime/music-studio.ts":"b63ad835efbca1b8135beb67c40b7a4f2a6161e7","tools/alphatex/studio-web/score-edit-bar.mjs":"44e7a431017fe11341f02c4904dff87b1df16ba8","tools/alphatex/studio-web/score-engraving.mjs":"12d407a6717c87a9797d1ec34a5b7c6af00e6d91","tools/alphatex/studio-web/score-layout.mjs":"c95c855ca2b6d9a08a3068a7879a015b2acff23c","tools/alphatex/studio-web/take-buttons.mjs":"36469fd56a1d52975c26c1fbf4966b43d256f954","tools/alphatex/studio-web/bar-takes.mjs":"0a37fd445d7ce1050e0beeb0cf72084cf4419bcb","tools/alphatex/studio-web/score-surface.mjs":"b7cf878a0c30c202cb769eac899ab94cc6cc079b","tools/alphatex/studio-web/score-tools.css":"8a6d1a978b0ff0f4507f08bc35e86d6b759d2898","tools/alphatex/studio-web/context-menu.mjs":"25cbda6620d3dc6a5b26a0d2fe5256345e929086","tools/alphatex/studio-web/context-menu.css":"b78637fd55cb2f95a3e364f8fb313e1b2bfb8b12","tools/alphatex/studio-web/score-surface.css":"875a36559ea691bb23c2f7fb7bc470ed5563747b","tools/alphatex/studio-web/studio-manual.mjs":"5dd0e69bc54e72c5478f96e9987128c212fe2c24","dashboard/package.json":"7ee55698d927b21370abd72cc59d557aa981c33b","dashboard/pnpm-lock.yaml":"d798936f43c333a4ef2f55283a1e3aff5f0287b7","dashboard/src/lib/music-player/worklet.ts":"bc3074a1d228a914d553f311a127920059b2319a","dashboard/src/lib/music-player/core.ts":"ad0822bda4e04a63fab81c275f23d9fc928cbb7b","tools/alphatex/studio-web/tool-choice.mjs":"6d3e0fc4e2ff1cef0662505bc01e034817d87e03","tools/alphatex/studio-web/tool-choice.css":"15c8aa2a26e13c3a06bc7e8464eac305490345d6","tools/alphatex/studio-web/bar-clip.mjs":"b76d1c354fb16dbf1b042b3a7926e78c84e5f35a","tools/alphatex/studio-web/gp-command-list.mjs":"6a3e519fbce6c9336222afd4671be3a907b821b0","tools/alphatex/studio-web/gp-command-palette.mjs":"4f31fcda9469a32a1ab2eab42dad167e3912d835","tools/alphatex/studio-web/gp-editor.mjs":"f823075129987c8e9ece6a93c8b030a9f20e244d","tools/alphatex/studio-web/gp-entry.mjs":"4971b75fd90dd03e17c263b1c4943cb77d664ee2","tools/alphatex/studio-web/gp-repeat-beat.mjs":"fadd8221d93c853509b46b462d968bc5196bf34c","tools/alphatex/studio-web/midi-transcription.mjs":"727561ecb2c4a399d680c297f7af7b81215ff106","tools/alphatex/studio-web/note-beats.mjs":"62c7812ffa95d27ebf2312cfaca4c43a3657f9fe","tools/alphatex/studio-web/note-joins.mjs":"cb43a07e329fb156b3443cc81a777f0558c8af13","tools/alphatex/studio-web/score-bars.mjs":"fda9d8b7ae08a0931683673932f88559ee08b6e9","tools/alphatex/studio-web/score-draft.mjs":"c5acb8414ea8d74439eb2798f0a79d7ba3ec6d3b","tools/alphatex/studio-web/score-fingering.mjs":"a28c4e51356ef168ccd02a9384da165f184f0ed5","dashboard/e2e/theme-music-canvases.mjs":"3409da6271b3843875686246c12b401fb93fc2b7","dashboard/e2e/studio-gesture.mjs":"7becf5c8d2b8599f254878bbb3ad9e1fb574fac0"},"prs":[64813,64834,64857,64843,64850,64864,64855,64871,64868,64872,64878,64885,64886,64889,64905,64911,64916,64895,64947,64958,64940,64969,64987,64988,65024,64998,65038,65050,65049,65079,65115,65116,65142,65151,65170,65190,65223]}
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
