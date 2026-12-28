// Original A12 installed-product browser journey, with no mocked API responses.
import { chromium } from 'playwright'
import { existsSync, readFileSync, symlinkSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { createHash } from 'node:crypto'
import { strict as assert } from 'node:assert'
let input = ''
for await (const chunk of process.stdin) input += chunk
const { origin, workspace, output, phase, sourceSha, controls, invalidSources, scenario } = JSON.parse(input)
assert.ok(['board', 'notes'].includes(scenario))
const url = new URL(origin)
assert.equal(url.hostname, '127.0.0.1')
assert.equal(url.protocol, 'http:')
assert.ok(['preset', 'refusals'].includes(phase))
// Playwright owns Chromium's process group, including when it is detached from Node.
const browser = await chromium.launch({ headless: true, handleSIGTERM: true, handleSIGINT: true })
const context = await browser.newContext({ viewport: { width: 1600, height: 1050 } })
// Browser assets may only come from this owned product server, never a provider.
await context.route('**/*', route => new URL(route.request().url()).origin === origin
  ? route.continue() : route.abort('blockedbyclient'))
const page = await context.newPage()
const receipt = { phase, sourceSha, passed: false, checks: [], httpReadbacks: [], screenshots: {}, menus: {} }
const presetId = 'preset-it-studio'
let stage = 'local-login'
let check = 'local-login-status'
function verify(id, assertion) {
  check = id
  assertion()
  receipt.checks.push(id)
}
async function capture(name, fullPage = false) {
  check = `${name}-screenshot`
  const bytes = await page.screenshot({ path: `${output}/${name}.png`, fullPage })
  receipt.screenshots[name] = createHash('sha256').update(bytes).digest('hex')
}
// Exercise the installed UI against the same Board that the TUI opens.
async function directBoard(csrfToken) {
  const calls = { preview: 0, direct: 0, regular: 0, replies: 0, files: 0, errors: 0, limited: 0 }
  receipt.directCalls = calls
  const begin = task => {
    stage = check = 'direct-' + task
    writeFileSync(output + '/direct-' + phase + '-progress.json', JSON.stringify({
      stage, calls, checks: receipt.checks.filter(c => c.startsWith('direct-')),
    }))
  }
  const passed = id => receipt.checks.push('direct-' + id)
  const call = async (path, value) => page.evaluate(async ({ path, value, csrfToken }) => {
    const answer = await fetch(path, {
      method:'POST', credentials:'same-origin', redirect:'error',
      headers:{'content-type':'application/json', 'x-masc-csrf-token':csrfToken},
      body: JSON.stringify(value),
    })
    return { status: answer.status, result: await answer.json() }
  }, { path, value, csrfToken })
  const query = async (query,variables = {}) => {
    const answer = await call('/graphql', { query, variables })
    assert.equal(answer.status,200)
    assert.deepEqual(answer.result.errors??[],[])
    return answer.result.data
  }
  const boardUrl = origin + '/dashboard/#/knowledge/board'
  const button = (s,name)=>s.getByRole('button',{name,exact:true})
  const list = page.getByLabel('게시글 목록',{exact:true})
  const post = page.getByLabel('게시글 상세',{exact:true})
  const form = list.getByRole('form',{name:'새 게시글 작성'})
  const title = 'WarehouseManifest'
  const request = 'Please count the pallets'
  const reply = 'Confirmed from dashboard'
  const fromTerminal = 'Confirmed from terminal'
  const personal = 'east-checker'
  const narrow = { width:390,height:844 }
  const wide = { width:1440,height:960 }
  page.setDefaultTimeout(15000)
  page.on('pageerror',()=>{calls.errors++})
  page.on('response',res=>{ if(res.status()===429) calls.limited++ })
  const previews = []
  receipt.diagnostic={ previews }
  page.on('request',r=>{
    const url=new URL(r.url())
    if (url.origin!==origin) return
    if(r.method()==='POST' && url.pathname==='/api/v1/attachments')calls.files++
    if(url.pathname!=='/graphql')return
    const body=r.method()==='POST'?r.postDataJSON():undefined
    const operation=body?.operationName ?? url.searchParams.get('operationName')
    switch(operation){
      case 'BoardDirectRecipientsQuery':
        calls.preview++
        previews.push({method:r.method(),emptyQuery:url.search==='',hasTitle:typeof body?.variables?.title==='string',hasBody:typeof body?.variables?.body==='string'})
        break
      case 'BoardDirectCreateMutation':calls.direct++;break
      case 'BoardPostComposerCreateMutation':calls.regular++;break
      case 'BoardCommentWriteMutation':calls.replies++;break
    }
  })
  begin(phase+'-board')
  await page.setViewportSize(narrow)
  await page.goto(boardUrl,{waitUntil:'domcontentloaded'})
  await button(list,'하위 게시판 만들기').waitFor()
  if(phase==='preset'){
    begin('create-keeper')
    const create=await call('/api/v1/auth/keepers',{keeper_id:personal,instructions:'Record the warehouse inspection.'})
    receipt.diagnostic.keeperStatus=create.status
    assert.ok([200,201].includes(create.status))
    assert.equal(create.result.keeper_id,personal)
    assert.equal(create.result.record,'made')
    passed('keeper-created-without-runtime')
  }
  begin('real-recipient')
  const account=await query('query IsolatedRecipients { personalKeepers { keeperId engineName runtimeId } }')
  const target=account.personalKeepers.find(k=>k.keeperId===personal)
  assert.ok(target?.engineName)
  assert.equal(target.runtimeId,null)
  const keeper=target.engineName
  const read = async (id,expectedTitle,text,comments) => {
    const data = await query('query ConfirmOne($id:String!) { boardPost(id:$id) { __typename ... on BoardPost { postId visibility title body audience { __typename ... on BoardAudienceTargets { targets } } comments(last:10) { edges { node { commentId content } } } } } }',{id})
    const p=data.boardPost
    assert.equal(p.__typename,'BoardPost')
    assert.equal(p.postId,id)
    assert.equal(p.title,expectedTitle)
    assert.equal(p.visibility,'DIRECT')
    assert.deepEqual(p.audience.targets,[keeper])
    assert.equal(p.body,text)
    assert.deepEqual(p.comments.edges.map(e=>e.node.content),comments)
    return {id:p.postId,visibility:p.visibility,targets:p.audience.targets,comments:p.comments.edges.map(e=>e.node.commentId)}
  }
  const sentText='@'+keeper+'\n'+request
  const privateInput = join(dirname(workspace), 'lost-direct-request.json')
  const submissionResult = async input => {
    const answer = await query(`mutation FindSend($input:CreateDirectBoardPostInput!) {
      createDirectBoardPost(input:$input) {
        __typename ... on BoardPostCreated { post { id postId } }
      }
    }`, {input})
    return answer.createDirectBoardPost
  }
  const onlyPost = async (id) => {
    const { boardPosts: feed } = await query(`query InspectSends {
      boardPosts(first:12, sortBy:RECENT, excludeSystem:true) {
        unreadableSources edges { node { title postId } }
      }
    }`)
    assert.deepEqual(feed.unreadableSources, [])
    assert.deepEqual(feed.edges.map(e=>e.node).filter(p=>p.title===title).map(p=>p.postId), [id])
  }
  receipt.directFixture=keeper
  if (phase==='preset'){
    begin('browser-create')
    await list.getByRole('button',{name:/새 글/}).click()
    await form.getByRole('radio',{name:'지정한 수신자',exact:true}).check()
    await form.getByPlaceholder('제목',{exact:true}).fill(title)
    await form.getByPlaceholder(/Markdown 본문/).fill(request)
    await button(form,'내 Keeper 고르기').click()
    const [id] = await form.getByRole('combobox',{name:'내 Keeper 추가',exact:true}).selectOption({label:personal})
    assert.equal(id,keeper)
    await button(form,'수신자 확인').click()
    await form.getByText('수신자 '+personal+' (@'+keeper+')',{exact:true}).waitFor()
    const sent = []
    const leaveWhileWaiting=output.endsWith('/run-2')
    const originalDocument=await page.evaluate(()=>performance.timeOrigin)
    let freeFirstReply
    const away=new Promise(resolve=>{ freeFirstReply=resolve })
    const visitWiki=async()=>{
      begin('leaving-board')
      await page.evaluate(()=>{ location.hash='#/knowledge/wiki' })
      await page.getByLabel('Wiki 보기',{exact:true}).waitFor()
      await list.waitFor({state:'detached'})
      await capture('direct-away')
    }
    const backToBoard=async()=>{
      begin('returning-to-board')
      await page.evaluate(()=>{ location.hash='#/knowledge/board' })
      await button(list,'하위 게시판 만들기').waitFor()
      assert.equal(await page.evaluate(()=>performance.timeOrigin),originalDocument)
    }
    // Let the installed handler finish. Lose only its first HTTP reply.
    await page.route(origin + '/graphql', async route => {
      const request = route.request()
      if (request.method() !== 'POST' || request.postDataJSON()?.operationName !== 'BoardDirectCreateMutation') {
        return route.fallback()
      }
      const response = await route.fetch({ maxRedirects: 0, maxRetries: 0 })
      const value = await response.json()
      const creation = value.data?.createDirectBoardPost
      sent.push({ input:request.postDataJSON().variables.input, status:response.status(),
        outcome:creation?.__typename, node:creation?.post?.id, errors:value.errors?.length ?? 0 })
      if (sent.length === 1) {
        if(leaveWhileWaiting)await away
        return route.abort('failed')
      }
      return route.fulfill({ response })
    })
    const outbound=page.waitForRequest(r=>r.url()===origin+'/graphql' && r.method()==='POST'
      && r.postDataJSON()?.operationName==='BoardDirectCreateMutation')
    await button(form,'이 수신자에게 게시').click()
    await outbound
    if(leaveWhileWaiting){
      try{
        await visitWiki()
        await backToBoard()
        await list.getByText('게시 결과를 기다리고 있습니다.',{exact:true}).waitFor()
        await capture('direct-waiting')
        passed('remounted-during-flight')
      }finally{
        freeFirstReply()
      }
    }else{
      begin('response-lost')
      await button(form,'전송 결과 확인').waitFor()
      assert.equal(await form.getByPlaceholder(/Markdown 본문/).inputValue(),request)
      await capture('direct-lost-response')
      await visitWiki()
      await backToBoard()
      passed('remounted-after-loss')
    }
    begin('recover-on-return')
    const offer=list.getByRole('button',{name:/이전 글 전송 결과 확인/})
    await offer.waitFor()
    assert.equal(await form.count(),0)
    assert.equal(await list.getByRole('region',{name:'이전 글 전송 확인'}).count(),0)
    await capture('direct-return')
    assert.equal(sent.length, 1)
    const first = sent[0]
    assert.equal(first.status, 200)
    assert.equal(first.errors, 0)
    assert.equal(first.outcome,'BoardPostCreated')
    assert.ok(first.node)
    assert.equal(first.input.submission.mode,'PUBLISH')
    assert.equal(first.input.body,sentText)
    assert.equal(first.input.title,title)
    assert.deepEqual(first.input.confirmedTargets,[keeper])
    passed('dropped-confirmed-response')
    await offer.click()
    assert.equal(await form.getByPlaceholder('제목',{exact:true}).inputValue(),'')
    assert.equal(await form.getByPlaceholder(/Markdown 본문/).inputValue(),'')
    const history = form.getByRole('region',{name:'이전 글 전송 확인'})
    await history.locator('summary').filter({hasText:title}).click()
    const checkSend = button(history,title+' 전송 결과 확인')
    await checkSend.scrollIntoViewIfNeeded()
    assert.equal(await history.locator('p').textContent(),sentText)
    assert.ok(await history.evaluate(box => box.scrollWidth <= box.clientWidth + 1))
    await capture('direct-previous-send')
    if (output.endsWith('/run-1')) {
      begin('check-after-navigation')
      await checkSend.click()
      await history.waitFor({state:'hidden'})
      await button(form,'취소').click()
    } else {
      assert.ok(output.endsWith('/run-2'))
      begin('recover-with-another-draft')
      const nextTitle = 'Second count'
      const nextBody = 'Leave the second draft here'
      const caption = form.getByPlaceholder('제목',{exact:true})
      const body = form.getByPlaceholder(/Markdown 본문/)
      await caption.fill(nextTitle)
      await body.fill(nextBody)
      await form.getByRole('radio',{name:'지정한 수신자',exact:true}).check()
      await checkSend.scrollIntoViewIfNeeded()
      await checkSend.click()
      await history.waitFor({state:'hidden'})
      assert.equal(await caption.inputValue(),nextTitle)
      assert.equal(await body.inputValue(),nextBody)
      assert.ok(await form.getByRole('radio',{name:'지정한 수신자',exact:true}).isChecked())
      await button(form,'취소').click()
      passed('previous-send-kept-the-new-draft')
    }
    await form.waitFor({ state:'hidden' })
    assert.equal(await offer.count(),0)
    passed('lookup-cleared-after-navigation')
    assert.equal(sent.length, 2)
    const recovered = sent[1]
    assert.deepEqual(recovered.input,{...first.input,submission:{...first.input.submission,mode:'RECOVER'}})
    assert.equal(recovered.status, 200)
    assert.equal(recovered.errors, 0)
    assert.equal(recovered.node, first.node)
    assert.equal(recovered.outcome,'BoardPostCreated')
    writeFileSync(privateInput,JSON.stringify(recovered.input),{ flag:'wx', mode:0o600 })
    passed('same-request-same-post')
    await list.getByText(title,{exact:true}).click()
    await post.getByText(title,{exact:true}).waitFor()
    const number=await post.locator('.kn-board-reference code').getAttribute('title')
    assert.ok(number)
    receipt.fromDashboard=await read(number,title,sentText,[])
    await onlyPost(number)
    assert.deepEqual(calls,{preview:1,direct:2,regular:0,replies:0,files:0,errors:0,limited:0})
    assert.deepEqual(previews,[{method:'POST',emptyQuery:true,hasTitle:true,hasBody:true}])
    passed('selected-and-saved')
  }else{
    begin('read-terminal-reply')
    const initial=JSON.parse(readFileSync(output+'/preset-result.json','utf8'))
    const terminal=JSON.parse(readFileSync(output+'/terminal-preset.json','utf8'))
    assert.equal(initial.directFixture,keeper)
    await list.getByText(title,{exact:true}).click()
    await post.getByText(fromTerminal,{exact:true}).waitFor()
    const number=await post.locator('.kn-board-reference code').getAttribute('title')
    assert.equal(number,initial.fromDashboard.id)
    const original = JSON.parse(readFileSync(privateInput,'utf8'))
    const replay = await submissionResult(original)
    assert.equal(replay.__typename, 'BoardPostCreated')
    assert.equal(replay.post.postId, number)
    const retry = await submissionResult({...original,submission:{...original.submission,mode:'PUBLISH'}})
    assert.equal(retry.post.postId, number)
    const changed = await submissionResult({...original, body:original.body+' changed',
      submission:{...original.submission,mode:'PUBLISH'}})
    assert.equal(changed.__typename, 'BoardWriteFailed')
    await onlyPost(number)
    passed('lookup-repeat-mismatch-after-restart')
    receipt.fromDashboard=await read(number,title,sentText,[fromTerminal])
    await capture('direct-terminal-comment')
    passed('terminal-comment-in-dashboard-after-restart')
    begin('reply-to-terminal')
    await page.setViewportSize(wide)
    const sent=terminal.board.direct
    await list.getByText(sent.title,{exact:true}).click()
    await post.getByText(sent.title,{exact:true}).waitFor()
    assert.equal(await post.locator('.kn-board-reference code').getAttribute('title'),sent.postId)
    await post.getByRole('textbox').fill(reply)
    await button(post,'댓글 등록').click()
    await post.getByText(reply,{exact:true}).waitFor()
    await capture('direct-dash-comment')
    receipt.fromTerminal=await read(sent.postId,sent.title,sent.body,[reply])
    assert.deepEqual(calls,{preview:0,direct:0,regular:0,replies:1,files:0,errors:0,limited:0})
    passed('dashboard-reply-to-terminal')
  }
  begin(phase+'-complete')
}
const query = `query A12Readback { patchbay {
  templates { templateId card { order } patch {
    id enabled cables { id fromJack toJack }
    utilities { id kind fusionPreset modelSeat { order minAnswered } }
  } }
  refusedTemplates { reason }
  patches { id enabled cables { id fromJack toJack } }
  refusedPatches { idOrFile reason }
} }`
async function checkDrawing(id, cables) {
  check = id
  await page.getByTestId('patchbay-cable-task-to-review').waitFor()
  const ids = await page.locator('[data-cable-id]').evaluateAll(nodes => nodes.map(n => n.dataset.cableId))
  verify(id, () => assert.deepEqual([...ids].sort(), cables.map(cable => cable.id).sort()))
  return ids
}

// A control can fit the editor while its caption wraps one character at a
// time or the native select hides the end of the chosen option. Measure
// both with the installed fonts and the browser's own select decorations.
async function measureFields(editor, phase, width) {
  check = phase
  await page.evaluate(() => document.fonts.ready.then(() => undefined))
  const layout = await editor.evaluate(root => {
    const bounds = root.getBoundingClientRect()
    const fields = []
    for (const input of root.querySelectorAll('input[type=text], input[type=number], select')) {
      const box = input.getBoundingClientRect()
      const label = input.labels[0]
      const caption = [...label.childNodes].find(n => n.nodeType === Node.TEXT_NODE && n.textContent.trim())
      const range = document.createRange()
      range.selectNodeContents(caption)
      const intrinsicWidth = probe => {
        probe.style.cssText = 'position:absolute;visibility:hidden;white-space:nowrap;width:max-content;max-width:none'
        label.append(probe)
        const width = probe.getBoundingClientRect().width
        probe.remove()
        return width
      }
      const text = document.createElement('span')
      text.textContent = caption.textContent.trim()
      const field = { type: input.type, left: box.left, right: box.right, width: box.width,
        caption: range.getBoundingClientRect().width, textWidth: intrinsicWidth(text) }
      if (input instanceof HTMLSelectElement) {
        const choice = input.cloneNode(false)
        choice.append(input.selectedOptions[0].cloneNode(true))
        field.choiceWidth = intrinsicWidth(choice)
      }
      fields.push(field)
    }
    return { viewport: innerWidth, left: bounds.left, right: bounds.right, fields,
      overflow: root.scrollWidth - root.clientWidth, pageOverflow: document.documentElement.scrollWidth - innerWidth }
  })
  receipt.panelLayouts[phase] = layout
  verify(phase, () => {
    assert.equal(layout.viewport, width)
    assert.ok(layout.fields.length > 0 && layout.left >= 0 && layout.right <= layout.viewport)
    assert.equal(layout.overflow, 0)
    assert.equal(layout.pageOverflow, 0)
    for (const field of layout.fields) {
      assert.ok(field.width > 0 && field.left >= layout.left && field.right <= layout.right)
      assert.ok(field.caption >= field.textWidth)
      if (field.choiceWidth !== undefined) assert.ok(field.width >= field.choiceWidth)
    }
  })
}

async function checkPanels(baseline, readback) {
  stage = 'panel-editor'
  check = 'panel-template'
  const template = catalog => catalog.templates.find(item => item.templateId === 'fusion-trio')
  const selected = template(baseline)
  assert.equal(selected.patch.enabled, false)
  const panels = selected.patch.utilities.filter(item => item.kind === 'FUSION_PANEL')
  const final = selected.patch.utilities.find(item => item.kind === 'FUSION_FINAL')
  await page.setViewportSize({ width: 1440, height: 900 })
  await page.reload({ waitUntil: 'domcontentloaded' })
  await page.getByTestId('pb-preset-menu-btn').click()
  await page.getByTestId(`pb-template-${selected.templateId}`).click()
  const editor = page.getByTestId('pb-model-seats')
  await editor.locator('summary').click()
  const first = editor.getByTestId(`pb-model-seat-${panels[0].id}`)
  const order = first.getByTestId('pb-judge-order')
  const name = first.getByRole('textbox', { name: '자리 이름' })
  const judge = editor.getByTestId(`pb-model-seat-${final.id}`)
  const quorum = judge.getByLabel('심의에 필요한 답')
  const original = await name.inputValue()
  const minimum = String(final.modelSeat.minAnswered)
  assert.equal(await order.inputValue(), panels[0].modelSeat.order ?? '')
  assert.equal(await quorum.inputValue(), minimum)
  receipt.panelLayouts = {}
  for (const [width, height] of [[1440, 900], [390, 844], [320, 784]]) {
    await page.setViewportSize({ width, height })
    await order.evaluate(el => el.scrollIntoView({ block: 'center' }))
    await measureFields(editor, `panel-${width}`, width)
  }
  await capture('panel-320')
  check = 'panel-keyboard'
  await name.fill(original + '-edit')
  await name.press('Tab')
  assert.equal(await name.inputValue(), original + '-edit')
  const focused = await order.evaluate(el => el === document.activeElement)
  verify(check, () => assert.ok(focused))
  await name.fill(original)
  assert.equal(await name.inputValue(), original)
  check = 'panel-quorum'
  await editor.getByTestId(`pb-add-panel-${final.fusionPreset}`).click()
  await quorum.selectOption(String(panels.length + 1))
  assert.equal(await quorum.getAttribute('aria-invalid'), 'true')
  const id = await quorum.getAttribute('aria-describedby')
  assert.ok(id)
  const warning = judge.locator(`[role="status"][id="${id}"]`)
  await warning.waitFor()
  await warning.evaluate(el => el.scrollIntoView({ block: 'center' }))
  await measureFields(editor, 'panel-unwired', 320)
  await capture('panel-unwired')
  check = 'panel-recovery'
  await quorum.selectOption(minimum)
  assert.equal(await quorum.getAttribute('aria-invalid'), 'false')
  assert.equal(await quorum.getAttribute('aria-describedby'), null)
  assert.equal(await warning.count(), 0)
  const after = await readback()
  verify('panel-recovery', () => {
    assert.deepEqual(template(after), selected)
    assert.deepEqual(after.patches, baseline.patches)
  })
}
// Use a new on-demand operator in each disposable workspace. The model
// provider is inert. Shut down before the one-shot can fall due.
async function checkScheduleNotes() {
  const ledger = () => readFileSync(workspace + '/.masc/schedule_notes.jsonl', 'utf8')
    .trim().split('\n').map(line => JSON.parse(line))
  const title='Morning stock review'
  const message='Compare the inventory totals'
  const memo='Keep the original packing list'
  const keeperId='sample-checker'
  const details = { added: [], reads:0, saves:0 }
  receipt.notes=details
  const begin = name => { stage = check = 'notes-' + name }
  const passed = name => receipt.checks.push('notes-' + name)
  const button = (where,name) => where.getByRole('button',{ name,exact:true })
  const posted = path => page.waitForResponse(response =>
    new URL(response.url()).pathname === path && response.request().method() === 'POST')
  const saved=[]
  const reads=[]
  const writes=[]
  const receipts=[]
  const targetFile=workspace+'/active-note.json'
  function confirmAuthor(note, target) {
    assert.equal(note.schedule_id,target.scheduleId)
    assert.equal(note.author_kind,'human_operator')
    assert.equal(note.author_id,target.author)
    assert.equal(note.body,memo)
    details.authorKind=note.author_kind
    details.sameAuthor=true
  }
  async function shownAsOperator(article, author) {
    const header=article.locator('header')
    await header.waitFor()
    assert.ok((await header.innerText()).includes('사용자 · '+author+' ·'))
  }
  const panel=page.getByRole('region',{name:'예약 메모'})
  const field=panel.getByRole('textbox',{name:'새 메모'})
  const navigate=async()=>{
    await page.evaluate(()=>{location.hash='#/work/schedules'})
    await button(page,'+ 새 예약').waitFor()
  }
  const open=async()=>{
    const row = page.locator('button.wk-schedule-row').filter({hasText:title})
    await row.waitFor()
    if (!(await panel.isVisible())) await row.click()
    begin('show-notes')
    await button(panel,'예약 메모 보기').click()
    await field.waitFor()
  }
  page.setDefaultTimeout(18000)
  await page.setViewportSize({width:1440,height:950})
  if (phase === 'preset') {
    begin('operator-keeper')
    await page.goto(origin + '/dashboard/#/keepers', {waitUntil:'domcontentloaded'})
    await button(page,'+ Keeper 만들기').click()
    const editor = page.getByRole('dialog', {name:'새 Keeper 만들기',exact:true})
    begin('operator-fields')
    await editor.getByRole('textbox',{name:'이름',exact:true}).fill(keeperId)
    const choice = name => editor.getByRole('combobox',{name,exact:true})
    await choice('실행 환경').selectOption('docker')
    await choice('샌드박스 이미지').selectOption('base')
    await choice('언제 일하나').selectOption('on_demand')
    await editor.getByRole('textbox',{name:'개별 지시문',exact:true}).fill('Count the recorded pallets.')
    begin('register-operator')
    const [response] = await Promise.all([posted('/api/v1/config/patch'),button(editor,'만들기').click()])
    details.keeperStatus = response.status()
    const data = (await response.json()).data
    assert.equal(response.status(),200)
    assert.equal(data.applied,true)
    assert.equal(data.target,'keepers/' + keeperId + '.toml')
    const declaration = workspace + '/.masc/config/' + data.target
    assert.equal(createHash('sha256').update(readFileSync(declaration)).digest('hex'),data.new_sha256)
    details.initialRecord = existsSync(workspace + '/.masc/keepers/' + keeperId + '.json')
    await editor.waitFor({state:'hidden'})
    passed('operator-declared')
  }
  begin('open')
  await navigate()
  const interruptList=phase==='preset' && output.endsWith('/run-2')
  // Return to the same schedule while a real POST is still outstanding.
  // The reopened view has to observe the old one-row list before we send it.
  const revisit=phase==='refusals' && output.endsWith('/run-2')
  let releaseWrite
  const permission=new Promise(resolve=>{releaseWrite=resolve})
  const writeURL=origin+'/api/v1/tools/masc_schedule_note_add'
  let recovering=false
  let interrupted=false
  await page.route(origin+'/mcp',async route=>{
    const req=route.request()
    const rpc=req.method()==='POST'?req.postDataJSON()?.params:null
    if (rpc?.name==='masc_schedule_notes_list'){
      details.reads++
      reads.push(rpc.arguments)
      if(recovering && interruptList && !interrupted){
        interrupted=true
        return route.abort('failed')
      }
    }
    if (rpc?.name==='masc_schedule_note_add')writes.push(rpc.name)
    return route.fallback()
  })
  await page.route(writeURL,async route=>{
    const req=route.request()
    const args=req.postDataJSON()
    if(revisit)await permission
    const response=await route.fetch({maxRedirects:0,maxRetries:0})
    const reply=await response.json()
    details.saves++
    saved.push(args)
    receipts.push({method:req.method(),reply})
    details.added.push({status:response.status(),hasIdentity:typeof args?.submission_id==='string',same:args?.submission_id===saved[0]?.submission_id})
    if (phase==='preset' && saved.length===1) {
      recovering=true
      return route.abort('failed')
    }
    return route.fulfill({response})
  })
  if(phase==='preset'){
    begin('schedule')
    await button(page,'+ 새 예약').click()
    const form=page.getByRole('dialog').filter({has:page.locator('#schedule-keeper')})
    begin('set-target')
    await form.locator('#schedule-keeper').fill(keeperId)
    await form.locator('#schedule-title').fill(title)
    await form.locator('#schedule-prompt').fill(message)
    begin('due-time')
    await button(form,'3시간 뒤').click()
    begin('submit-schedule')
    const [scheduled] = await Promise.all([posted('/api/v1/tools/masc_schedule_create'),button(form,'예약 등록').click()])
    details.createStatus = scheduled.status()
    const request = scheduled.request().postDataJSON()
    details.fields = Object.keys(request).sort()
    details.registeredAtSubmit = existsSync(workspace + '/.masc/keepers/' + keeperId + '.json')
    assert.equal(request.keeper_name,keeperId)
    assert.equal(request.allow_unregistered_keeper,undefined)
    assert.equal(request.message,message)
    assert.equal(request.title,title)
    assert.equal(request.recurrence_kind,'one_shot')
    assert.ok(Date.parse(request.due_at_iso)>Date.now())
    const result = await scheduled.json()
    if (result.ok === false) {
      // The dialog displays only this synthetic schedule and the public
      // refusal. Keep the transport and any credentials out of the report.
      details.returnedData = Object.hasOwn(result,'data')
      details.errorKind = result.data?.error_kind ?? null
      begin('registration-refused')
      await form.getByRole('alert').waitFor()
      await form.screenshot({path:output + '/schedule-refusal.png'})
    }
    assert.equal(result.ok,true)
    assert.equal(scheduled.status(),201)
    assert.equal(details.initialRecord,true)
    assert.equal(details.registeredAtSubmit,true)
    assert.ok(result.data.schedule_id && result.data.schedule_instance_id)
    assert.equal(result.data.scheduled_by.kind,'human_operator')
    assert.ok(result.data.scheduled_by.id)
    begin('stored-schedule')
    await form.waitFor({state:'hidden'})
    begin('select-new-schedule')
    await open()
    await panel.getByText('남긴 메모가 없습니다.',{exact:true}).waitFor()
    passed('created-and-read-empty')
    begin('first-append')
    const priorReads=details.reads
    await field.fill(memo)
    await button(panel,'메모 남기기').click()
    const again=button(panel,'같은 번호로 다시 보내기')
    await again.waitFor()
    assert.equal(saved.length,1)
    assert.equal(await field.inputValue(),memo)
    assert.ok(saved[0].submission_id && saved[0].expected_schedule_instance_id)
    assert.equal(saved[0].schedule_id,result.data.schedule_id)
    assert.equal(saved[0].expected_schedule_instance_id,result.data.schedule_instance_id)
    const original=ledger()
    assert.equal(original.length,1)
    assert.equal(original[0].schedule_id,saved[0].schedule_id)
    const target={
      scheduleId:result.data.schedule_id, instance:result.data.schedule_instance_id,
      author:result.data.scheduled_by.id, submission:saved[0].submission_id,
    }
    confirmAuthor(original[0],target)
    assert.deepEqual(receipts[0].reply.result.data.note,original[0])
    // Only the private, disposable workspace retains the submission id.
    writeFileSync(targetFile,JSON.stringify(target),{flag:'wx',mode:0o600})
    passed('http-recorded-operator')
    details.firstId=original[0].note_id
    const checkUnconfirmedWrite=async()=>{
      assert.equal(await panel.getByText('남긴 메모가 없습니다.',{exact:true}).count(),0)
      assert.equal(await panel.getByText('전체 0건',{exact:true}).count(),0)
      assert.equal(await field.inputValue(),memo)
      assert.equal(saved.length,1)
      assert.deepEqual(ledger(),original)
    }
    if(interruptList){
      begin('lost-list')
      await panel.getByRole('alert').filter({hasText:'메모 목록을 읽지 못했습니다.'}).waitFor()
      assert.ok(interrupted)
      assert.equal(details.reads,priorReads+1)
      await checkUnconfirmedWrite()
      assert.equal(await panel.locator('article').count(),0)
      await again.evaluate(el=>el.closest('form').scrollIntoView({block:'center'}))
      await capture('memo-list-lost')
      details.lostList=true
      passed('failed-refresh-retained-submission')
      await button(panel,'최근 메모 다시 읽기').click()
    }
    begin('fresh-before-retry')
    const row=panel.locator('article').filter({hasText:memo})
    await row.waitFor()
    await checkUnconfirmedWrite()
    await shownAsOperator(row,target.author)
    assert.equal(await panel.locator('article').count(),1)
    assert.equal(details.reads,priorReads+(interrupted?2:1))
    assert.equal(reads.at(-1).before_note_id,undefined)
    await again.click({trial:true})
    details.beforeRetry={reads:details.reads-priorReads,writes:saved.length,visible:await row.count(),stored:ledger().length}
    passed('read-current-list-before-retry')
    await again.evaluate(el=>el.closest('form').scrollIntoView({block:'center'}))
    await capture('memo-lost')
    passed('dropped-committed-reply')
    if(output.endsWith('/run-2')){
      begin('return-from-wiki')
      await page.evaluate(()=>{location.hash='#/knowledge/wiki'})
      await page.getByLabel('Wiki 보기',{exact:true}).waitFor()
      await panel.waitFor({state:'detached'})
      await navigate()
      await open()
      await panel.getByText('저장을 확인하지 못한 메모',{exact:true}).click()
      await button(panel,'메모 불러오기').click()
      assert.equal(await field.inputValue(),memo)
      assert.equal(saved.length,1)
      passed('loaded-without-reposting')
    }
    begin('retry')
    await again.click()
    await panel.getByText('메모를 남겼습니다.',{exact:true}).waitFor()
    begin('read-receipt')
    await panel.locator('article').filter({hasText:memo}).waitFor()
    assert.equal(await field.inputValue(),'')
    assert.equal(saved.length,2)
    assert.deepEqual(saved[0],saved[1])
    assert.deepEqual(ledger(),original)
    assert.deepEqual(receipts[1].reply.result.data.note,original[0])
    assert.equal(await panel.locator('article').count(),1)
    await shownAsOperator(panel.locator('article'),target.author)
    passed('same-request-one-note')
    await panel.locator('article').scrollIntoViewIfNeeded()
    await capture('memo-verified')
  }else{
    begin('read-after-restart')
    const before=JSON.parse(readFileSync(output+'/preset-result.json','utf8')).notes
    const target=JSON.parse(readFileSync(targetFile,'utf8'))
    await open()
    await panel.locator('article').filter({hasText:memo}).waitFor()
    const after=ledger()
    assert.equal(after.length,1)
    assert.equal(after[0].note_id,before.firstId)
    confirmAuthor(after[0],target)
    await shownAsOperator(panel.locator('article'),target.author)
    assert.equal(saved.length,0)
    details.reloadedId=after[0].note_id
    passed('restarted-and-read-one')
    await panel.locator('article').scrollIntoViewIfNeeded()
    await capture('memo-restored')
    begin('new-intent')
    await field.fill(memo)
    const unsent='Verify the new supplier invoice'
    let readsAtReturn
    if(revisit){
      begin('leave-during-write')
      try {
        await Promise.all([
          page.waitForRequest(req=>req.url()===writeURL && req.method()==='POST'),
          button(panel,'메모 남기기').click(),
        ])
        await page.evaluate(()=>{location.hash='#/knowledge/wiki'})
        await page.getByLabel('Wiki 보기',{exact:true}).waitFor()
        await panel.waitFor({state:'detached'})
        await navigate()
        await open()
        begin('old-list-still-visible')
        await panel.locator('article').filter({hasText:memo}).waitFor()
        await panel.getByText('저장 중인 메모',{exact:true}).waitFor()
        assert.deepEqual(ledger(),after)
        assert.equal(await panel.locator('article').count(),1)
        assert.equal(saved.length,0)
        await field.fill(unsent)
        assert.equal(await field.inputValue(),unsent)
        readsAtReturn=details.reads
        await field.evaluate(el=>el.closest('form').scrollIntoView({block:'center'}))
        await capture('memo-inflight')
      } finally { releaseWrite() }
    }else{
      await button(panel,'메모 남기기').click()
    }
    begin('new-list')
    await panel.locator('article').filter({hasText:memo}).nth(1).waitFor()
    const both=ledger()
    assert.equal(both.length,2)
    assert.deepEqual(both[0],after[0])
    assert.notEqual(both[1].note_id,before.firstId)
    confirmAuthor(both[1],target)
    assert.deepEqual(receipts[0].reply.result.data.note,both[1])
    assert.equal(saved.length,1)
    assert.notEqual(saved[0].submission_id,target.submission)
    assert.equal(await panel.locator('article').count(),2)
    for (const article of await panel.locator('article').all())
      await shownAsOperator(article,target.author)
    if(revisit){
      assert.equal(details.reads,readsAtReturn+1)
      assert.equal(saved[0].body,memo)
      assert.equal(await field.inputValue(),unsent)
      details.late={earlier:after.length,later:both.length,additionalReads:details.reads-readsAtReturn,
        keptNewDraft:true,writes:saved.length}
      passed('late-write-refreshed-the-reopened-view')
    }
    details.newSubmission=true
    details.freshId=both[1].note_id
    passed('deliberate-second-note')
    await panel.locator('article').nth(1).scrollIntoViewIfNeeded()
    await capture('memo-new')
  }
  begin('transport')
  const target=JSON.parse(readFileSync(targetFile,'utf8'))
  assert.equal(writes.length,0)
  assert.ok(reads.length>0)
  for (const args of [...reads,...saved]){
    assert.equal(args.schedule_id,target.scheduleId)
    assert.equal(args.expected_schedule_instance_id,target.instance)
    assert.ok(!Object.hasOwn(args,'author_id') && !Object.hasOwn(args,'author_kind'))
  }
  for (const {method,reply} of receipts){
    assert.equal(method,'POST')
    assert.equal(reply.ok,true)
    assert.equal(reply.result.tool_name,'masc_schedule_note_add')
    assert.equal(reply.result.disposition,'completed')
    assert.equal(reply.result.data.status,'ok')
  }
  assert.ok(details.added.every(r=>r.hasIdentity&&r.status===200))
  passed('same-schedule-and-operator')
  begin('complete')
}

try {
  const key = readFileSync(`${workspace}/.masc/auth/local-operator.key`, 'utf8').trim()
  const login = await context.request.post(`${origin}/api/v1/auth/local-login`, {
    headers: { origin }, data: { key }, maxRedirects: 0,
  })
  assert.equal(login.status(), 200, 'private fixture local operator login')
  const { csrf_token: csrfToken } = await login.json()
  async function readback() {
    check = 'readback-same-origin'
    assert.equal(new URL(page.url()).origin, origin)
    // Chromium owns the authenticated UI session. APIRequestContext uses a
    // different cookie transport: it drops Secure __Host cookies on HTTP IP
    // loopback, while Chromium treats this origin as potentially trustworthy.
    // This is a fresh HTTP query, not the editor's mutation result or cache.
    check = 'readback-fetch'
    const { status, jsonDecoded, result } = await page.evaluate(async ({ query, csrfToken }) => {
      const response = await fetch('/graphql', {
        method: 'POST', credentials: 'same-origin', redirect: 'error',
        headers: { 'content-type': 'application/json', 'x-masc-csrf-token': csrfToken },
        body: JSON.stringify({ query }),
      })
      try {
        return { status: response.status, jsonDecoded: true, result: await response.json() }
      } catch {
        return { status: response.status, jsonDecoded: false, result: null }
      }
    }, { query, csrfToken })
    // Only allowlisted scalars cross into public failure evidence. Never copy
    // response headers, GraphQL error messages or a Playwright call log.
    receipt.httpReadbacks.push({ stage, status, jsonDecoded,
      graphqlErrorCount: Array.isArray(result?.errors) ? result.errors.length : null })
    verify('readback-http-200', () => assert.equal(status, 200))
    verify('readback-json', () => assert.equal(jsonDecoded, true))
    verify('readback-no-graphql-errors', () => assert.equal(result?.errors, undefined))
    verify('readback-snapshot-shape', () => {
      assert.ok(Array.isArray(result?.data?.patchbay?.patches))
      assert.ok(Array.isArray(result?.data?.patchbay?.templates))
      assert.ok(Array.isArray(result?.data?.patchbay?.refusedTemplates))
      assert.ok(Array.isArray(result?.data?.patchbay?.refusedPatches))
    })
    return result.data.patchbay
  }
  // Both phases need the browser's real same-origin cookie transport. The
  // refusal phase starts a new browser after the installed server restarted.
  stage = phase === 'preset' ? 'preset-navigation' : 'refusal-navigation'
  check = 'dashboard-navigation'
  await page.goto(`${origin}/dashboard/lanes`, { waitUntil: 'domcontentloaded' })
  if (phase === 'preset') {
    check = 'patchbay-navigation'
    await page.getByTestId('lanes-view-patchbay').click()
    check = 'preset-menu-open'
    const menu = page.getByTestId('pb-preset-menu-btn')
    await menu.waitFor({ state: 'visible', timeout: 60000 })
    await menu.click()
    stage = 'preset-catalog'
    const catalog = await readback()
    verify('no-refused-templates', () => assert.deepEqual(catalog.refusedTemplates, []))
    // A server template is a preset exactly when it has a card. IDs carry no
    // classification. An absent or duplicated item must fail even at equal counts.
    const presets = catalog.templates.filter(template => template.card !== null)
    const selected = presets.find(template => template.templateId === presetId)
    verify('server-preset-present', () => assert.ok(selected))
    const deck = page.getByTestId('pb-preset-deck')
    const choice = deck.getByTestId(`pb-preset-${presetId}`)
    check = 'preset-menu-ready'
    await choice.waitFor()
    const shown = await deck.getByRole('menuitem').evaluateAll(items => items.map(item => item.dataset.testid))
    const expected = catalog.templates.map(({ templateId, card }) =>
      `${card === null ? 'pb-template' : 'pb-preset'}-${templateId}`)
    receipt.catalogCount = presets.length
    receipt.catalog = { templates: catalog.templates.length, cards: presets.length, menuItems: shown.length }
    verify('menu-matches-catalog', () => assert.deepEqual(shown.sort(), expected.sort()))
    stage = 'preset-preview'
    check = 'preset-select'
    await choice.click()
    await checkDrawing('preview-cables-match-template', selected.patch.cables)
    await capture('preview', true)
    stage = 'preset-save'
    check = 'preset-sheet-submit'
    await page.getByTestId('pb-preset-apply').click()
    await page.getByTestId('pb-preset-sheet').waitFor()
    await page.getByTestId('pb-preset-sheet-submit').click()
    check = 'preset-sheet-closed'
    await page.getByTestId('pb-preset-sheet').waitFor({ state: 'hidden' })
    stage = 'saved-readback'
    const saved = await readback()
    const stored = saved.patches.find(patch => patch.id === presetId)
    const template = saved.templates.find(item => item.templateId === presetId)?.patch
    receipt.savedReadback = {
      patchPresent: stored !== undefined, templatePresent: template !== undefined,
      patchCableCount: Array.isArray(stored?.cables) ? stored.cables.length : null,
      templateCableCount: Array.isArray(template?.cables) ? template.cables.length : null,
      patchDisabled: stored?.enabled === false,
      makeAndReviewPresent: saved.templates.some(item => item.templateId === 'make-and-review'),
    }
    verify('saved-patch-present', () => assert.ok(stored))
    verify('saved-patch-disabled', () => assert.equal(stored.enabled, false))
    verify('saved-real-submission-source', () => assert.equal(
      stored.cables.find(cable => cable.id === 'task-to-review')?.fromJack, controls['group-submission']))
    const retired = new Set(Object.values(invalidSources))
    verify('saved-no-retired-port', () => assert.ok(stored.cables.every(cable => !retired.has(cable.fromJack))))
    verify('server-template-present', () => assert.ok(template))
    verify('template-wiring-unchanged', () => assert.deepEqual(template.cables, selected.patch.cables))
    verify('saved-cables-match-template', () => assert.deepEqual(stored.cables, template.cables))
    verify('make-and-review-present', () => assert.ok(receipt.savedReadback.makeAndReviewPresent))
    stage = 'preset-reopen'
    check = 'preset-reload'
    await page.reload({ waitUntil: 'domcontentloaded' })
    await page.getByTestId('patchbay-patch-select').waitFor({ timeout: 60000 })
    await page.getByTestId('patchbay-patch-select').selectOption(stored.id)
    receipt.domCableIds = await checkDrawing('reopened-drawing-matches-saved', stored.cables)
    check = 'reopened-is-not-a-preview'
    assert.equal(await page.getByTestId('pb-preset-apply').count(), 0)
    const reopened = await readback()
    const reopenedPatch = reopened.patches.find(patch => patch.id === stored.id)
    verify('reopened-cables-match-saved', () => assert.deepEqual(reopenedPatch?.cables, stored.cables))
    verify('reopened-patch-disabled', () => assert.equal(reopenedPatch?.enabled, false))
    await capture('reopened', true)
    check = 'write-preset-readback'
    writeFileSync(`${output}/preset-readback.json`, JSON.stringify({ saved, reopened }, null, 2))
    Object.assign(receipt, { savedId: stored.id, enabled: stored.enabled,
      cableCount: stored.cables.length, reopened: true })
    // An open menu can still put the first or last action off screen. Measure
    // before Playwright has a chance to scroll any of its items into view.
    stage = 'narrow-patchbay-menus'
    await page.setViewportSize({ width: 320, height: 784 })
    for (const item of ['preset', 'walkthrough', 'filter', 'modules', 'add']) {
      check = `narrow-${item}-menu`
      if (item === 'add') await page.getByTestId('pb-mode-toggle').click()
      const trigger = page.getByTestId(`pb-${item}-menu-btn`)
      await trigger.click()
      const menu = page.getByTestId('patchbay-efficiency-strip').getByRole(item === 'filter' ? 'dialog' : 'menu')
      const bounds = await menu.evaluate(el => {
        const { left, top, right, bottom, width, height } = el.getBoundingClientRect()
        return { left, top, right, bottom, width, height, scrollWidth: el.scrollWidth, clientWidth: el.clientWidth,
          viewportWidth: document.documentElement.clientWidth, viewportHeight: document.documentElement.clientHeight }
      })
      receipt.menus[item] = bounds
      verify(check, () => assert.ok(bounds.width > 0 && bounds.height > 0
        && bounds.left >= 0 && bounds.right <= bounds.viewportWidth
        && bounds.top >= 0 && bounds.bottom <= bounds.viewportHeight
        && bounds.scrollWidth <= bounds.clientWidth))
      check = `narrow-${item}-focus`
      await page.keyboard.press(item === 'filter' ? 'Tab' : 'End')
      const focus = await menu.evaluate((el) => {
        const target = document.activeElement
        const actions = el.querySelectorAll('button:enabled:not([aria-disabled="true"])')
        const expected = el.getAttribute('role') === 'dialog' ? actions[0] : actions[actions.length - 1]
        if (!target || target !== expected) return null
        const { x, y, width, height } = target.getBoundingClientRect()
        return { x, y, width, height, reachable: target.contains(document.elementFromPoint(x + width / 2, y + height / 2)) }
      })
      receipt.menus[item].focus = focus
      verify(check, () => assert.ok(focus?.reachable))
      await capture(`menu-${item}`)
      check = `narrow-${item}-return`
      await page.keyboard.press('Escape')
      const returned = await trigger.evaluate((el) => el === document.activeElement)
      verify(check, () => assert.ok(returned))
    }
    await checkPanels(reopened, readback)
  } else {
    stage = 'refusal-readback'
    const result = await readback()
    for (const [id, fromJack] of Object.entries(controls)) {
      const control = result.patches.find(patch => patch.id === id)
      verify(`${id}-accepted`, () => assert.deepEqual(control?.cables, [{
        id: 'probe', fromJack, toJack: 'keeper:fixture.in.inbox',
      }]))
      verify(`${id}-disabled`, () => assert.equal(control.enabled, false))
    }
    stage = 'unsupported-sources-refused'
    verify(stage, () => {
      const invalidPatchIds = Object.keys(invalidSources)
      assert.ok(invalidPatchIds.length > 0)
      assert.deepEqual(result.refusedPatches.map(row => row.idOrFile).sort(), invalidPatchIds.sort())
      for (const row of result.refusedPatches) {
        assert.equal(row.reason, 'invalid_schema')
        assert.ok(!result.patches.some(patch => patch.id === row.idOrFile))
      }
    })
    // This is a fresh browser after the server restart. Compare to what this
    // installation actually saved, even when a rewire preserves the count.
    stage = 'restarted-patch'
    check = 'read-saved-preset'
    const { saved } = JSON.parse(readFileSync(`${output}/preset-readback.json`, 'utf8'))
    const original = saved.patches.find(patch => patch.id === presetId)
    const restarted = result.patches.find(patch => patch.id === original.id)
    verify('restarted-cables-match-saved', () => assert.deepEqual(restarted?.cables, original.cables))
    verify('restarted-patch-disabled', () => assert.equal(restarted?.enabled, false))
    check = 'write-refusal-readback'
    writeFileSync(`${output}/refusal-readback.json`, JSON.stringify(result, null, 2))
    Object.assign(receipt, { refusals: result.refusedPatches })
  }
  if (scenario === 'notes') {
    await checkScheduleNotes()
  } else {
    await directBoard(csrfToken)
    stage = check = 'voice-disabled'
    const voiceFile = workspace + '/.masc/voice_config.json'
    const capabilities = () => page.evaluate(async () => {
      const response = await fetch('/api/v1/voice/config', {credentials:'same-origin', cache:'no-store', redirect:'error'})
      const json = await response.json()
      return { status:response.status, body:json.data ?? json }
    })
    assert.equal(existsSync(voiceFile),false)
    const absent=await capabilities()
    receipt.voice={unconfigured:absent.status}
    verify('voice-no-settings',()=>{
      assert.equal(absent.status,200)
      assert.equal(absent.body.stt,null)
      assert.equal(absent.body.tts,null)
      assert.equal(absent.body.session.active_endpoint.configured,false)
      assert.equal(absent.body.session.active_endpoint.enabled,false)
      assert.equal(absent.body.local_playback.enabled,false)
      assert.equal(absent.body.gate.always_allow,false)
      assert.equal(existsSync(voiceFile),false)
    })
    if(phase==='refusals'){
      const terminal=JSON.parse(readFileSync(output+'/terminal-preset.json','utf8'))
      verify('voice-actual-terminal-read',()=>{
        const requests=terminal.loopback
        const total=requests['GET /api/v1/voice/config received']
        assert.ok(total>0)
        assert.equal(requests['GET /api/v1/voice/config 200'],total)
        assert.equal(requests['GET /api/v1/voice/config no-stt'],total)
        assert.equal(requests['GET /api/v1/voice/config delivered'],total)
        assert.equal(requests['POST /api/v1/voice/transcribe received'],undefined)
      })
      // Only the final read of each disposable workspace uses an invalid
      // fixture. Neither path requires changing permissions or an existing file.
      const lookupFailure = output.endsWith('/run-1')
      if (lookupFailure) {
        stage = check = 'voice-path-lookup'
        symlinkSync('voice_config.json', voiceFile)
      } else {
        assert.ok(output.endsWith('/run-2'))
        stage = check = 'voice-invalid'
        writeFileSync(voiceFile,JSON.stringify({stt:{endpoints:'invalid'}}),{flag:'wx',mode:0o600})
      }
      const invalid = await capabilities()
      receipt.voice[lookupFailure ? 'lookupFailure' : 'invalid'] = invalid.status
      verify(lookupFailure ? 'voice-lookup-error-reported' : 'voice-fault-still-reported', () => {
        assert.equal(invalid.status, 500)
        assert.equal(invalid.body.status, 'error')
        assert.equal(typeof invalid.body.message, 'string')
        assert.ok(invalid.body.message.length > 0)
      })
    }
  }
  receipt.passed = true
} catch (error) {
  receipt.failure = { stage, check, kind: 'browser_check_failed' }
  // The Python owner redirects this stream into private/, never CI/artifacts.
  console.error(error)
  process.exitCode = 1
} finally {
  writeFileSync(`${output}/${phase}-result.json`, JSON.stringify(receipt, null, 2))
  await browser.close()
}
