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

function midiExample(eighth=false) {
  const tracks = Array.from({ length: 12 }, (_, channel) => {
    const initial = channel === 9 ? 38 : 60 + channel
    const title = channel === 0 || channel === 11 ? 'Keys' : channel === 9 ? 'Drums' : 'Part ' + (channel + 1)
    const events = [{ kind:'meta', tick:0, type:3, data:[...new TextEncoder().encode(title)] }]
    if(eighth&&channel===0)events.push({kind:'meta',tick:0,type:0x58,data:[6,3,24,8]})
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
  const normal = midiExample(), compound=midiExample(true)
  const cases = []
  const specs = ['base','change','change','base'].map(mode => ({ mode,viewport:desktop }))
  specs.push({mode:'change',viewport:phone,touch:true},{mode:'change',viewport:{width:320,height:568},touch:true})
  specs.push({mode:'change',viewport:{width:970,height:760}})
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
    const eighth=n===2||n===4||n===6, bytes=eighth?compound:normal
    const trial={n,eighth,directory,...spec,touch:!!spec.touch,expectAudio:!spec.touch,controls:baseline,bytes,command,calls}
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

  if(trial.touch)await el('roll').locator('.ms-key-zoom').tap()
  await canvas.scrollIntoViewIfNeeded()
  await settle(page)
  const p=await points(canvas)
  if(trial.touch)await page.touchscreen.tap(p.x,p.y)
  else await page.mouse.click(p.x,p.y)
  assert.deepEqual(await inspect(),[60,0,1,90])
  if(trial.mode==='base'){
    assert.equal(await el('timeUnit').count(),0)
    trial.result={original:await inspect()}
    return
  }
  if(trial.touch)await properties.tap()
  else await canvas.press('i')
  const unit=el('timeUnit')
  const choose=async value=>{await unit.selectOption(value);await settle(page)}
  const point=()=>el('notePosition').evaluate(n=>{
    const rect=e=>e.getBoundingClientRect()
    const r=rect(n), root=n.closest('.music-studio'),viewport=rect(root.querySelector('[data-el=document]'))
    const hit=[...root.querySelectorAll('.ms-roll-readout span:not(.ms-roll-hint),.ms-inspector input,.ms-inspector select,.ms-inspector button')].filter(other=>{
      const b=rect(other)
      return b.width&&b.height&&b.bottom>r.top+.1&&r.bottom-.1>b.top&&r.right>b.left+.1&&b.right-.1>r.left
    }).map(e=>e.dataset.el||e.textContent)
    return {x:r.x,y:r.y,w:r.width,h:r.height,text:n.textContent,fit:r.width>0&&r.top>=viewport.top-1&&r.bottom<=viewport.bottom+1&&r.right<=viewport.right+1&&r.x>=viewport.x-1&&n.scrollWidth<=n.clientWidth+1,hit}
  })
  assert(await focus(el('pitch')))
  await choose('tick')
  assert.deepEqual(await inspect(),[60,0,480,90])
  assert(await el('save').isDisabled())
  assert(await el('undo').isDisabled())
  await el('tick').fill('601.5')
  await choose('beat')
  assert.equal(await unit.inputValue(),'tick')
  await el('save').click()
  await settle(page)
  assert.equal(saves(),0)
  assert.equal(await flag('tick'),601.5)
  assert((await el('message').textContent()).includes('정수 틱'))
  await el('tick').fill('601')
  await el('duration').fill('239')
  const stage=await point()
  assert(stage.text.startsWith('입력 중'))
  assert(!(await el('message').textContent()).includes('정수 틱'))
  await capture(page,trial,trial.eighth?'ticks-68':'ticks')
  console.info('LIVE_TICK_POSITION',trial.n,JSON.stringify(stage))
  assert(stage.fit&&!stage.hit.length)
  assert(stage.text.includes(trial.eighth?'1마디 3박 +121틱':'1마디 2박 +121틱'))
  assert(stage.text.includes('601틱'))
  await choose('beat')
  assert.equal(Math.round(480*await flag('tick')),601)
  assert.equal(Math.round(480*await flag('duration')),239)
  if(!trial.touch){
    await el('scoreView').click()
    await el('scoreTools').locator('[data-tool=properties]').click()
    assert(await focus(el('pitch')))
  }
  await choose('tick')
  assert.deepEqual(await inspect(),[60,601,239,90])
  await el('tick').focus()
  const other=await point()
  console.info('AFTER_TICK_SWITCH',trial.n,JSON.stringify(other))
  if(!trial.touch)await capture(page,trial,trial.eighth?'paper-68':'paper')
  assert(other.fit&&!other.hit.length)
  assert.equal(stage.text,other.text)
  if(trial.touch)await el('apply').tap()
  else await key('Enter')
  await settle(page)
  assert(!(await el('notePosition').textContent()).includes('입력 중'))
  await el('undo').click()
  assert.deepEqual(await inspect(),[60,0,480,90])
  await el('redo').click()
  assert.deepEqual(await inspect(),[60,601,239,90])
  await el('save').click()
  await saved()
  assert.equal(await unit.inputValue(),'tick')
  assert.equal(saves(),1)
  const edited=readNotes(await download(page,el,'export'))
  assert.deepEqual([edited[0].pitch,edited[0].start,edited[0].duration],[60,601,239])
  assert((await download(page,el,'original')).equals(trial.bytes))
  let clicked
  if(trial.n===1){
    await el('rollView').click()
    await el('stop').click()
    await settle(page)
    const lane=el('tracks').locator('.ms-track-lane canvas').nth(11)
    await lane.scrollIntoViewIfNeeded()
    const box=await lane.boundingBox()
    await page.mouse.click(box.x+box.width*2160/(1920*64),box.y+box.height/2)
    await settle(page)
    const near=await points(canvas)
    await page.mouse.click(near.x,near.y)
    clicked=await inspect()
    console.info('LANE_JUMP',clicked)
    assert.deepEqual(clicked,[84,1920,480,90])
    assert(await el('save').isDisabled())
  }
  trial.result={meter:trial.eighth?'6/8':'4/4',stage,other,clicked,savedNotes:edited.length,first:[edited[0].start,edited[0].duration]}
}
