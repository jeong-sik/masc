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
      const tick=bar*384
      events.push({kind:'channel',tick,bytes:[0x90+channel,pitch,90]},
        {kind:'channel',tick:tick+96,bytes:[0x80+channel,pitch,0]})
    }
    events.push({ kind:'meta', tick:384*64, type:0x2f, data:[] })
    return events
  })
  return Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, {ppq:96})))
}

const desktop={ width:1440, height:900 }, phone={ width:390,height:844 }
export async function benchmark(directory, run) {
  execFileSync('pnpm', ['install', '--frozen-lockfile', '--prod'], { cwd:root, stdio:'inherit' })
  const { studioCommand } = await import('../../tools/alphatex/studio-command.mjs')
  const baseline = await versions()
  const bytes = midiExample()
  const cases = []
  const specs = ['base','change'].map(mode => ({ mode,viewport:desktop }))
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
  const flag=async name=>el(name).inputValue().then(Number)
  const start=await dimensions()
  if(trial.n<2)await capture(page,trial,'layout')
  if(trial.touch){
    await el('roll').locator('.ms-key-zoom').tap()
    await settle(page)
    const frame=await el('document').boundingBox()
    const shownAtZoom=await app.locator('.ms-roll-readout').boundingBox()
    assert(shownAtZoom.y+shownAtZoom.height<=frame.y+frame.height+1)
    const large=await dimensions()
    const p=await points(canvas)
    assert(large.keyHeight>start.keyHeight)
    const x=p.x, y=p.top+25+large.keyHeight*6.5
    await page.touchscreen.tap(x,y)
    await settle(page)
    assert.equal(await flag('pitch'),60)
    assert(await el('delete').isEnabled())
    await capture(page,trial,'keys')
    const shown=await visibleReadout(app)
    const read=await readout(app)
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
    console.info('TOUCH',JSON.stringify({shown,read,moved}))
    assert(shown.fits&&shown.hits&&read.fit,'The note coordinates must be in the visible area')
    assert.deepEqual(read.cuts,[])
    trial.result={start,large,moved,read,shown}
    return
  }

  const p=await points(canvas)
  const x=p.x-p.beat/3+3, y=p.top+12
  await page.mouse.click(p.x,p.y)
  assert(await el('delete').isEnabled())
  const moved=await canvas.evaluate((node,{x,y})=>{
    for(let i=0;i<13;i++){
      const wheel=new WheelEvent('wheel',{deltaY:1,clientX:x,clientY:y,shiftKey:true,bubbles:true,cancelable:true})
      if(node.dispatchEvent(wheel))return false
    }
    return true
  },{x,y})
  assert(moved)
  await page.mouse.click(x,y)
  const here=await flag('seek')
  const expected=Math.trunc(13*96/p.beat)+Math.round(3*96/p.beat)
  if(change)assert(Math.abs(expected-here)<=1,JSON.stringify({here,expected,p}))
  await el('prev').click()
  const before=await points(canvas)
  await page.mouse.move(before.x+1.25*before.beat,before.y)
  await page.mouse.down()
  const shift=offset=>el('roll').evaluate((node,by)=>node.style.transform='translateY('+by+'px)',offset)
  await shift(21)
  await settle(page)
  await page.mouse.up()
  await settle(page)
  const placed=[await flag('tick'),await flag('pitch')]
  console.info('FINE', JSON.stringify({here,expected,placed}))
  await shift(0)
  if(change){
    assert.deepEqual(placed,[1.5,60])
    await settle(page)
    const q=await points(canvas)
    await page.mouse.move(q.x+1.25*q.beat,q.y)
    await page.mouse.down()
    await page.mouse.move(q.x+1.5*q.beat,q.y-3*q.row,{steps:9})
    await shift(24)
    await settle(page)
    await page.mouse.up()
    await shift(0)
    assert.match(await el("message").textContent(),/건반 위치/)
    assert.deepEqual([await flag('tick'),await flag('pitch')],placed)
    const bytes=await download(page,el,'export')
    assert.deepEqual(readNotes(bytes).slice(0,2).map(n=>[n.start,n.pitch,n.duration]),[[0,60,96],[144,60,24]])
  }
  trial.result={here,expected,placed,p}
}
