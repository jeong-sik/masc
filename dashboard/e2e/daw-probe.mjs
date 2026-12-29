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
  const specs = ['change'].map(mode => ({ mode,viewport:desktop }))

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

export async function trialPage(page,app,trial){
 const {el,canvas}=await renderMidi(page,app,trial)
 const variants=await app.evaluate(async studio=>{
   const get=id=>studio.querySelector('[data-el='+id+']')
   const style=document.createElement('style')
   document.head.append(style)
   const doc=get('document')
   const grid='.ms-document:not(.is-scoring,.has-track-height) .ms-arrangement:has([data-el=trackSize]:not([hidden]))'
   const rules={
     now:'',
     short:grid+'{min-height:78px}',
     rows:grid+'{min-height:78px;grid-template-rows:max-content minmax(35px,1fr) max-content}',
     keys:'.ms-editor .ms-roll { min-height:16rem } .ms-editor .ms-roll.is-enlarged{min-height:21rem}',
     both:grid+'{min-height:78px;grid-template-rows:max-content minmax(35px,1fr) max-content} .ms-editor .ms-roll { min-height:16rem } .ms-editor .ms-roll.is-enlarged{min-height:21rem}',
     blocks:grid+'{min-height:78px;grid-template-rows:max-content minmax(35px,1fr) max-content} .ms-edit-zone,.ms-editor { min-height:min-content } .ms-editor .ms-roll { min-height:16rem } .ms-editor .ms-roll.is-enlarged{min-height:21rem}',
     cap:'.ms-document:not(.is-scoring,.has-track-height) .ms-arr-rows{max-height:clamp(70px,100cqh - 34rem,235px)} .ms-document:not(.is-scoring,.has-track-height):has(.ms-roll.is-enlarged) .ms-arr-rows{max-height:clamp(70px,100cqh - 39rem,235px)}'
   }
   const box=node=>node.getBoundingClientRect()
   const frame=()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(()=>r())))
   const result=[]
   for(const large of [false,true]){
     if(large)studio.querySelector('.ms-key-zoom').click()
     await frame()
     for(const [name,css] of Object.entries(rules)){
       style.textContent=css
       doc.scrollTop=0
       await frame()
       const area=studio.querySelector('.ms-arrangement'), editor=studio.querySelector('.ms-edit-zone')
       const a=getComputedStyle(area)
       result.push({large,name,shrink:a.flexShrink,min:a.minHeight,gh:a.gridTemplateRows,doc:doc.clientHeight,overflow:doc.scrollHeight-doc.clientHeight,
        tracks:get('tracks').clientHeight,zone:box(editor).height,available:box(doc).bottom-box(editor).top,
        roll:box(get('roll')).height,offset:box(doc).bottom-box(get('velocity')).bottom})
     }
     style.textContent=''
   }
   style.remove()
   return result
 })
 trial.result={variants}
}
