import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { appendFile, mkdtemp, readFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { midiSourceFromTracks, exportMidiSource, importMidiSource, midiSourcePattern } from '../../tools/alphatex/midi-source.mjs'
import { observeGesture } from './studio-gesture.mjs'

const root = new URL('../../tools/alphatex/', import.meta.url)
async function versions() {
  const spec = JSON.parse(await readFile(new URL('daw-versions.json', import.meta.url), 'utf8'))
  const controls = {}
  for (const [name, { base, change, table }] of Object.entries(spec.files)) {
    const body = await readFile(new URL('studio-web/' + name, root), 'utf8')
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
  trial.moduleRoot=url+'studio-web/'
  await page.route(trial.moduleRoot+'control-edits.mjs',route=>route.fulfill({contentType:'text/javascript',
    body:trial.controls['note-edits.mjs']}))
  if (trial.mode === 'base') {
    for (const [name, body] of Object.entries(trial.controls))
      await page.route(url + 'studio-web/' + name, route => route.fulfill({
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
      if (n===1 && errors.length === 2) break
    }finally{await rm(work,{recursive:true,force:true})}
  }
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

async function sweep(page,root){
 return page.evaluate(async root=>{
  const prev=await import(root+'control-edits.mjs')
  const current=await import(root+'note-edits.mjs')
  let seed=164357
  const int=n=>{seed=(Math.imul(1664525,seed)+1013904223)>>>0;return Math.floor((seed/2**32)*n)}
  let cases=0,collisions=0
  for(let version=0;version<96;version++){
    const set=(id,tick)=>({id,port:int(2),channel:int(2),pitch:60+int(4),tick,duration:int(5)*60,velocity:1+int(127)})
    const series=(tag)=>Array.from({length:160},(_,n)=>set(tag+n,(int(9)===0?int(160):n)*60))
    const track={notes:series('a')},other={notes:series('b')},part={id:'p',channel:0,notes:series('p')}
    const song={tracks:[track,other],parts:[part]}
    for(let i=0;i<32;i++){
      const target=i%5===0?part:track
      const changes=[],first=int(160)
      const count=i%4===1?1:1+int(7)
      for(let k=0;k<count;k++){
        const n=target.notes[(first+k*13)%160]
        switch(int(7)){
         case 0: changes.push([n,undefined]);break
         case 1: changes.push([undefined,set('new'+k,int(160)*60)]);break
         case 2: changes.push([n,{...n,velocity:1+int(127)}]);break
         case 3: changes.push([n,{...n,tick:Math.max(0,n.tick+60*(int(7)-3))}]);break
         case 4: changes.push([n,{...n,pitch:60+int(4)}]);break
         default: changes.push([n,{...n,tick:int(160)*60,duration:int(5)*60}])
        }
      }
      const compare=m=>[...m.clashes(song,target,changes)].map(r=>[r.note.id,r.other.id])
      const before=compare(prev),now=compare(current)
      if(JSON.stringify(before)!==JSON.stringify(now))throw Error('collision mismatch '+JSON.stringify({version,i,changes,before,now}))
      cases++;collisions+=now.length
    }
  }
  return {cases,collisions}
 },root)
}
export async function trialPage(page,app,trial) {
 const start=Date.now()
 const {el,canvas}=await renderMidi(page,app,trial)
 const openMs=Date.now()-start
 const p=await points(canvas)
 const note=async key=>Number(await el(key).inputValue())
 const x=p.x-p.beat/3+p.beat*0.10
 const samples=[]
 for(let i=0;i<6;i++){
   const direction=i%2===0?1:-1
   const a=direction===1?{x,y:p.y}:{x:x+p.beat/4,y:p.y-3*p.row}
   await page.mouse.move(a.x,a.y)
   const stop=await observeGesture(app)
   await page.mouse.down()
   await page.mouse.move(a.x+direction*p.beat/4,a.y-direction*p.row*3,{steps:12})
   await settle(page)
   await page.mouse.up()
   await settle(page)
   samples.push(await stop())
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
 const proof=trial.n===1?await sweep(page,trial.moduleRoot):null
 trial.result={openMs,p,samples,edits,proof}
}
