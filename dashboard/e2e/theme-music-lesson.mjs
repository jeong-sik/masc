import assert from 'node:assert/strict'
import { join } from 'node:path'
import { leaveFirst, putAway, takeEveryOut, takeOut } from './theme-music-buttons.mjs'

// In a bar the buttons, fields and menus are equally high, those on one line have
// one middle, and none lies over the next.
const checkBars = (app, width) => app.evaluate((root, width) => {
  for (const bar of root.querySelectorAll('.ms-appbar,.ms-transport,.ms-editor-bar,.ms-score-tools,.ms-edit-row,.ms-inspector')) {
    const boxes = [...bar.querySelectorAll('button,summary,select,input:not([type=range])')]
      .filter(el => el.checkVisibility() && !el.closest('.ms-popover > div'))
      .map(el => ({ name: el.dataset.el ?? el.dataset.tool ?? el.dataset.edit ?? el.textContent.trim(), box: el.getBoundingClientRect() }))
      .filter(({ box }) => box.width && box.height)
      .sort((a, b) => Math.abs(a.box.top - b.box.top) > 0.5 ? a.box.top - b.box.top : a.box.left - b.box.left)
    const wrong = boxes.filter(({ box }, i) => {
      const before = boxes[i - 1]?.box
      if (Math.abs(box.height - boxes[0].box.height) > 0.5) return true
      // A finger needs a phone's button to be as wide as it is high.
      if (width < 480 && box.width < box.height - 0.5) return true
      if (!before || box.top >= before.bottom) return false
      return Math.abs(box.top - before.top) > 0.5 || box.left < before.right - 1.5
    })
    if (wrong.length) throw new Error(width + ' ' + bar.className + ' ' + JSON.stringify(wrong))
  }
}, width)

// Each menu opens inside the screen, nothing cuts it off, and what is in it stays in it and is not squeezed.
const checkMenus = (app, width) => app.evaluate(async (root, width) => {
  for (const menu of root.querySelectorAll('.ms-popover')) {
    const button = menu.querySelector(':scope > summary')
    if (!button?.checkVisibility()) continue
    button.scrollIntoView({ block: 'center', inline: 'nearest' })
    menu.open = true
    // It fills its fields once the browser has reported it open.
    await new Promise(resolve => requestAnimationFrame(() => setTimeout(resolve)))
    const panel = menu.querySelector(':scope > div').getBoundingClientRect()
    const wrong = [...menu.querySelectorAll(':scope > div :is(button,select,input,label,output)')]
      .filter(el => el.checkVisibility())
      .map(el => ({ name: el.textContent.trim() || el.ariaLabel, box: el.getBoundingClientRect() }))
      .filter(({ name, box }) => box.left < panel.left - 0.5 || box.right > panel.right + 0.5 || name?.length > 1 && box.width < 16)
    const top = document.elementFromPoint(panel.left + panel.width / 2, panel.top + 8)
    const seen = menu.contains(top)
    menu.open = false
    if (!seen || panel.left < 0 || panel.right > innerWidth + 0.5 || wrong.length)
      throw new Error(width + ' ' + menu.textContent.trim().slice(0, 20) + ' ' + JSON.stringify({ seen, panel, wrong }))
  }
}, width)

// The buttons that change the view stay under the pointer, and V does the same.
async function checkViews(page, app, width) {
  const [roll, score] = ['rollView', 'scoreView'].map(name => app.locator('[data-el=' + name + ']'))
  await app.locator('[data-el=document]').evaluate(el => { el.scrollTop = 0 })
  await roll.click()
  const before = await score.boundingBox()
  await page.keyboard.press('v')
  assert.equal(await score.getAttribute('aria-pressed'), 'true')
  assert.deepEqual(await score.boundingBox(), before, width + ' the button for the score moved')
}

