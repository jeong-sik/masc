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
  const specs = ['base','change','change','base','change','base','base','change'].map(mode => ({ mode,viewport:desktop }))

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
    const trial={n,directory,...spec,touch:!!spec.touch,expectAudio:false,controls:baseline,bytes,command,calls}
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
 const el=key=>app.locator('[data-el="'+key+'"]')
 const tracks=el('tracks').locator('.ms-track-row')
 const watch=async(sel)=>el(sel).evaluate((node,name)=>{
   const t=globalThis.__daw
   node.addEventListener(name==='file'?'change':'click',()=>{
     t.at=performance.now()
     const monitor=new MutationObserver(()=>{
       const doc=node.closest('.music-studio')?.querySelector('[data-el=document]')
       if(!doc||doc.hidden||doc.inert||!doc.querySelectorAll('.ms-track-row')[11])return
       if(!t.requests.some(r=>r.start>=t.at && r.headers!==undefined))return
       monitor.disconnect()
       t.attached=performance.now()
       requestAnimationFrame(()=>requestAnimationFrame(()=>{t.ready=performance.now()}))
     })
     monitor.observe(node.closest('.music-studio'),{attributes:true,childList:true,subtree:true})
   },{once:true,capture:true})
   t.ready=t.attached=null
 },sel)
 const result=async()=>{
   await settle(page)
   await settle(page)
   return page.evaluate(()=>{
     const t=globalThis.__daw
     const observed=performance.now()
     return {at:t.at,elapsed:(t.ready||observed)-t.at,attached:t.attached,ready:t.ready,observed,requests:t.requests.filter(r=>r.start>=t.at)}
   })
 }
 await watch('file')
 await el('file').setInputFiles({name:'Large.mid',mimeType:'audio/midi',buffer:trial.bytes})
 await tracks.nth(11).waitFor({state:'attached',timeout:60000})
 const loaded=await result()
 await el('fileMenu').locator('summary').click()
 await watch('reload')
 const open=page.waitForResponse(r=>r.url().endsWith('/command')&&r.request().postDataJSON().op==='open',{timeout:60000})
 await el('reload').click()
 await (await open).finished()
 await page.waitForFunction(()=>!document.querySelector('.music-studio [data-el=document]')?.inert)
 const reopened=await result()
 assert.equal(await tracks.count(),12)
 assert.equal(await el('trackName').innerText(),'Keys')
 await page.evaluate(b=>{globalThis.__midi=b},trial.bytes.toString('base64'))
 const browserRead=await page.evaluate(async root=>{
    const {describePerformance}=await import(root+'studio-performance.mjs')
    const {importMidiSource}=await import(root+'midi-source.mjs')
    const bytes=Uint8Array.from(atob(globalThis.__midi),c=>c.charCodeAt(0))
    const median=[]
    for(let n=0;n<4;n++){
      const begin=performance.now()
      const source=importMidiSource(bytes)
      const view=describePerformance({kind:'midi'},source)
      const elapsed=performance.now()-begin
      if(view.tracks.length!==12||view.tracks[0].notes.length!==2048)throw Error('incorrect MIDI read')
      median.push(elapsed)
    }
    return median
 },trial.moduleRoot)
 const before=await download(page,el,'original')
 assert(before.equals(trial.bytes))
 const out=readNotes(await download(page,el,'export'))
 assert.equal(out.length,2048)
 assert.deepEqual(out.slice(-1).map(n=>[n.pitch,n.start,n.duration]),[[60,2047*240,120]])
 trial.result={loaded,reopened,browserRead,exported:out.length}
}
