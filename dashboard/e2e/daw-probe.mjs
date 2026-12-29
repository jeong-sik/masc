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

async function staffEdit(page,app,el,trial) {
  await el('scoreView').click()
  await el('profile').selectOption('score')
  const paper=el('paper')
  await paper.press('Home')
  const head=paper.locator('[data-part=staff][data-note-id]').nth(2)
  await head.scrollIntoViewIfNeeded()
  await head.click()
  await settle(page)
  const tick=Number(await el('tick').inputValue())
  const pitch=()=>el('pitch').inputValue().then(Number)
  assert.equal(tick,8)
  assert.equal(await pitch(),60)
  const where=async()=>head.evaluate(node=>{
    const rect=node.getBoundingClientRect()
    for(const y of [0.5,0.33,0.66,0.25,0.75])for(const x of [0.5,0.1,0.9]){
      const point={x:rect.left+x*rect.width,y:rect.top+y*rect.height}
      const hit=document.elementFromPoint(point.x,point.y)
      if(hit?.closest('[data-note-id]')===node)return point
    }
    return {x:rect.left+rect.width/2,y:rect.top+rect.height/2}
  })
  const samples=[]
  for(const discard of [true,false]){
    const {x,y}=await where()
    await page.mouse.move(x,y)
    const observe=await observeGesture(app)
    await page.mouse.down()
    await page.mouse.move(x,y-14,{steps:20})
    await settle(page)
    if(discard)await page.keyboard.press('Escape')
    await page.mouse.up()
    await settle(page)
    samples.push(await observe())
    if(discard){
      assert.equal(await pitch(),60)
      assert(await el('undo').isDisabled())
    }
  }
  const moved=await pitch()
  assert(moved>60,'The staff note should rise on drop')
  assert.equal(Number(await el('tick').inputValue()),tick)
  if(trial.n<2)await capture(page,trial,'staff')
  await el('rollView').click()
  await settle(page)
  return {tick,moved,samples}
}