// Few buttons at first. One that is taken out stays, and one that is on is not hidden.
async function checkChoice(app, { el, directory }) {
  const metronome = el('metronome')
  const page=app.page()
  const survey={}
  const options=[['Shift+Tab','Tab'], ['Alt+Shift+Tab','Alt+Tab']]
  // Establish the runner's keyboard policy outside the app. The button
  // has no tabindex or script. Test both directions independently.
  const context=await page.context().browser().newContext()
  try {
    const plain=await context.newPage()
    await plain.setContent('<input id="before"><button id="switch">Switch</button><input id="after">')
    for(const [key,next] of options) {
      const go=async (start,stroke)=>{
        await plain.locator('#'+start).focus()
        await plain.keyboard.press(stroke)
        return await plain.evaluate(()=>document.activeElement.id)
      }
      survey[key]=[await go('after',key),await go('before',next)]
    }
    await plain.setContent('<input type="range" id="seek"><button id="toggle">Pulse</button><details><summary id="menu">Open</summary><input type="checkbox"></details><input id="after">')
    for(const [back,forward] of options){
      for(const [source,key] of [['menu',back],['seek',forward]]){
        await plain.locator('#'+source).focus()
        await plain.keyboard.press(key)
        console.info('CHOICE_HTML '+JSON.stringify({source,key,arrive:await plain.evaluate(()=>document.activeElement.id)}))
      }
    }
  } finally { await context.close() }
  await page.bringToFront()
  console.info('CHOICE_NATIVE '+JSON.stringify(survey))
  await metronome.evaluate(button => {
    const log = [], menu = button.closest('.music-studio').querySelector('[data-el=toolChoice]')
    const key = node => node && (node.dataset?.el || node.localName)
    for (const event of ['keydown','keyup','focusin','focusout','click','mousedown','pointerdown','toggle']) {
      document.addEventListener(event, e => {
        if (e.target !== button && !menu.contains(e.target) && !(e.relatedTarget instanceof Node && menu.contains(e.relatedTarget)) && button !== e.relatedTarget) return
        log.push([Math.round(performance.now()), e.type, key(e.target), e.key, e.detail, key(document.activeElement), e.relatedTarget && key(e.relatedTarget), button.matches(':focus-visible'),button.matches(':focus'),button.classList.contains('is-away'),button.getAttribute('aria-pressed'),menu.open])
      }, true)
    }
    window.choiceTrace = log
  })
  assert(!await metronome.isVisible())
  await takeOut(app, 'metronome')
  await metronome.click()
  await putAway(app, 'metronome')
  assert.equal(await metronome.getAttribute('aria-pressed'), 'true')
  await metronome.click()
  await metronome.waitFor({ state: 'hidden' })
  // The keyboard does not lose the button that it has just turned off.
  await takeOut(app, 'metronome')
  await metronome.press('Enter')
  const choice = el('toolChoice')
  await choice.locator('summary').press('Enter')
  await choice.locator('input[value=metronome]').press('Space')
  await choice.locator('summary').press('Escape')
  await metronome.press('Enter')
  assert.equal(await metronome.getAttribute('aria-pressed'), 'false')
  console.info('CHOICE_TRACE '+JSON.stringify(await metronome.evaluate(button => ({log:window.choiceTrace,active:document.activeElement.tagName,nativeFocus:button.matches(':focus-visible'),focus:document.activeElement===button,outline:getComputedStyle(button).outlineStyle,display:getComputedStyle(button).display}))))
  assert(await metronome.evaluate(button => button === document.activeElement))
  // Enter used the keyboard even when the preceding focus came from a script.
  // Space on that button keeps toggling it. The transport stays still.
  for (const state of ['true', 'false']) {
    await metronome.press('Space')
    assert.equal(await metronome.getAttribute('aria-pressed'), state)
    assert(await metronome.evaluate(button => button === document.activeElement))
  }
  await choice.locator('summary').focus()
  await metronome.waitFor({ state: 'hidden' })
  // Repeat by moving the focus with the keyboard after a pointer visit.
  await takeOut(app,'metronome')
  await metronome.click()
  await putAway(app,'metronome')
  assert.equal(await metronome.getAttribute('aria-pressed'),'true')
  await choice.locator('summary').focus()
  const realKeys=app.page().keyboard
  const status=()=>metronome.evaluate(el=>({active:el===document.activeElement,ring:el.matches(':focus-visible'),drawn:getComputedStyle(el).outlineStyle,pressed:el.getAttribute('aria-pressed')}))
  const paths=[]
  const where=()=>metronome.evaluate(node=>{
    const a=document.activeElement
    return {tag:a.tagName,id:a.dataset?.el||a.parentElement?.dataset?.el||a.id||a.getAttribute('type'),button:a===node,
     menu:node.closest('.music-studio').querySelector('[data-el=toolChoice]').open,style:getComputedStyle(node).display,focus:document.hasFocus()}
  })
  await page.evaluate(()=>{
    const log=window.directionTrace=[]
    const id=e=>e?.dataset?.el||e?.id||e?.parentElement?.dataset?.el||e?.tagName
    for(const event of ['keydown','keyup','focusin','focusout','blur','focus']){
      window.addEventListener(event,e=>{
        if(e.key&&e.key!=='Tab')return
        const row=[event,id(e.target),id(e.relatedTarget),id(document.activeElement),e.shiftKey,e.altKey,e.defaultPrevented]
        log.push(row)
        setTimeout(()=>row.push(e.defaultPrevented,id(document.activeElement)))
      },true)
    }
  })
  const trialPaths=[]
  // Compare only in this test context. Restore the toolbar before the real
  // keyboard exercise. No input handlers are added to production.
  const strong=options.find(([key])=>survey[key][0]==='switch')[0]
  const neighbors=[]
  const tool=choice.locator('summary')
  for(const variant of ['stock','prior','loop-inert','loop-hidden','loop-skip','loop-removed','loop-open-control','end-inert','others-inert','choice-marker','terse','seek','stock']){
    const undo=await metronome.evaluateHandle((node,variant)=>{
      const bar=node.closest('.ms-transport'),el=id=>bar.querySelector('[data-el='+id+']')
      const loop=el('loopMenu'),choice=el('toolChoice'),button=choice.querySelector('summary'),practice=node.parentElement
      const end=el('countIn'),panel=choice.querySelector('div')
      const after=[],set=(node,k,s)=>{const v=node.getAttribute(k);node.setAttribute(k,s);after.push(()=>v===null?node.removeAttribute(k):node.setAttribute(k,v))}
      const remove=child=>{
        const anchor=child.nextSibling,host=child.parentNode
        child.remove()
        after.push(()=>host.insertBefore(child,anchor))
      }
      if(variant==='prior')node.focus()
      if(variant==='seek')el('seek').focus()
      if(variant==='loop-inert')set(loop,'inert','')
      if(variant==='loop-hidden')set(loop,'hidden','')
      if(variant==='loop-skip')set(loop.querySelector('summary'),'tabindex','-1')
      if(variant==='loop-removed')remove(loop)
      if(variant==='loop-open-control')set(loop,'class','ms-popover ms-loop')
      if(variant==='end-inert')set(end,'inert','')
      if(variant==='others-inert')for(const e of bar.querySelectorAll('.is-away'))if(!e.getClientRects().length)set(e,'inert','')
      if(variant==='choice-marker')set(button,'tabindex',0)
      if(variant==='terse')remove(panel)
      return ()=>{ for(const revert of after.reverse())revert() }
    },variant)
    try{
      await tool.focus()
      const start=await where()
      await realKeys.press(strong)
      await page.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>r())))
      const got=await where()
      neighbors.push({variant,from:start.id,to:got.id,name:got.tag,found:got.button})
    }finally{
      await undo.evaluate(revert=>revert())
      await undo.dispose()
    }
  }
  console.info('CHOICE_NEAR '+JSON.stringify({strong,neighbors}))
  for (const source of ['pointer','escape','range','previous']) {
    for(const [back,forward] of options)trialPaths.push({back,forward,source})
  }
  for(const {back,forward,source} of trialPaths){
    if(source==='range')await el('seek').focus()
    else {
      if(source==='previous')await metronome.focus()
      await choice.locator('summary').focus()
      if(source==='escape'){
        await choice.locator('summary').press('Enter')
        await choice.locator('summary').press('Escape')
      }
    }
    await page.evaluate(()=>window.directionTrace.splice(0))
    const start=await where(),stops=[]
    const stroke=source==='range'?forward:back
    do {
      await realKeys.press(stroke)
      await page.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(()=>r()))))
      stops.push(await where())
    } while(!stops.at(-1).button&&stops.length<3&&survey[back][0]==='switch'&&stops.at(-1).id!==start.id)
    const events=await page.evaluate(()=>window.directionTrace.slice(-18))
    const route={back,forward,start,source,stroke,stops,steps:stops.length,last:await status()}
    paths.push(route)
    console.info('KEY_BOARD '+JSON.stringify({source,stroke,events}))
    console.info('CHOICE_ROUTE '+JSON.stringify(route))
    if(route.last.active)break
  }
  const {steps,back,forward,source,stroke,last:initial}=paths.at(-1)
  assert(steps&&initial.active,JSON.stringify(paths))
  const trace=[]
  for(const [key,on] of [['Enter','false'],['Space','true'],['Space','false']]){
     await realKeys.press(key)
     const value=await status()
     assert(value.active&&value.pressed===on,JSON.stringify(value))
     trace.push(value)
  }
  await realKeys.press(forward)
  await metronome.waitFor({state:'hidden'})
  console.info('CHOICE_KEYS '+JSON.stringify({steps,initial,trace,hidden:true,back,forward,source,stroke,paths,survey}))
  await el('toolChoice').locator('summary').click()
  await app.screenshot({ path: join(directory, 'desktop-music-buttons.png'), animations: 'disabled' })
  await el('toolChoice').locator('summary').click()
}

