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
async function visibleReadout(app){
  return app.locator('.ms-roll-readout').evaluate(bar=>{
    const bbox=bar.getBoundingClientRect()
    const doc=bar.closest('[data-el=document]').getBoundingClientRect()
    const sample=(x,y)=>{const hit=document.elementFromPoint(x,y);return {bar:bar.contains(hit),where:hit?.className||hit?.nodeName}}
    const cells=[...bar.querySelectorAll('button,span')].filter(span=>span.offsetWidth>0&&span.textContent)
    const seen=cells.map(span=>{
      const text=document.createRange()
      text.selectNodeContents(span)
      const r=text.getBoundingClientRect()
      return {text:span.textContent,cut:span.scrollWidth>span.clientWidth+1,hit:sample((r.left+r.right)/2,(r.top+r.bottom)/2)}
    })
    const edges=[bbox.left+3,bbox.right-3].flatMap(x=>[bbox.top+2,bbox.bottom-2].map(y=>sample(x,y)))
    const roll=bar.previousElementSibling.getBoundingClientRect()
    const fits=bbox.bottom<=doc.bottom+1&&bbox.top>=doc.top-1&&bbox.left>=doc.left-1&&bbox.right<=doc.right+1
    const hits=seen.length>=5&&seen.every(c=>c.hit.bar&&!c.cut)
    return {hits,fits,top:roll.top,left:roll.left,bottom:bbox.bottom,height:roll.height,seen,edges}
  })
}