export async function trialPage(page,app,trial){
  const {el,canvas}=await renderMidi(page,app,trial)
  const change=trial.mode==='change'
  const dimensions=async()=>app.evaluate(node=>{
    const el=id=>node.querySelector('[data-el='+id+']')
    const rect=id=>el(id).getBoundingClientRect()
    const doc=rect('document'),roll=rect('roll'),tracks=rect('tracks')
    const keys=el('roll').querySelector('.ms-key-zoom')
    const properties=['pitch','tick','duration','velocity','apply'].map(id=>{
      const box=rect(id)
      return {id,bottom:box.bottom,valid:document.elementFromPoint(box.left+box.width/2,box.bottom-1)===el(id)}
    })
    return {bottom:doc.bottom,height:roll.height,tracks:tracks.height,
      keyHeight:(roll.height-83)/(keys?.getAttribute('aria-pressed')==='true'?13:25),properties,
      fit:properties.every(field=>field.bottom<=doc.bottom+1 && field.valid)}
  })
  const start=await dimensions()
  if(trial.n<2)await capture(page,trial,'layout')
  if(trial.touch){
    await el('roll').locator('.ms-key-zoom').tap()
    await canvas.scrollIntoViewIfNeeded()
    await settle(page)
    const large=await dimensions()
    const p=await points(canvas)
    assert(large.keyHeight>start.keyHeight)
    const x=p.x, y=p.top+25+large.keyHeight*6.5
    await page.touchscreen.tap(x,y)
    await settle(page)
    assert.equal(await flag('pitch'),60)
    assert(await el('delete').isEnabled())
    await capture(page,trial,'keys')
    let moved
    if(page.context().browser().browserType().name()==='chromium'){
      const session=await page.context().newCDPSession(page)
      try{
        const touch=(type,points)=>session.send('Input.dispatchTouchEvent',{type,touchPoints:points})
        await touch('touchStart',[{x,y}])
        for(let i=1;i<=10;i++)await touch('touchMove',[{x:x+i*p.beat/10,y:y-i*2*large.keyHeight/10}])
        await touch('touchEnd',[])
        await settle(page)
        moved=[await flag('pitch'),await flag('tick')]
        assert.deepEqual(moved,[62,1])
        await capture(page,trial,'touch-drop')
      }finally{await session.detach()}
    }
    trial.result={start,large,moved}
    return
  }
  const tracks=el('tracks').locator('.ms-track-row')
  const key=async name=>page.keyboard.press(name)
  const flag=async name=>el(name).inputValue().then(Number)
  const trackSamples=[]
  for(const [n,t] of [[11,'Part 12'],[9,'Drums'],[0,'Keys']]){
    const row=tracks.nth(n)
    await row.scrollIntoViewIfNeeded()
    const observe=await observeGesture(app)
    await row.getByRole('button',{name:t,exact:true}).click()
    await settle(page)
    trackSamples.push(await observe())
    assert.equal(await el('trackName').textContent(),t)
    if(n===11){
      const solo=row.getByRole('button',{name:t+' 솔로',exact:true})
      await solo.click()
      assert.equal(await solo.getAttribute('aria-pressed'),'true')
      await solo.click()
      assert.equal(await solo.getAttribute('aria-pressed'),'false')
    }
  }
  assert(await el('save').isDisabled())
  const staff=await staffEdit(page,app,el,trial)
  const focused=await canvas.evaluate(node=>node===document.activeElement)
  const p=await points(canvas)
  if(trial.n<2)await capture(page,trial,'return')
  await page.mouse.click(p.x,p.y-(staff.moved-60)*p.row)
  const returned={tick:await flag('tick'),pitch:await flag('pitch'),focused}
  if(change){
    assert(focused)
    assert.equal(returned.tick,staff.tick)
    assert.equal(returned.pitch,staff.moved)
    await el('roll').locator('.ms-key-zoom').click()
    await settle(page)
    returned.large=await dimensions()
    assert(returned.large.keyHeight>start.keyHeight)
    assert(start.fit && returned.large.fit,JSON.stringify({start,large:returned.large}))
    if(trial.n<2)await capture(page,trial,'large')
    await key('z')
    await settle(page)
    assert.equal(await el('roll').locator('.ms-key-zoom').getAttribute('aria-pressed'),'false')
    await key('Shift+ArrowUp')
    await key('Shift+ArrowRight')
    assert.equal(await flag('pitch'),staff.moved+12)
    assert.equal(await flag('duration'),1.25)
    await key('Shift+ArrowDown')
    await el('velocity').fill('73')
    await el('zoom').selectOption('8')
    assert.equal(await flag('velocity'),73)
    await el('apply').click()
    await canvas.focus()
    await key('PageDown')
    await key('f')
    await key('=')
    assert.equal(await flag('zoom'),4)
    await canvas.scrollIntoViewIfNeeded()
    const q=await points(canvas)
    await page.mouse.move(q.x,q.y)
    const wheel=async (mod,dy)=>{
      await page.keyboard.down(mod)
      await page.mouse.wheel(0,dy)
      await page.keyboard.up(mod)
      await settle(page)
    }
    await wheel('Alt',120)
    await page.waitForFunction(()=>document.querySelector('.music-studio [data-el=zoom]').value==='8')
    await wheel('Shift',100)
    await key('f')
    const onScreen = await canvas.evaluate(node=>{
      const context=node.getContext('2d')
      const box=node.getBoundingClientRect()
      const draw=context.strokeRect
      let hit
      context.strokeRect=function(x,y,w,h){
        hit ??= { x:box.left+x+w/3, y:box.top+y+h/2 }
        return draw.call(this,x,y,w,h)
      }
      try{node.closest('.music-studio').querySelector('[data-el=zoom]').dispatchEvent(new Event('change'))}
      finally{delete context.strokeRect}
      return hit
    })
    assert(onScreen,'The edited note needs to be painted after navigating')
    await page.mouse.click(onScreen.x,onScreen.y)
    assert.equal(await flag('pitch'),staff.moved)
    assert.equal(await flag('tick'),8)
    await key('ArrowRight')
    const after=await download(page,el,'export')
    assert.deepEqual(readNotes(after).filter(n=>n.start>=3840&&n.start<5760).map(n=>[n.start,n.pitch,n.duration,n.velocity]),
      [[3960,staff.moved,600,73]])
    await canvas.focus()
    await key('Control+z')
    assert.equal(await flag('tick'),8)
    await key('Control+Shift+z')
    assert.equal(await flag('tick'),8.25)
    if(trial.n<2)await capture(page,trial,'navigated')
  }
  trial.result={start,staff,trackSamples,returned,p}
}