// A right click offers what can be done to the note under it, in sight on any screen.
async function checkContextMenu(page, app, { note, directory }) {
  const menu = app.locator('.ms-context-menu'), name = () => note(0).getAttribute('aria-label')
  for (const [device, width] of [['desktop', 1440], ['phone', 390]]) {
    await page.setViewportSize({ width, height: 844 })
    const before = await name()
    await note(0).click({ button: 'right' })
    await menu.waitFor()
    const box = await menu.boundingBox()
    assert(box.x >= 0 && box.y >= 0 && box.x + box.width <= width && box.y + box.height <= 844, width + ' ' + JSON.stringify(box))
    await app.screenshot({ path: join(directory, device + '-music-right-click.png'), animations: 'disabled' })
    await menu.getByRole('menuitem', { name: '반음 올리기' }).click()
    await menu.waitFor({ state: 'hidden' })
    assert.notEqual(await name(), before)
    await page.keyboard.press('Control+z')
    assert.equal(await name(), before)
  }
  await page.setViewportSize({ width: 1440, height: 900 })
  // A fret that is being typed waits for the menu. It goes in once a field outside is
  // pressed, and that field then has the focus.
  const el = key => app.locator('[data-el=' + key + ']'), before = await name()
  await note(0).click()
  await page.keyboard.press('i')
  await note(0).click()
  await page.keyboard.press('7')
  await note(0).click({ button: 'right' })
  await menu.waitFor()
  assert.equal(await name(), before)
  await el('velocity').click()
  await menu.waitFor({ state: 'hidden' })
  assert.notEqual(await name(), before)
  assert(await el('velocity').evaluate(field => field === document.activeElement))
  await el('undo').click()
  assert.equal(await name(), before)
  await el('cancelProperties').click()
}

