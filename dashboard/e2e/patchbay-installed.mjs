// Original A12 installed-product browser journey, with no mocked API responses.
import { chromium } from 'playwright'
import { readFileSync, writeFileSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { strict as assert } from 'node:assert'
let input = ''
for await (const chunk of process.stdin) input += chunk
const { origin, workspace, output, phase, sourceSha, controls, invalidSources } = JSON.parse(input)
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
// Real personal Keeper registration and Board interaction in each isolated
// installation. Do not assign a runtime or ask for a model turn.
async function directBoard(csrfToken) {
  const calls = { preview: 0, direct: 0, regular: 0, replies: 0, files: 0, errors: 0, limited: 0, roster: 0 }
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
  const read = async id => {
    const data = await query('query Delivered($id:String!) { boardPost(id:$id) { __typename ... on BoardPost { postId visibility title body audience { __typename ... on BoardAudienceTargets { targets } } comments(last:10) { edges { node { commentId content } } } } } }',{id})
    const p = data.boardPost
    assert.equal(p.__typename,'BoardPost')
    assert.equal(p.visibility,'DIRECT')
    assert.equal(p.postId,id)
    assert.equal(p.title,title)
    assert.equal(p.audience.__typename,'BoardAudienceTargets')
    assert.deepEqual(p.audience.targets,[keeper])
    assert.equal(p.body,body)
    assert.deepEqual(p.comments.edges.map(e=>e.node.content),[note])
    return { postId:id,visibility:p.visibility,targets:p.audience.targets,commentId:p.comments.edges[0].node.commentId }
  }
  const boardUrl = origin + '/dashboard/#/knowledge/board'
  const button = (s,name)=>s.getByRole('button',{name,exact:true})
  const list = page.getByLabel('게시글 목록',{exact:true})
  const post = page.getByLabel('게시글 상세',{exact:true})
  const form = list.getByRole('form',{name:'새 게시글 작성'})
  const title = '입고 수량 확인 요청'
  const note = '입고장 세 곳을 확인했습니다.'
  const personal = 'east-checker'
  const narrow = { width:390,height:844 }
  const wide = { width:1440,height:960 }
  page.setDefaultTimeout(15000)
  page.on('pageerror',()=>{calls.errors++})
  page.on('response',res=>{ if(res.status()===429) calls.limited++ })
  const previews = []
  receipt.diagnostic={ previews }
  async function noModel(stageName) {
    const { modelSettings: state } = await query(
      'query BeforeAccount { modelSettings { orders { name } defaultOrder services { accounts { name } } } }')
    const authority = {
      accounts:state.services.flatMap(s=>s.accounts).length,
      orders:state.orders.length,
      order:state.defaultOrder,
    }
    receipt.diagnostic[stageName]=authority
    assert.deepEqual(authority,{accounts:0,orders:0,order:null})
    passed(stageName)
  }
  page.on('request',r=>{
    const url=new URL(r.url())
    if (url.origin!==origin) return
    if(r.method()==='POST' && url.pathname==='/api/v1/attachments')calls.files++
    if(url.pathname!=='/graphql')return
    const body=r.method()==='POST'?r.postDataJSON():undefined
    const operation=body?.operationName ?? url.searchParams.get('operationName')
    switch(operation){
      case 'PersonalKeepersWireListQuery': calls.roster++;break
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
  if (phase==='refusals') {
    // Pick the terminal's Direct post as the first action on the reopened feed.
    // The workspace post, sent afterwards, is newer than this one.
    begin('opening-terminal-choice')
    const { direct, shared }=JSON.parse(readFileSync(output+'/terminal-preset.json','utf8')).board
    assert.notEqual(direct.postId,shared.postId)
    const item=list.getByText(direct.title,{exact:true})
    await item.click()
    const visible=post.locator('.kn-board-reference code')
    await visible.waitFor()
    assert.equal(await visible.getAttribute('title'),direct.postId)
    await noModel('before-names')
    assert.equal(await visible.getAttribute('title'),direct.postId)
    assert.equal(calls.roster,0)
    receipt.diagnostic.firstOpen={chosen:direct.postId,newer:shared.postId,reads:calls.roster}
    passed('terminal-choice-survives-opening')
    await button(page,'게시글 목록').click()
  }
  await button(list,'하위 게시판 만들기').waitFor()
  if(phase==='preset'){
    await noModel('before-creating')
    begin('create-keeper')
    const create=await call('/api/v1/auth/keepers',{keeper_id:personal,instructions:'Record the warehouse inspection.'})
    receipt.diagnostic.keeperStatus=create.status
    assert.ok([200,201].includes(create.status))
    assert.equal(create.result.keeper_id,personal)
    assert.equal(create.result.record,'made')
    const another = await call('/api/v1/auth/keepers',{keeper_id:'west-checker',instructions:'Count the stock.'})
    assert.ok([200,201].includes(another.status))
    assert.equal(another.result.record,'made')
    passed('two-keepers-created-without-runtime')
  }
  begin('real-recipient')
  const account=await query('query IsolatedRecipients { personalKeepers { keeperId engineName runtimeId } }')
  const target=account.personalKeepers.find(k=>k.keeperId===personal)
  assert.ok(target?.engineName)
  assert.equal(target.runtimeId,null)
  const keeper=target.engineName
  assert.equal(account.personalKeepers.length,2)
  const [first,second]=account.personalKeepers
  assert.equal(first.keeperId,personal)
  assert.equal(second.keeperId,'west-checker')
  assert.equal(second.runtimeId,null)
  assert.notEqual(first.engineName,second.engineName)
  receipt.personalRows=account.personalKeepers
  receipt.directFixture=second.engineName
  const text='동쪽 창고 입고 수량을 확인해 주세요.'
  const body='@'+keeper+'\n'+text
  const label=personal+' (@'+keeper+')'
  const layout=async (node,name)=>{
    await node.waitFor()
    await node.scrollIntoViewIfNeeded()
    const box=await node.evaluate(async el=>{
      await document.fonts.ready
      const b=el.getBoundingClientRect()
      return { viewport:window.innerWidth,left:b.left,right:b.right,width:el.clientWidth,needed:el.scrollWidth,height:el.clientHeight,contentHeight:el.scrollHeight }
    })
    receipt.diagnostic[name]=box
    await capture('direct-'+name)
    return box
  }
  const checkBox=b=>{
    assert.ok(b.left>=0 && b.right<=b.viewport)
    assert.ok(b.width>0 && b.height>0 && b.needed<=b.width && b.contentHeight<=b.height)
  }
  const full=post.getByText(label,{exact:true})
  const compact=list.getByTitle(label,{exact:true})
  // The list supplies a temporary heading before the full post arrives.
  // Only the loaded post carries its number. Measure it after that transition.
  const confirmedPost=async (name,expected)=>{
    begin(name+'-loading')
    const reference=post.locator('.kn-board-reference code')
    await reference.waitFor()
    const id=await reference.getAttribute('title')
    assert.ok(id)
    if(expected!==undefined)assert.equal(id,expected)
    begin(name+'-loaded')
    passed(name+'-number-loaded')
    return id
  }
  assert.equal(calls.roster,0)
  if(phase==='preset'){
    begin('choose')
    await list.getByRole('button',{name:/새 글/}).click()
    await form.getByRole('radio',{name:'지정한 수신자',exact:true}).check()
    await form.getByPlaceholder('제목',{exact:true}).fill(title)
    await form.getByPlaceholder(/Markdown 본문/).fill(text)
    assert.equal(calls.roster,0)
    await button(form,'내 Keeper 고르기').click()
    const [selected]=await form.getByRole('combobox',{name:'내 Keeper 추가',exact:true}).selectOption({label:personal})
    assert.equal(selected,keeper)
    await button(form,'수신자 확인').click()
    await form.getByText('수신자 '+label,{exact:true}).waitFor()
    await page.setViewportSize(wide)
    await button(form,'이 수신자에게 게시').click()
    begin('row-after-save')
    await list.getByText(title,{exact:true}).waitFor()
    const dismiss=page.locator('.ap-toast-close').first()
    if(await dismiss.isVisible()) await dismiss.click()
    const row=await layout(compact,'row-after-save')
    assert.equal(await compact.innerText(),personal)
    await list.getByText(title,{exact:true}).click()
    await post.getByText(title,{exact:true}).waitFor()
    const id=await confirmedPost('saved')
    begin('detail-after-save')
    const detail=await layout(full,'detail-after-save')
    checkBox(detail)
    checkBox(row)
    assert.equal(await post.locator('.kn-board-reference code').getAttribute('title'),id)
    await post.getByRole('textbox').fill(note)
    await button(post,'댓글 등록').click()
    await post.getByText(note,{exact:true}).waitFor()
    receipt.directProof=await read(id)
    assert.deepEqual(previews,[{method:'POST',emptyQuery:true,hasTitle:true,hasBody:true}])
    assert.deepEqual(calls,{preview:1,direct:1,regular:0,replies:1,files:0,errors:0,limited:0,roster:1})
    passed('one-lookup-for-picker-row-and-post')
    passed('label-and-address-fit-after-save')
    passed('only-board-address-saved')
  }else{
    begin('restart')
    const original=JSON.parse(readFileSync(output+'/preset-result.json','utf8')).directProof
    const current=await read(original.postId)
    assert.deepEqual(current,original)
    receipt.directProof=current
    await list.getByText(title,{exact:true}).click()
    await confirmedPost('restarted',original.postId)
    await post.getByText(note,{exact:true}).waitFor()
    const lookup=button(post,'내 Keeper 이름 확인')
    await lookup.waitFor()
    assert.equal(await full.count(),0)
    assert.equal(calls.roster,0)
    await capture('direct-before-lookup')
    passed('reopen-without-automatic-lookup')
    await lookup.click()
    begin('mobile-detail')
    const detail=await layout(full,'detail-restarted')
    assert.equal(await post.locator('.kn-board-reference code').getAttribute('title'),original.postId)
    await button(page,'게시글 목록').click()
    begin('mobile-row')
    const row=await layout(compact,'row-restarted')
    assert.equal(await compact.innerText(),personal)
    begin('personal-from-terminal')
    const sent=JSON.parse(readFileSync(output+'/terminal-preset.json','utf8')).board.direct
    assert.equal(sent.visibility,'DIRECT')
    assert.deepEqual(sent.audience.targets,[second.engineName])
    const other=second.keeperId+' (@'+second.engineName+')'
    const named=list.getByTitle(other,{exact:true})
    await named.waitFor()
    assert.equal(await named.innerText(),second.keeperId)
    const otherRow=await layout(named,'second-row')
    begin('verify-second-row')
    checkBox(otherRow)
    begin('open-terminal-row')
    assert.equal(await list.getByText(sent.title,{exact:true}).count(),1)
    await list.getByText(sent.title,{exact:true}).click()
    await confirmedPost('terminal',sent.postId)
    assert.equal(await post.getByRole('heading',{name:sent.title,exact:true}).count(),1)
    begin('terminal-detail')
    const receiptBox=await layout(post.getByText(other,{exact:true}),'from-terminal')
    begin('read-terminal-detail')
    assert.equal(await post.locator('.kn-board-reference code').getAttribute('title'),sent.postId)
    receipt.terminalLink={postId:sent.postId,recipient:second.engineName}
    checkBox(receiptBox)
    passed('same-saved-name-from-terminal')
    await button(page,'게시글 목록').click()
    await list.getByText(title,{exact:true}).click()
    await confirmedPost('return',original.postId)
    await full.waitFor()
    assert.deepEqual(calls,{preview:0,direct:0,regular:0,replies:0,files:0,errors:0,limited:0,roster:1})
    passed('one-lookup-across-reopening')
    assert.deepEqual(await read(original.postId),current)
    passed('identical-post-and-reply-after-restart')
    checkBox(detail)
    checkBox(row)
    passed('mobile-name-and-address-fit')
  }
  begin(phase+'-model-check')
  await noModel('after-reading')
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
  await directBoard(csrfToken)
  receipt.passed = true
} catch (error) {
  receipt.failure = { stage, check, kind: 'browser_check_failed' }
  if (stage.startsWith('direct-')) {
    receipt.failure.timeout = error?.name === 'TimeoutError'
    receipt.failure.assertion = error?.name === 'AssertionError'
    receipt.failure.type = error?.name === 'TypeError'
    receipt.failure.reference = error?.name === 'ReferenceError'
    receipt.failure.detail = await page.locator('.kn-board-reference code').count()
    receipt.failure.badges = await page.locator('.kn-board-reader').count()
    await capture('direct-at-failure')
  }
  // The Python owner redirects this stream into private/, never CI/artifacts.
  console.error(error)
  process.exitCode = 1
} finally {
  writeFileSync(`${output}/${phase}-result.json`, JSON.stringify(receipt, null, 2))
  await browser.close()
}
