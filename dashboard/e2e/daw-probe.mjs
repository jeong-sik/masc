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
  const specs = ['change','change'].map(mode => ({ mode,viewport:desktop }))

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

export async function trialPage(page,app,trial) {
 const {el,canvas}=await renderMidi(page,app,trial)
 const p=await points(canvas)
 const x=t=>p.x-p.beat/3+p.beat*t
 const y=p.top+12
 const bounds=async()=>[Number(await el('loopA').inputValue()),Number(await el('loopB').inputValue())]
 const active=async()=>await el('loop').getAttribute('aria-pressed')==='true'
 const hop=async (from,to,cancel=false)=>{
   await page.mouse.move(x(from),y)
   const observe=await observeGesture(app)
   await page.mouse.down()
   await page.mouse.move(x(to),y,{steps:24})
   await settle(page)
   const before=await bounds()
   const preview=await readout(app)
   if(cancel)await page.keyboard.press('Escape')
   await page.mouse.up()
   await settle(page)
   return {before,preview,sample:await observe()}
 }
 const cancelled=await hop(.25,2.25,true)
 assert.equal(await active(),false)
 assert.deepEqual(await bounds(),[0,4])
 const loop=await hop(1.75,.25)
 assert.deepEqual(loop.before,[0,4])
 assert.equal(await active(),true)
 assert.deepEqual(await bounds(),[.25,1.75])
 assert.equal(Number(await el('seek').inputValue()),120)
 const band=app.locator('.ms-roll-loop')
 const rect=await band.boundingBox()
 assert(rect&&Math.abs(rect.x-x(.25))<1.5&&Math.abs(rect.width-1.5*p.beat)<1.5)
 if(trial.n===0)await capture(page,trial,'ab')
 await page.keyboard.press('Space')
 const play=el('play')
 await app.locator('[data-el=play][data-mode=playing]').waitFor({timeout:20000})
 const lap=await el('seek').evaluate(async seek=>{
   const ticks=[]
   const began=performance.now()
   let last=-1,wraps=0
   while(performance.now()-began<4500 && wraps<2) {
     await new Promise(requestAnimationFrame)
     const now=Number(seek.value)
     if(now!==last){
       if(last-now>200)wraps++
       ticks.push(now)
       last=now
     }
   }
   return {first:ticks[0],lo:Math.min(...ticks),hi:Math.max(...ticks),frames:ticks.length,wraps,ms:performance.now()-began}
 })
 console.info('LOOP_PLAYED',JSON.stringify(lap))
 assert.equal(lap.wraps,2)
 assert(lap.lo>=120&&lap.hi<=840)
 const update=await hop(.5,2)
 assert.deepEqual(await bounds(),[.5,2])
 assert.equal(await play.getAttribute('data-mode'),'playing')
 await page.keyboard.press('Space')
 await el('loopB').fill('.25')
 await el('loopB').blur()
 assert.deepEqual(await bounds(),[.5,2])
 assert(await active())
 await canvas.focus()
 await page.keyboard.press('l')
 assert.equal(await active(),false)
 assert.equal(await band.isVisible(),false)
 await el('stop').click()
 await el('next').click()
 const q=await points(canvas)
 await page.mouse.click(q.x,q.y)
 assert.equal(Number(await el('tick').inputValue()),4)
 await page.keyboard.press('Shift+l')
 await app.locator('[data-el=play][data-mode=playing]').waitFor({timeout:20000})
 assert.deepEqual(await bounds(),[4,8])
 if(trial.n===0)await capture(page,trial,'selected')
 await el('stop').click()
 await el('scoreView').click()
 await page.keyboard.press('l')
 assert.equal(await active(),false)
 assert(await el('save').isDisabled())
 assert(await el('undo').isDisabled())
 trial.result={p,lap,preview:loop.preview,samples:[cancelled.sample,loop.sample,update.sample],rect}
}