// Two versions of a bar change places in the score and stay within reach on a phone.
async function checkVersions(page, app, { edit, bar, note, directory }) {
  const version = name => app.locator('[data-take=' + name + ']')
  const pitch = () => note(0).getAttribute('aria-label')
  await takeOut(app, 'semitone')
  await bar(1)
  const before = await pitch()
  await edit('compare').press('Enter')
  assert(await version('A').evaluate(button => button === document.activeElement))
  await version('A').evaluate(button => button.blur())
  assert(await page.evaluate(() => document.activeElement === document.body))
  await page.keyboard.press('b')
  assert.equal(await version('B').getAttribute('aria-pressed'), 'true')
  await note(0).click()
  await edit('up').click()
  const after = await pitch()
  assert.notEqual(after, before)
  const pressed=async name=>assert.equal(await version(name).getAttribute('aria-pressed'),'true')
  const flag=name=>app.locator('[data-el='+name+']')
  const armed=()=>flag('play').evaluate(el=>el.dataset.mode)
  const active=()=>app.locator('[data-el=play][data-mode=playing]').waitFor({timeout:18000})
  const trace=await page.evaluateHandle(()=>{
    const sent=[],input=[]
    const begin=e=>input.push({when:performance.now(),kind:e.type,code:e.code,take:e.target?.closest?.('[data-take]')?.dataset.take})
    for(const kind of ['keydown','pointerdown'])document.addEventListener(kind,begin,true)
    const post=MessagePort.prototype.postMessage
    MessagePort.prototype.postMessage=function(order,...args){
       const at=performance.now()
       let row
       if(order?.song?.repeat&&order?.song?.line){
          const {from,upto}=order.song.repeat
          const {time,messages}=order.song.line
          const attack=[]
          for(let i=0;i<time.length;i++){
             const status=messages[i*4+1]
             if((status&240)===144&&messages[i*4+3])attack.push(messages[i*4+2])
          }
          row={op:order.kind,from,upto,attack,when:at,late: +(at-(input.at(-1)?.when??at)).toFixed(2)}
       }
       const result=post.call(this,order,...args)
       if(row)sent.push(row)
       return result
    }
    return {sent,input,stop:()=>{
       MessagePort.prototype.postMessage=post
       for(const kind of ['keydown','pointerdown'])document.removeEventListener(kind,begin,true)
    }}
  })
  const observed=[]
  const signal=async name=>{
     const previous=observed.length
     const check=await page.waitForFunction(({t,n})=>t.sent.length>n,{t:trace,n:previous},{timeout:16000})
     await check.dispose()
     await active()
     const latest=await trace.evaluate(t=>t.sent.at(-1))
     assert(latest.upto>latest.from&&latest.attack.length>0,JSON.stringify(latest))
     const reading={name,...latest,mode:await armed()}
     observed.push(reading)
     console.info('TAKE_STEP '+JSON.stringify(reading))
     return reading
  }
  await page.keyboard.press('a')
  assert.equal(await version('A').getAttribute('aria-pressed'), 'true')
  assert.equal(await pitch(), before)
  const original=await signal('A')
  await version('B').click()
  assert.equal(await pitch(), after)
  const next=await signal('B')
  assert.notDeepEqual(next.attack,original.attack)
  const flip=async dest=>{
    await page.keyboard.press('v')
    await app.locator('[data-el='+dest+'][aria-pressed=true]').waitFor({timeout:6000})
    assert.equal(await armed(),'playing')
  }
  await flip('rollView')
  await pressed('B')
  await page.keyboard.press('c')
  await pressed('C')
  assert.equal(await armed(),'playing')
  await app.screenshot({path:join(directory,'desktop-music-compare-roll.png'),animations:'disabled'})
  await page.keyboard.press('a')
  await pressed('A')
  assert.deepEqual((await signal('A')).attack,original.attack)
  await page.keyboard.press('b')
  await pressed('B')
  assert.deepEqual((await signal('B')).attack,next.attack)
  await flip('scoreView')
  assert.equal(await pitch(),after)
  const events=await trace.evaluate(t=>{t.stop();return {sent:t.sent,input:t.input}})
  await trace.dispose()
  assert.equal(events.sent.length,4,JSON.stringify(events))
  assert(events.sent.every(r=>r.from===original.from&&r.upto===original.upto))
  assert.equal(original.op,'play')
  assert(events.sent.slice(1).every(r=>r.op==='change'),JSON.stringify(events))
  console.info('TAKE_RUN '+JSON.stringify({before,after,observed,events}))
  await app.locator('[data-el=stop]').click()
  await app.screenshot({ path: join(directory, 'desktop-music-compare.png'), animations: 'disabled' })
  await page.setViewportSize({ width: 390, height: 844 })
  for (const name of ['A', 'B', 'C']) {
    const box = await version(name).boundingBox()
    assert(box.x >= 0 && box.x + box.width <= 390 && box.height >= 44, name + ' ' + JSON.stringify(box))
  }
  await app.screenshot({ path: join(directory, 'phone-music-compare.png'), animations: 'disabled' })
  await page.setViewportSize({ width: 1440, height: 900 })
  await app.locator('[data-t=end]').click()
  await version('A').waitFor({ state: 'hidden' })
  assert.equal(await pitch(), after)
  console.info('TAKE_FINISHED '+JSON.stringify({before,after,final:await pitch(),active:await armed()}))
}