export async function trialPage(page,app,trial){
  const {el,canvas}=await renderMidi(page,app,trial)
  const flag=async name=>el(name).inputValue().then(Number)
  const key=value=>page.keyboard.press(value)
  const properties=app.locator('.ms-roll-properties')
  const focus=locator=>locator.evaluate(node=>node===document.activeElement)
  const inspect=async()=>[await flag('pitch'),await flag('tick'),await flag('duration'),await flag('velocity')]
  const saves=()=>trial.calls.filter(call=>call==='save').length
  const saved=async()=>page.waitForFunction(()=>{
    const studio=document.querySelector('.music-studio')
    return studio.querySelector('[data-el=saved]')?.textContent==='저장됨'&&!studio.querySelector('[data-el=editor]').inert
  })
  const onScreen=locator=>locator.evaluate(node=>{
    const r=node.getBoundingClientRect()
    return node.contains(document.elementFromPoint((r.left+r.right)/2,(r.top+r.bottom)/2))
  })
  assert(await properties.isHidden())
  if(trial.touch){
    await el('roll').locator('.ms-key-zoom').tap()
    await settle(page)
    const p=await points(canvas)
    const ph=(p.height-83)/13
    await page.touchscreen.tap(p.x,p.top+25+ph*6.5)
    await settle(page)
    const original=await inspect()
    assert.deepEqual(original,[60,0,1,90])
    const shown=await visibleReadout(app)
    console.info('PHONE_INSPECT',JSON.stringify(shown))
    await capture(page,trial,'properties')
    assert(shown.fits&&shown.hits)
    await properties.tap()
    assert(await focus(el('pitch')))
    assert(await onScreen(el('pitch')))
    await capture(page,trial,'inspector')
    await el('pitch').fill('61')
    await el('cancelProperties').tap()
    await settle(page)
    assert(await focus(canvas))
    assert(await onScreen(canvas))
    assert(await el('save').isDisabled())
    assert.deepEqual(await inspect(),original)
    await properties.tap()
    await el('pitch').fill('62')
    if(trial.viewport.width===320)await el('apply').tap()
    else await key('Enter')
    assert(await focus(canvas))
    await settle(page)
    assert.deepEqual(await inspect(),[62,0,1,90])
    await capture(page,trial,'returned')
    const back=await visibleReadout(app)
    assert(back.fits&&back.hits)
    assert(await onScreen(canvas))
    await properties.tap()
    await el('velocity').fill('84')
    await el('save').tap()
    await saved()
    const out=readNotes(await download(page,el,'export'))
    assert.deepEqual([out[0].pitch,out[0].velocity],[62,84])
    trial.result={shown,back,first:out[0].pitch,velocity:out[0].velocity,saves:saves()}
    return
  }
  const p=await points(canvas)
  await page.mouse.click(p.x,p.y)
  await settle(page)
  assert(await onScreen(properties))
  if(trial.n===0)await capture(page,trial,'properties')
  await properties.click()
  assert(await focus(el('pitch')))
  await el('pitch').fill('129')
  await key('Enter')
  assert(await focus(el('pitch')))
  assert(await el('undo').isDisabled())
  await el('pitch').fill('60')
  await el('tick').fill('4')
  await key('Control+s')
  await settle(page)
  assert.equal(saves(),0)
  assert.match(await el('message').textContent(),/겹/)
  assert(await focus(el('tick')))
  await key('Escape')
  assert(await focus(canvas))
  assert.deepEqual(await inspect(),[60,0,1,90])
  assert(await el('save').isDisabled())
  await key('i')
  assert(await focus(el('pitch')))
  assert.equal(await page.locator('[aria-modal=true][role=dialog]').count(),0)
  await el('pitch').fill('63')
  await key('Tab')
  assert(await focus(el('tick')))
  await el('tick').fill('1.25')
  await key('Tab')
  assert(await focus(el('duration')))
  await el('duration').fill('1.5')
  await key('Tab')
  assert(await focus(el('velocity')))
  await el('velocity').fill('75')
  await key('Enter')
  assert(await focus(canvas))
  const roll=await inspect()
  let restored
  if(trial.n===1){
    await key('i')
    await el('velocity').fill('77')
    await el('up').click()
    await el('down').click()
    assert.equal(await flag('velocity'),77)
    await el('libraryMenu').locator('summary').click()
    const id=await el('library').inputValue()
    assert(id.length>0)
    await el('title').fill('Switching')
    await el('create').click()
    await page.waitForFunction(()=>document.querySelector('.music-studio [data-el=name]').textContent==='Switching')
    await page.waitForFunction(id=>Array.from(document.querySelector('.music-studio [data-el=library]').options).some(opt=>opt.value===id),id)
    assert(await el('save').isDisabled())
    await el('libraryMenu').locator('summary').click()
    await el('library').selectOption(id)
    await page.waitForFunction(()=>document.querySelector('.music-studio [data-el=name]').textContent==='Workroom')
    await settle(page)
    restored=await inspect()
    assert.deepEqual(restored,[63,1.25,1.5,77])
    assert(await el('cancelProperties').isDisabled())
    assert(await el('undo').isEnabled())
    assert.equal(saves(),0)
    await el('undo').click()
    assert.deepEqual(await inspect(),roll)
    await canvas.focus()
  }
  assert.deepEqual(roll,[63,1.25,1.5,75])
  await key('Control+z')
  assert.deepEqual(await inspect(),[60,0,1,90])
  await key('Control+Shift+z')
  assert.deepEqual(await inspect(),roll)
  await el('scoreView').click()
  await el('profile').selectOption('score')
  await settle(page)
  const sheet=el('paper')
  const button=el('scoreTools').locator('[data-tool=properties]')
  assert(await button.isEnabled())
  if(trial.n===0)await capture(page,trial,'staff')
  await button.click()
  assert(await focus(el('pitch')))
  await el('pitch').fill('65')
  await key('Enter')
  assert(await focus(sheet))
  assert.equal(await flag('pitch'),65)
  await key('i')
  assert(await focus(el('pitch')))
  await el('velocity').fill('0')
  await key('Meta+s')
  await settle(page)
  assert.equal(saves(),0)
  assert(await focus(el('velocity')))
  await el('velocity').fill('83')
  await key(trial.n?'Control+s':'Meta+s')
  await saved()
  assert.equal(saves(),1)
  const kept=await inspect()
  console.info('AFTER_SAVING',JSON.stringify(kept),await focus(el('velocity')))
  assert.deepEqual(kept,[65,1.25,1.5,83])
  assert(await focus(el('velocity')))
  await el('undo').click()
  assert.equal(await flag('velocity'),75)
  await el('redo').click()
  assert.equal(await flag('velocity'),83)
  await el('fileMenu').locator('summary').click()
  const rq=page.waitForResponse(r=>r.url().endsWith('/command')&&r.request().postDataJSON().op==='open')
  await el('reload').click()
  await (await rq).finished()
  await saved()
  const out=readNotes(await download(page,el,'export'))
  const first=out[0]
  assert.deepEqual([first.start,first.pitch,first.duration,first.velocity],[600,65,720,83])
  assert.equal(out.length,64)
  assert((await download(page,el,'original')).equals(trial.bytes))
  await el('rollView').click()
  await canvas.focus()
  await key('Control+a')
  await key('Escape')
  await el('zoom').selectOption('4')
  await el('stop').click()
  await settle(page)
  // Moving the lane selection across a page boundary clears the old properties.
  await canvas.press('Control+a')
  await key('i')
  await el('velocity').fill('54')
  const lane=el('tracks').locator('canvas[data-range]').first()
  await lane.press('ArrowRight')
  if(await el('apply').isEnabled())await lane.press('ArrowLeft')
  assert(await el('apply').isDisabled())
  assert(await el('cancelProperties').isDisabled())
  assert(await el('save').isDisabled())
  trial.result={roll,kept,restored,first:[first.start,first.pitch,first.duration,first.velocity],saves:saves(),count:out.length}
}
