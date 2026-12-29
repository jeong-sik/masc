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

const desktop={ width:1440, height:900 }, phone={ width:390,height:844 }
export async function benchmark(directory, run) {
  execFileSync('pnpm', ['install', '--frozen-lockfile', '--prod'], { cwd:root, stdio:'inherit' })
  const { studioCommand } = await import('../../tools/alphatex/studio-command.mjs')
  const baseline = await versions()
  const bytes = midiExample()
  const cases = []
  const specs = ['base','change','change','base','change','base','base','change'].map(mode => ({ mode,viewport:desktop }))
  specs.push({mode:'change',viewport:phone,touch:true},{mode:'change',viewport:{width:320,height:568},touch:true})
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
      if (n===1 && errors.length === 2) specs.splice(2, 6)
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
  const {el,canvas}=await renderMidi(page,app,trial)
  const {mode,n}=trial
  const p=await points(canvas)
  const note=async k=>Number(await el(k).inputValue())
  const line=()=>readout(app)
  const extra={}
  if(n<2||trial.touch)await capture(page,trial,'open')
  if(trial.touch){
    const hit=await canvas.evaluate((node,p)=>document.elementFromPoint(p.x,p.y)===node,p)
    if(hit)await page.touchscreen.tap(p.x,p.y)
    else await canvas.tap({position:{x:62+p.beat/3,y:25+p.row*12.5}})
    await settle(page)
    const current=await line()
    await capture(page,trial,'tap')
    assert.equal(await note('pitch'),60)
    assert(current.text.some(t=>t.includes('C4')))
    trial.result={p,hit,current}
    return
  }
  const one=async(direction,kind)=>{
    const start=direction===1?p:{x:p.x+1.25*p.beat,y:p.y-3*p.row}
    await page.mouse.move(start.x,start.y)
    const observe=await observeGesture(app)
    await page.mouse.down()
    await page.mouse.move(start.x+1.25*p.beat*direction,start.y-3*p.row*direction,{steps:24})
    await settle(page)
    if(kind==='cancel')await page.keyboard.press('Escape')
    await page.mouse.up()
    await settle(page)
    return observe()
  }
  const samples=[]
  // The first move is an observed preview and cancellation. Keep screenshots outside timing samples.
  await page.mouse.move(p.x,p.y)
  await page.mouse.down()
  await page.mouse.move(p.x+1.25*p.beat,p.y-3*p.row,{steps:12})
  await settle(page)
  extra.preview=await line()
  assert.equal(await note('pitch'),60)
  assert.equal(await el('save').isDisabled(),true)
  if(n<2)await capture(page,trial,'moving')
  if(mode==='change'){
    assert(extra.preview.text.some(t=>t.includes('(63)')))
    assert(extra.preview.text.some(t=>t.includes('2박 +120틱')))
  }
  await page.keyboard.press('Escape')
  await page.mouse.up()
  assert.equal(await note('pitch'),60)
  assert.equal(await el('undo').isDisabled(),true)
  for(let i=0;i<5;i++){
    const direction=i%2?-1:1
    samples.push(await one(direction,'drop'))
    assert.equal(await note('pitch'),direction===1?63:60)
    assert.equal(await note('tick'),direction===1?1.25:0)
  }
  extra.after=await line()
  await el('undo').click()
  assert.equal(await note('pitch'),60)
  await el('redo').click()
  assert.equal(await note('pitch'),63)
  await el('scoreView').click()
  await el('paper').locator('svg').first().waitFor({state:'attached'})
  assert.equal(await app.locator('.ms-roll-readout').isVisible(),false)
  await el('rollView').click()
  await canvas.waitFor()
  assert.equal(await note('pitch'),63)
  if(n<2)await capture(page,trial,'drop')
  await el('save').click()
  await page.waitForFunction(()=>document.querySelector('.music-studio [data-el=saved]')?.textContent==='저장됨'
    && !document.querySelector('[data-el=document][aria-busy=true]'))
  assert(trial.calls.includes('save'))
  const exported=await download(page,el,'export')
  const event=readNotes(exported).find(note=>note.start===600)
  assert.equal(event?.pitch,63)
  assert.equal(event.duration,480)
  const original=await download(page,el,'original')
  assert(original.equals(trial.bytes))
  await el('fileMenu').locator('summary').click()
  const get=page.waitForResponse(res=>res.url().endsWith('/command')&&res.request().postDataJSON().op==='open')
  await el('reload').click()
  const saved=(await (await get).json()).value
  assert(saved.tracks[0].notes.some(note=>note.tick===600&&note.pitch===63))
  await canvas.waitFor()
  await settle(page)
  const again=await download(page,el,'export')
  assert(readNotes(again).some(note=>note.pitch===63&&note.start===600&&note.duration===480))
  trial.result={p,samples,...extra,edited:[event.pitch,event.start,event.duration],sameOriginal:true,reopened:true}
}
