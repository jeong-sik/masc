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

const desktop={ width:1440, height:900 }, phone={ width:390,height:844 }
export async function benchmark(directory, run) {
  execFileSync('pnpm', ['install', '--frozen-lockfile', '--prod'], { cwd:root, stdio:'inherit' })
  const { studioCommand } = await import('../../tools/alphatex/studio-command.mjs')
  const baseline = await versions()
  const bytes = midiExample()
  const cases = []
  const specs = ['base','change','change','base'].map(mode => ({ mode,viewport:desktop }))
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
      if (n===1 && errors.length === 2) specs.splice(2, 2)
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
