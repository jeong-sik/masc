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
    const lines = body.split('\n')
    for (const hunk of table) lines.splice(...hunk)
    controls[name] = lines.join('\n')
    assert.equal(identify(controls[name]), base)
  }
  console.info('DAW_INPUTS ' + JSON.stringify({ head: spec.head, base: spec.base, files: Object.keys(controls) }))
  return controls
}

export async function controls(page, url, trial) {
  trial.moduleRoot=url
  await page.route(url+'prior.mjs',route=>route.fulfill({contentType:'text/javascript',body:trial.controls['midi-source.mjs']}))
  await page.addInitScript(()=>{
    const post=MessagePort.prototype.postMessage
    globalThis.__send={}
    MessagePort.prototype.postMessage=function(message,...rest){
      if(message?.song?.line?.time.length>2000)window.__send[message.kind]=performance.now()
      return post.call(this,message,...rest)
    }
  })
  await page.addInitScript(()=>{
    const trial=globalThis.__daw={requests:[]}
    const native=globalThis.fetch
    globalThis.fetch=async function(input,init) {
      const url=typeof input==='string'?input:input?.url
      if(!url?.endsWith('/api/v1/music/command'))return native.apply(this,arguments)
      let op
      try{op=JSON.parse(init?.body).op}catch{op='unknown'}
      const sample={op,start:performance.now()}
      trial.requests.push(sample)
      const response=await native.apply(this,arguments)
      sample.headers=performance.now()
      for(const method of ['text','json','arrayBuffer']){
        const read=response[method]
        response[method]=async function(){
          const value=await read.apply(this,arguments)
          sample.read=performance.now()
          sample.via=method
          return value
        }
      }
      return response
    }
  })
  if (trial.mode === 'base') {
    for (const [name, body] of Object.entries(trial.controls))
      await page.route(url + name, route => route.fulfill({
        contentType: name.endsWith('.css') ? 'text/css' : 'text/javascript', body,
      }))
  }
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
  const controlRoot=await mkdtemp(join(tmpdir(),'daw-old-'))
  const local=fileURLToPath(root)
  await cp(local,controlRoot,{recursive:true,filter:f=>f===local||f===local.slice(0,-1)||f.endsWith('/studio-web')||f.endsWith('.mjs')})
  await symlink(join(local,'node_modules'),join(controlRoot,'node_modules'),'dir')
  for(const [name,body] of Object.entries(baseline))await writeFile(join(controlRoot,name),body)
  const previous=await import(pathToFileURL(join(controlRoot,'studio-command.mjs')))
  const bytes = midiExample()
  const cases = []
  const specs = ['base','change','change','base','base','change'].map(mode => ({ mode,viewport:desktop }))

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
      const actual=spec.mode==='base'?previous.studioCommand:studioCommand
      const begin=performance.now()
      const answer=await actual(work,request)
      const native=performance.now()-begin
      const result={op:request.op,native}
      if(request.op==='import'||request.op==='open'){
        result.notes=answer.tracks.reduce((s,t)=>s+t.notes.length,0)
        result.responseBytes=Buffer.byteLength(JSON.stringify(answer))
        assert.equal(result.notes,24576)
        assert.equal(answer.midi.original,bytes.toString('base64'))
      }
      calls.push(result)
      return answer
    }
    const trial={n,directory,...spec,touch:!!spec.touch,expectAudio:true,controls:baseline,bytes,command,calls}
    try{
      await run(trial)
      const row={n,mode:trial.mode,width:spec.viewport.width,calls,...trial.result}
      console.info('DAW_RESULT '+JSON.stringify(row))
      await appendFile(join(directory,'daw.jsonl'),JSON.stringify(row)+'\n')
      cases.push(row)
    }catch(error){
      console.error('DAW_FAILED',n,spec.mode,error)
      errors.push(n)
      if (n===1 && errors.length === 2) break
    }finally{await rm(work,{recursive:true,force:true})}
  }
  await rm(controlRoot,{recursive:true,force:true})
  assert.deepEqual(errors,[])
  assert.equal(cases.length,specs.length)
}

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
  const t=await page.evaluate(async({root,bytes})=>{
   const mod=await import(root+'midi-source.mjs')
   const source=mod.importMidiSource(Uint8Array.from(atob(bytes),c=>c.charCodeAt(0)))
   const first=mod.midiSourcePattern(source).notes[0].id
   const times=[]
   for(let i=0;i<4;i++){
     const start=performance.now()
     const changed=mod.editMidiSourceNotes(source,[{id:first,pitch:62,velocity:82}])
     const firstTime=performance.now()
     const again=mod.editMidiSourceNotes(changed,[{id:first,pitch:64,start:20}])
     const secondTime=performance.now()
     const view=mod.midiSourcePattern(again)
     times.push([firstTime-start,secondTime-firstTime,performance.now()-secondTime])
     if(view.notes.length!==24576||!view.notes.some(n=>n.id===first&&n.pitch===64&&n.start===20&&n.velocity===82))throw Error('lost a previous edit')
   }
   return times
  },{root:trial.moduleRoot,bytes:trial.bytes.toString('base64')})
  let compared
  if(trial.mode==='change'){
    compared=await page.evaluate(async({root,n})=>{
      const [mod,prior]=await Promise.all(['midi-source','prior'].map(name=>import(root+name+'.mjs')))
      let accepted=0,refused=0,seed=18+n*199
      const rand=limit=>{seed=(Math.imul(seed,1664525)+1013904223)>>>0;return seed%limit}
      const ch=(tick,bytes)=>({kind:'channel',tick,bytes})
      const meta=(tick,type,data=[])=>({kind:'meta',tick,type,data})
      const run=(api,src,edit)=>{
        try{
          const draft=api.editMidiSourceNotes(src,edit)
          const bytes=api.exportMidiSource(draft)
          const p=api.midiSourcePattern(draft)
          return {bytes,p}
        }catch(error){return {error:error.message}}
      }
      for(let j=0;j<240;j++){
        const span=25+rand(60)
        const src=mod.midiSourceFromTracks([
          [ch(0,[0x90,60,90]),ch(span,[0x80,60,11]),ch(100,[0x90,60,65]),ch(160,[0x90,60,0]),meta(190,0x21,[2]),meta(240,0x2f)],
          [ch(0,[0xb1,1,45]),ch(0,[0xb1,11,78]),meta(0,0x21,[4]),ch(5,[0x91,60,80]),meta(240,0x2f)],
          [meta(0,0x21,[4]),ch(72,[0x81,60,57]),meta(240,0x2f)]
        ],{ppq:480})
        if(j%3===0)src.orders=[{track:1,tick:0,events:['1:1','1:0','1:2']}]
        const edit=j%6===0?[{kind:'remove',id:'1:3'}]:
          j%6===1?[{id:'1:3',pitch:60+rand(2),duration:rand(100)}]:
          j%6===2?[{kind:'insert',track:0,channel:0,pitch:60+rand(2),velocity:90,start:rand(210),duration:rand(64)}]:
          [{id:'0:0',start:rand(220),duration:rand(90),pitch:60+rand(2),velocity:10+rand(118)}]
        const a=run(prior,src,edit),b=run(mod,src,edit)
        if(JSON.stringify(a)!==JSON.stringify(b))throw Error('MIDI comparison '+j+' '+JSON.stringify(edit)+' '+a.error+' '+b.error)
        if(a.error)refused++;else accepted++
      }
      return {accepted,refused}
    },{root:trial.moduleRoot,n:trial.n})
    assert(compared.accepted>0&&compared.refused>0)
  }
  await el('play').click()
  await app.locator('[data-el=play][data-mode=playing]').waitFor({timeout:30000})
  await page.mouse.click(p.x-p.beat/3+p.beat/10,p.y)
  await canvas.evaluate(node=>node.addEventListener('keydown',()=>window.__send.at=performance.now(),{capture:true,once:true}))
  await page.keyboard.press('ArrowUp')
  await page.waitForFunction(()=>window.__send.change>window.__send.at,null,{timeout:20000})
  const edit=await page.evaluate(()=>window.__send.change-window.__send.at)
  await el('stop').click()
  assert.equal(await el('pitch').inputValue(),'61')
  await el('save').click()
  await page.waitForFunction(()=>{
    const studio=document.querySelector('.music-studio')
    return studio.querySelector('[data-el=saved]').textContent==='저장됨'&&!studio.querySelector('[data-el=editor]').inert
  })
  await el('fileMenu').locator('summary').click()
  const open=page.waitForResponse(r=>r.url().endsWith('/command')&&r.request().postDataJSON().op==='open')
  await el('reload').click()
  const tracks=(await (await open).json()).value.tracks
  assert.equal(tracks[0].notes[0].pitch,61)
  assert.equal(tracks[11].notes.length,2048)
  const result=readNotes(await download(page,el,'export'))
  assert.deepEqual([result.length,result[0].pitch,result[0].start,result[0].duration],[2048,61,0,120])
  assert((await download(page,el,'original')).equals(trial.bytes))
  trial.result={times:t,edit,compared}
}