// Follow the whole lesson with a real pointer and keyboard. It reaches note
// entry, dragging a length, ties, bars, meter, keys, playback and the scales.
export async function checkLesson(page, app, directory) {
  const el = key => app.locator('[data-el="' + key + '"]')
  const edit = key => app.locator('[data-edit="' + key + '"]')
  const lesson = key => app.locator('[data-lesson="' + key + '"]')
  const tool = key => app.locator('[data-tool="' + key + '"]')
  const shot = name => app.screenshot({ path: join(directory, 'desktop-music-' + name + '.png'), animations: 'disabled' })
  const reach = number => lesson('title').filter({ hasText: number + '/10' }).waitFor()
  const note = index => el('paper').locator('[data-note-id]').nth(index)
  // The browser reports an opened menu a moment later, and only then does the menu
  // fill its fields from the score. What is typed before that is lost.
  const open = async menu => {
    const filled = menu.evaluate(el => new Promise(resolve => el.addEventListener('toggle', function opened() {
      if (!el.open) return
      el.removeEventListener('toggle', opened)
      resolve()
    })))
    await menu.locator('summary').click()
    await filled
  }
  const bar = async number => {
    await open(tool('jump'))
    await tool('from').fill(String(number))
    await tool('until').fill('')
    await tool('chooseBars').locator('button[type=submit]').click()
    await tool('scope').filter({ hasText: number + '마디' }).waitFor()
    assert(!await tool('jump').evaluate(menu => menu.open))
    // A picked note already displays the same bar number. Jumping to
    // that bar must also release the note and expose the bar actions.
    assert(await edit('after').isVisible())
    console.info('TAKE_JUMP '+JSON.stringify({number,notes:await el('paper').locator('[data-note-id].is-picked').count()}))
  }
  await el('startLesson').click()
  await reach(1)
  for (const key of ['3', 'Enter', '5', 'Enter']) await page.keyboard.press(key)
  await reach(2)
  await note(0).click()
  await edit('longer').waitFor()
  assert(await edit('longer').evaluate(button => button.classList.contains('is-lesson-target')))
  await shot('note-picked')
  // The toolbar button starts put away. The selected note itself opens the fields.
  assert(!await tool('properties').isVisible())
  // Leave TAB for the fields without pressing Enter after the fret.
  await page.keyboard.press('5')
  await el('noteName').click()
  assert(await el('pitch').evaluate(input => input === document.activeElement && input.valueAsNumber === 69))
  await el('cancelProperties').click()
  assert(await el('paper').evaluate(node => node === document.activeElement))
  assert(!await el('noteValues').isVisible())
  await page.keyboard.press('Control+z')
  assert.equal(await el('pitch').inputValue(), '67')
  const grip = await el('paper').locator('[data-grip]').first().boundingBox()
  await page.mouse.move(grip.x + grip.width / 2, grip.y + grip.height / 2)
  await page.mouse.down()
  await page.mouse.move(grip.x + 40, grip.y + grip.height / 2, { steps: 5 })
  await page.mouse.move(grip.x + 90, grip.y + grip.height / 2, { steps: 5 })
  await page.mouse.up()
  await reach(3)
  await page.keyboard.press('Control+z')
  await reach(4)
  await note(0).click()
  // Pressing the same button again must hit the same button, also once a message is shown.
  const still = await edit('hold').boundingBox()
  for (let presses = 0; presses < 8 && (await lesson('title').textContent()).includes('4/10'); presses++) await edit('hold').click()
  await reach(5)
  assert(await el('message').isVisible())
  assert.deepEqual(await edit('hold').boundingBox(), still)
  await shot('tied-over-the-bar')
  await bar(1)
  await edit('after').click()
  await reach(6)
  await bar(1)
  await el('copyNotes').click()
  await bar(2)
  await el('pasteNotes').click()
  await reach(7)
  await open(edit('meterMenu'))
  await edit('meterChoices').getByRole('button', { name: '3/4', exact: true }).click()
  await shot('meter')
  await edit('beats').focus()
  await edit('meterOn').click()
  await reach(8)
  await bar(1)
  await open(edit('signMenu'))
  await edit('sign').selectOption('G major')
  await edit('signOn').click()
  await reach(9)
  assert(await el('paper').locator('[data-key-sign]').count() > 0)
  await shot('key-and-meter')
  await el('play').click()
  await reach(10)
  await el('stop').click()
  await el('scales').click()
  // The page moves as the panel opens. Playwright misses a button that moves under
  // the pointer, and then scrolls the page to another place to press it again.
  await page.waitForFunction(() => {
    const panel = document.querySelector('[data-el=scalePractice]'), view = panel.closest('[data-el=document]')
    return panel.open && panel.getBoundingClientRect().bottom <= view.getBoundingClientRect().bottom + 1
  })
  await app.locator('[data-scale=run]').click()
  const lit = app.locator('[data-el=scalePractice] .is-sounding').first()
  await lit.waitFor()
  // The neck has to be in sight, clear of the lesson that lies under it.
  const [place, coach] = [await lit.boundingBox(), await el('lesson').boundingBox()]
  assert.ok(place.y >= 0 && place.y + place.height <= coach.y, 'the place to play is in sight')
  await lesson('skip').waitFor({ state: 'hidden' })
  await shot('scale-practice')
  await app.locator('[data-scale=run]').click()
  await app.locator('[data-el=scalePractice] .is-sounding').waitFor({ state: 'detached' })
  // The menu that asks a Keeper is the last of its row and as wide as any.
  assert(await edit('varyMenu').isVisible())
  await checkChoice(app, { el, directory })
  for (const choose of [leaveFirst, takeEveryOut]) {
    await page.setViewportSize({ width: 1440, height: 844 })
    await choose(app)
    for (const width of [1440, 1180, 1024, 860, 390]) {
      await page.setViewportSize({ width, height: 844 })
      await checkBars(app, width)
      await checkMenus(app, width)
      await checkViews(page, app, width)
    }
  }
  await tool('clear').click()
  await leaveFirst(app)
  // Between the row above the score and the lesson below it.
  await note(0).evaluate(el => el.scrollIntoView({ block: 'center' }))
  // The row above the score has other buttons now. A click must not move the note.
  const pressed = await note(0).boundingBox()
  await page.mouse.click(pressed.x + pressed.width / 2, pressed.y + pressed.height / 2)
  await edit('longer').waitFor()
  const held = await note(0).boundingBox()
  assert(Math.abs(held.y - pressed.y) < 2, JSON.stringify({ pressed, held }))
  // The note and its action must both be in reach without a second scroll.
  for (const target of [note(0), el('noteDetails'), el('pickedTime')]) {
    assert(await target.evaluate(node => {
      const rect = node.getBoundingClientRect()
      const view = node.closest('[data-el=document]').getBoundingClientRect()
      return rect.top >= view.top && rect.bottom <= view.bottom &&
        node.contains(document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2))
    }))
  }
  await checkBars(app, 390)
  await app.screenshot({ path: join(directory, 'phone-music-note-picked.png'), animations: 'disabled' })
  await lesson('close').click()
  await el('lesson').waitFor({ state: 'hidden' })
  // The bottom navigation used to intercept the second line on a short phone.
  await page.setViewportSize({ width: 320, height: 568 })
  await note(0).evaluate(node => node.scrollIntoView({ block: 'center' }))
  await note(0).click()
  const time = await el('pickedTime').boundingBox()
  await page.mouse.click(time.x + time.width / 2, time.y + time.height / 2)
  assert(await el('pitch').evaluate(input => input === document.activeElement))
  await el('pitch').press('Escape')
  await page.setViewportSize({ width: 390, height: 844 })
  // The manual fits the screen of a phone, and one task of it can be tried.
  await el('manualMenu').locator('summary').click()
  const sheet = await el('manualMenu').locator(':scope > div').boundingBox()
  assert(sheet.x >= 0 && sheet.x + sheet.width <= 390 && sheet.y + sheet.height <= 844, JSON.stringify(sheet))
  await app.screenshot({ path: join(directory, 'phone-music-manual.png'), animations: 'disabled' })
  await page.setViewportSize({ width: 1440, height: 900 })
  await shot('manual')
  await app.locator('[data-step=hold]').click()
  await reach(4)
  await lesson('close').click()
  await el('lesson').waitFor({ state: 'hidden' })
  await checkContextMenu(page, app, { note, directory })
  await checkVersions(page, app, { edit, bar, note, directory })
}
