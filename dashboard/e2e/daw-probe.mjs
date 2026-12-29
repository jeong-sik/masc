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
  if (trial.mode === 'base') {
    for (const [name, body] of Object.entries(trial.controls))
      await page.route(url + 'studio-web/' + name, route => route.fulfill({
        contentType: name.endsWith('.css') ? 'text/css' : 'text/javascript', body,
      }))
  }
}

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

const desktop={ width:1440, height:900 }, phone={ width:390,height:844 }
export async function benchmark(directory, run) {
  execFileSync('pnpm', ['install', '--frozen-lockfile', '--prod'], { cwd:root, stdio:'inherit' })
  const { studioCommand } = await import('../../tools/alphatex/studio-command.mjs')
  const baseline = await versions()
  const bytes = waveExample()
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
      if(n===1 && errors.length===2) break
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
