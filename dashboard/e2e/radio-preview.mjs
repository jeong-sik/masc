import assert from 'node:assert/strict'
import { writeFile } from 'node:fs/promises'
import { pathToFileURL } from 'node:url'
import { chromium, firefox, webkit } from 'playwright'

const [sample, enabled, broken] = process.argv.slice(2)
const mac = process.platform === 'darwin'
const engine = process.env.RADIO_ENGINE || 'chromium'
const shots = 'artifacts/dashboard/looks'
const file = pathToFileURL(shots + '/radio-preview.html').href
const browser = await ({chromium,webkit,firefox})[engine].launch(engine === 'chromium'
    ? { headless: false, args: ['--disable-background-networking','--mute-audio'] } : {})
const results = []
const errors = []
console.log(engine, browser.version(), process.platform)

function observe() {
  const probe = window.check = { microphones: 0, pcs: [], sources: [], sounds: [], contexts: [], stats: [], cancelled: 0,
    candidates: [], ended: [], streams: [], sample: false, sent: 0, replies: 0, resumed:new WeakSet(), traces:[] }
  if (navigator.mediaDevices) Object.defineProperty(navigator.mediaDevices, 'getUserMedia', { value: () => {
    probe.microphones++
    throw new Error('no microphone')
  }})
  // Keep the real media and ICE implementations. Retain only enough evidence
  // to see the two directions, packet counts and resource lifetime.
  const Peer = window.RTCPeerConnection
  if (Peer) window.RTCPeerConnection = class extends Peer {
    constructor(...args) {
      super(...args)
      this.index = probe.pcs.length
      probe.pcs.push(this)
      probe.stats.push(0)
      probe.candidates.push(0)
      this.addEventListener('icecandidate',event=>{if(event.candidate)probe.candidates[this.index]++})
    }
    createDataChannel(...args) {
      const channel=super.createDataChannel(...args)
      channel.addEventListener('open',()=>probe.sent++)
      channel.addEventListener('message',()=>probe.replies++)
      return channel
    }
    close() {
      probe.ended.push([this.iceGatheringState,this.iceConnectionState,this.connectionState])
      super.close()
    }
    addTrack(...args) { probe.sources.push(args[0]); return super.addTrack(...args) }
    async getStats(...args) {
      const stats = await super.getStats(...args)
      for (const r of stats.values()) if (r.type === 'inbound-rtp' && r.kind === 'audio') {
        probe.stats[this.index] = r.packetsReceived
      }
      return stats
    }
  }
  const Context = window.AudioContext
  if (Context) window.AudioContext = class extends Context {
    constructor(...args) {
      super(...args)
      probe.contexts.push(this)
      this.trace=[this.state]
      probe.traces.push(this.trace)
      this.addEventListener('statechange',()=>this.trace.push(this.state))
    }
    resume() {
      const p=super.resume()
      const complete=()=>{probe.resumed.add(this);this.trace.push('resumed:'+this.state)}
      p.then(complete,complete)
      return p
    }
    close() { this.trace.push('closing:'+this.state);return super.close() }
    suspend() { this.trace.push('suspending:'+this.state);return super.suspend() }
    createMediaStreamDestination(...args) {
      const destination=super.createMediaStreamDestination(...args)
      probe.streams.push(destination.stream.getAudioTracks()[0])
      return destination
    }
    createAnalyser(...args) {
      const node=super.createAnalyser(...args)
      const original=node.getFloatTimeDomainData.bind(node)
      node.getFloatTimeDomainData=array=>{
        original(array)
        probe.sample ||= array.some(value=>Number.isFinite(value) && value>0)
      }
      return node
    }
  }
  if (location.protocol === 'file:') return
  // No speech engine is invoked. Only the three candidates below are offered
  // on the test receiver. Verify filtering and the two callbacks in the page.
  Object.defineProperty(window, 'SpeechSynthesisUtterance', { value: class {
    constructor(text) { this.text = text }
  }})
  Object.defineProperty(window, 'speechSynthesis', { value: {
    addEventListener() {}, cancel() { probe.cancelled++ },
    speak(line) { probe.sounds.push(line) },
    getVoices() { return [
      {lang:'ko-KR',localService:false,name:'remote'},
      {lang:'ko-KR',localService:true,name:'a'}, {lang:'ko-KR',localService:true,name:'b'},
    ] },
  }})
}

async function measure(page, tag, target = 'body') {
  await page.evaluate(() => document.fonts.ready.then(() => true))
  if (target !== 'body') await page.locator(target).scrollIntoViewIfNeeded()
  await page.bringToFront()
  await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done(true)))))
  const dims = await page.evaluate(() => {
    const modal = document.querySelector('dialog[open]')
    const root = document.documentElement
    const clipped = modal && [...modal.querySelectorAll('#preview-dismiss,.call-modes button')].filter(el=>{
      const bounds=el.getBoundingClientRect()
      return !el.contains(document.elementFromPoint(bounds.x+bounds.width/2,bounds.y+bounds.height/2))
    })
    return { width: innerWidth, height: innerHeight, clipped: clipped?.map(el=>el.id),
      horizontal: root.scrollWidth - root.clientWidth, modal: modal && modal.scrollWidth - modal.clientWidth,
      controls: modal && [...modal.querySelectorAll('button,textarea,input')].filter(el => {
        if (!el.offsetWidth) return false
        const rect = el.getBoundingClientRect()
        return rect.x < 0 || rect.right > innerWidth + 1
      }).map(el=>el.id) }
  })
  const path = shots + '/' + engine + '-' + tag + '.png'
  const png=await page.screenshot({ path, fullPage: false, animations:'disabled' })
  assert.deepEqual([png.readUInt32BE(16),png.readUInt32BE(20)], [dims.width,dims.height])
  console.log('Geometry', tag, JSON.stringify(dims))
  assert.ok(dims.horizontal <= 1 && (dims.modal ?? 0) <= 1 && !dims.controls?.length && !dims.clipped?.length)
}

async function test(label, url, width, height, testFn, { forwarded = false, calls = false } = {}) {
  const context = await browser.newContext({viewport:{width,height}, locale:'ko-KR', timezoneId:'Asia/Seoul',
      serviceWorkers:'block', isMobile:engine!=='firefox' && width<500, hasTouch:width<500,
      ...(forwarded ? { extraHTTPHeaders:{'X-Forwarded-For':'192.0.2.2'} } : {})})
  const page = await context.newPage()
  const sessions = [], requests = [], leaked = [], failures = [], songReads = []
  page.on('pageerror', e=>failures.push(String(e)))
  page.setDefaultTimeout(12000)
  await page.addInitScript(calls ? endpoints : observe)
  await context.route('**/*', async route => {
    const req = route.request()
    const dest = new URL(req.url())
    if (dest.protocol === 'file:' && url === file && dest.href === file) return route.continue()
    if (url === file || dest.origin !== url) {
      if (url === file) leaked.push(dest.protocol)
      return route.abort()
    }
    if (dest.pathname === '/discover') return route.fulfill({json:{items:[]}})
    if (dest.pathname === '/live/context') songReads.push(dest.search)
    if (dest.pathname === '/live/session') {
      sessions.push(req.postDataJSON().role)
      if (!calls) return route.abort()
      const answer = await page.evaluate(offer => window.probe.answer(offer), req.postDataJSON())
      return route.fulfill({json:answer})
    }
    if (dest.pathname === '/request') requests.push(req.postDataJSON().channel)
    if (dest.pathname === '/events') return route.fulfill({status:204})
    return route.continue()
  })
  const title = label + '-' + width
  const q = name => page.locator('#preview-'+name)
  try {
    let offer = 'offline'
    if (url === file) await page.goto(file)
    else {
      const info = page.waitForResponse(resp => new URL(resp.url()).pathname === '/station' && resp.ok())
      await page.goto(url + '/?ch=cinema', {waitUntil:'domcontentloaded'})
      offer = (await (await info).json()).capabilities.live_voice
      await page.locator('#request-form[lang=ko] #request-submit:enabled').waitFor()
    }
    await testFn({page, q, width, title, offer, requests, sessions})
    if (!calls) {
      assert.equal(await page.evaluate(()=>check.microphones),0)
      assert.deepEqual(sessions,[])
    }
    assert.deepEqual(leaked,[])
    assert.deepEqual(failures,[])
    assert.ok(songReads.every(query=>query === '?ch=cinema'))
    assert.equal(requests.length, label === 'receiver' && width === 1280 ? 1 : 0)
    console.log('PASS',title,JSON.stringify({offer,requests,sessions,lookups:songReads.length,externalFileRequests:leaked.length}))
  } catch (e) {
    console.log('FAIL',title,String(e), JSON.stringify({failures,leaked,requests,sessions}))
    console.log('Trace',title,JSON.stringify(await page.evaluate(()=>window.check?.traces).catch(()=>[])))
    console.error(e.stack)
    errors.push(title)
    await page.screenshot({path:shots+'/'+engine+'-'+title+'-failure.png'}).catch(()=>{})
  } finally {
    await context.close()
  }
}

async function device({page,q,title}) {
  await q('device').click()
  const baseline=await page.evaluate(()=>check.contexts.length)
  await q('audio').click()
  await page.waitForFunction(()=>document.getElementById('preview-audio-result').dataset.state!=='busy')
  const signal=await page.evaluate(()=>({
    state:document.getElementById('preview-audio-result').dataset.state,
    tracks:check.streams.map(t=>t.readyState), pcs:check.pcs.length,
    sample:check.sample, ended:check.contexts.at(-1).state, microphones:check.microphones
  }))
  console.log(title, 'WebAudio', JSON.stringify(signal))
  assert.deepEqual(signal,{state:'passed', tracks:['ended'], pcs:0, sample:true, ended:'closed', microphones:0})
  await q('run').click()
  await page.waitForFunction(()=>document.getElementById('preview-result').dataset.state!=='busy', null, {timeout:31000})
  const status = await page.evaluate(baseline=>({
    state:document.getElementById('preview-result').dataset.state,
    audio:document.getElementById('preview-audio-result').dataset.state,
    packets:check.stats, peers:check.pcs.map(pc=>pc.signalingState), contexts:check.contexts.slice(baseline).map(c=>c.state),
    tracks:check.sources.map(t=>t.readyState), microphones:check.microphones,
    candidates:check.candidates, final:check.ended, sent:check.sent, replies:check.replies,
    ice:check.pcs.map(pc=>pc.getConfiguration().iceServers.length)
  }),baseline)
  console.log(title,'WebRTC',JSON.stringify(status))
  results.push({title,signal,...status})
  await measure(page,title+'-device','#preview-run')
  assert.equal(status.audio,'passed')
  assert.deepEqual(status.peers,['closed','closed'])
  assert.deepEqual(status.contexts,['closed','closed'])
  assert.deepEqual(status.ice,[0,0])
  assert.equal(status.microphones,0)
  if (mac && status.state==='gathering') {
    // On macOS runners without a local route, assert the actual failing
    // stage, release and continued access to the rest of the receiver.
    assert.equal(status.final[0][0],'gathering')
    assert.deepEqual(status.candidates,[0,0])
    assert.deepEqual(status.tracks,['ended'])
    assert.equal(status.replies,0)
    assert.deepEqual(status.packets,[0,0])
    console.log('NO TRANSPORT: no ICE candidates',title)
  } else if (mac && status.state==='disconnected') {
    assert.ok(status.candidates.every(count=>count>0))
    assert.ok(status.final.some(([,ice,conn])=>ice==='failed' && conn==='failed'))
    assert.deepEqual(status.tracks,['ended','ended'])
    assert.equal(status.replies,0)
    assert.deepEqual(status.packets,[0,0])
    console.log('NO TRANSPORT: browser reported ICE failure',title)
  } else if (mac && status.state==='timeout') {
    assert.ok(status.candidates.every(count=>count>0))
    assert.ok(status.final.every(([,ice])=>['new','checking'].includes(ice)))
    assert.deepEqual(status.tracks,['ended','ended'])
    assert.equal(status.replies,0)
    assert.deepEqual(status.packets,[0,0])
    console.log('NO TRANSPORT: no connection or data',title)
  } else {
    assert.equal(status.state,'passed')
    assert.deepEqual(status.tracks,['ended','ended'])
    assert.ok(status.packets.length===2 && status.packets.every(i=>i>0))
    assert.equal(status.replies,1)
  }
  await page.evaluate(()=>{ document.getElementById('preview-run').click();document.getElementById('preview-studio').click() })
  await page.waitForFunction(count=>check.contexts.length===count+3 &&
    check.contexts.slice(count).every(c=>check.resumed.has(c) && c.state==='closed'), baseline)
  await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done(true)))))
  const history=await page.evaluate(count=>({
    traces:check.traces.slice(count),end:check.contexts.slice(count).map(c=>c.state)
  }),baseline)
  assert.deepEqual(history.end,['closed','closed','closed'])
  console.log('Cancellation',title,JSON.stringify(history))
  assert.equal(await q('result').getAttribute('data-state'),'cancelled')
}
function endpoints() {
  if (location.protocol !== 'http:') return
  const peers = {}
  const contexts = []
  function silence() {
    const context = new AudioContext()
    const destination = context.createMediaStreamDestination()
    contexts.push({ context, destination })
    return destination.stream
  }
  const probe = window.probe = { peers, callers: [], microphones: [], sent: [], closed: [], trackEnds: [] }
  const NativePeer = window.RTCPeerConnection
  // Retain a reference to each actual caller, so a UI change alone cannot prove hangup.
  window.RTCPeerConnection = class extends NativePeer {
    constructor(...args) { super(...args); probe.callers.push(this) }
  }
  // The input is a silent track. Observe mute and termination on the actual track.
  Object.defineProperty(navigator.mediaDevices, 'getUserMedia', { value: async () => {
    const stream = silence()
    probe.microphones.push(stream.getAudioTracks()[0])
    return stream
  } })
  probe.answer = async ({ role, sdp }) => {
    const pc = new NativePeer({ iceServers: [] })
    peers[role] = { pc }
    pc.ontrack = ({ track }) => {
      peers[role].inbound = track
      track.onended = () => probe.trackEnds.push(role)
    }
    pc.ondatachannel = ({ channel }) => {
      const send = event => channel.send(JSON.stringify(event))
      peers[role].channel = channel
      peers[role].send = send
      channel.onclose = () => probe.closed.push(role)
      channel.onmessage = ({ data }) => {
        const msg = JSON.parse(data)
        probe.sent.push({ role, msg })
        if (msg.type === 'session.close') send({ type: 'session.closed', usage: { seconds: 3 } })
      }
      const start = () => {
        send({ type: 'session.started' })
        send({ type: 'session.output_transcript.delta', delta: role === 'panel' ? '두 번째 목소리입니다.' : '함께 들어 봅시다.' })
      }
      if (channel.readyState === 'open') start()
      else channel.onopen = start
    }
    await pc.setRemoteDescription({ type: 'offer', sdp })
    const stream = silence()
    pc.addTrack(stream.getAudioTracks()[0], stream)
    await pc.setLocalDescription(await pc.createAnswer())
    if (pc.iceGatheringState !== 'complete') await new Promise(resolve => {
      pc.onicegatheringstatechange = () => {
        if (pc.iceGatheringState === 'complete') resolve()
      }
    })
    return { session: { id: 'local-' + role }, transport: { type: 'webrtc', sdp: pc.localDescription.sdp } }
  }
  probe.requestDraft = () => {
    const send = event => peers.listener.send({ type: 'response.event', delegation_id: 'ask', event })
    const response = { id: 'local', usage: { total_tokens: 12 } }
    send({ type: 'response.created', response })
    send({ type: 'response.output_item.done', item: {
      type: 'function_call', call_id: 'draft', name: 'radio_request_draft',
      arguments: JSON.stringify({ query: '연습 신청', note: '직접 보냅니다' }),
    } })
    send({ type: 'response.completed', response })
  }
  probe.cleanup = async () => {
    for (const { pc } of Object.values(peers)) pc.close()
    for (const { context, destination } of contexts) {
      for (const track of destination.stream.getTracks()) track.stop()
      await context.close()
    }
  }
}


async function listener({page,q,width,title,offer,requests}, offline) {
  if (offline) await measure(page,title)
  else {
    assert.equal(offer,'preview')
    assert(await page.locator('#live-open').isHidden())
    await measure(page,title+'-launch','#preview-open')
    await page.locator('#req-query').fill('기존 곡')
  }
  await q('open').click()
  await q('room').waitFor()
  await page.waitForFunction(()=>document.querySelector('#preview-now:enabled'))
  assert.equal(await q('current').textContent(), '여름 정거장 · 산책길의 작은 불빛')
  assert.equal(await q('previous').textContent(), '초록 찻집 · 일요일의 창가')
  assert.doesNotMatch(await q('room').innerText(), /NOT_A_PUBLIC_SONG|NOT_AN_AI_TOPIC/)
  await q('last').click()
  assert.equal(await q('query').inputValue(), '초록 찻집 · 일요일의 창가')
  await q('now').click()
  await q('note').fill('테스트 신청입니다')
  await measure(page, title+'-songs','#preview-apply')
  await device({page,q,title})
  await q('host').fill('오늘은 어느 골목을 걸을까요?')
  await q('panel').fill('시장 옆 빵집부터 들러요.')
  await q('next').click()
  assert.match(await q('line').textContent(),/어느 골목/)
  await q('next').click()
  assert.match(await q('line').textContent(),/빵집/)
  if (!offline) {
    await q('read').click()
    await page.evaluate(()=>check.sounds[0].onend())
    assert.deepEqual(await page.evaluate(()=>check.sounds.map(s=>[s.voice.name,s.text])),
        [['a','오늘은 어느 골목을 걸을까요?'],['b','시장 옆 빵집부터 들러요.']])
    await q('read').click()
    assert.equal(await page.evaluate(()=>check.cancelled),1)
    await page.evaluate(()=>check.sounds[1].onend())
  }
  await measure(page, title+'-script','#preview-line')
  assert.ok(await page.evaluate(()=>window.check.contexts.at(-1).state==='closed'))
  await q('listener').click()
  await page.locator('#preview-apply:enabled').waitFor()
  assert.equal(await q('note').inputValue(), '테스트 신청입니다')
  if (!offline) {
    page.once('dialog', d=>d.dismiss())
    await q('apply').click()
    assert(await q('room').isVisible())
    assert.equal(await page.locator('#req-query').inputValue(),'기존 곡')
    page.once('dialog', d=>d.accept())
  }
  await q('apply').click()
  await q('room').waitFor({state:'hidden'})
  const song = page.locator(offline ? '#song' : '#req-query')
  const message = page.locator(offline ? '#note' : '#req-note')
  assert.equal(await song.inputValue(),'여름 정거장 · 산책길의 작은 불빛')
  assert.equal(await message.inputValue(),'테스트 신청입니다')
  assert(await song.evaluate(el=>el===document.activeElement))
  assert.deepEqual(requests,[])
  if (offline) {
    await page.locator('#clear').click()
    assert.equal(await song.inputValue(),'')
    for (const [id, target] of [['diagnose','check'], ['rehearse','script']]) {
      await page.locator('#'+id).click()
      assert(await q(target).isVisible())
      await q('dismiss').click()
    }
  } else if (width === 1280) {
    await page.locator('#req-listener').fill('연습 청취자')
    const submitted = page.waitForResponse(r=>new URL(r.url()).pathname==='/request')
    await page.locator('#request-submit').click()
    assert.equal((await submitted).status(),201)
    assert.deepEqual(requests,['cinema'])
  }
}

async function legacy({page,q,offer,requests,sessions}) {
  assert.equal(offer,'ready')
  assert(await q('open').isVisible())
  const live = name=>page.locator('#live-'+name)
  await live('open').click()
  await page.evaluate(()=>document.getElementById('preview-open').click())
  assert(await q('room').isHidden())
  await live('studio').click()
  await live('opening').fill('퇴근길에 들려줄 이야기가 있나요?')
  await live('start').click()
  await page.locator('#live-room[data-call=connected]').waitFor()
  await page.waitForFunction(()=>probe.sent.some(s=>s.msg.type==='session.commentary.append'))
  assert.equal(await page.evaluate(()=>probe.microphones.length),0)
  assert.deepEqual([...sessions].sort(),['host','panel'])
  await live('stop').click()
  await page.waitForFunction(()=>probe.callers.every(pc=>pc.signalingState==='closed'))
  await live('listener').click()
  await live('start').click()
  await page.locator('#live-room[data-call=connected]').waitFor()
  await page.evaluate(()=>probe.requestDraft())
  await live('apply').waitFor()
  await live('apply').click()
  await page.waitForFunction(()=>probe.callers.length===3 && probe.callers.every(pc=>pc.signalingState==='closed'))
  assert.equal(await page.locator('#req-query').inputValue(),'연습 신청')
  assert.equal(await page.locator('#req-note').inputValue(),'직접 보냅니다')
  assert.deepEqual(await page.evaluate(()=>probe.microphones.map(t=>t.readyState)),['ended'])
  assert.deepEqual(requests,[])
  await page.evaluate(()=>probe.cleanup())
}

try {
  for (const [width,height] of [[1280,900],[390,844],[320,568]]) {
    await test('offline',file,width,height, f=>listener(f,true))
    if (sample) await test('receiver',sample,width,height, f=>listener(f,false))
  }
  if (sample) {
    await test('broken',broken,390,844, async ({offer,page,q})=>{
      assert.equal(offer,'configuration')
      assert(await page.locator('#live-open').isHidden())
      await q('open').click()
      await q('device').click()
      assert.match(await q('config').textContent(),/확인 필요/)
      await page.keyboard.press('Escape')
      assert(await q('room').isHidden())
    })
    await test('forwarded',enabled,390,844,async ({page,q,offer})=>{
      assert.equal(offer,undefined)
      assert(await q('open').isHidden())
      assert(await page.locator('#live-open').isHidden())
    },{forwarded:true})
    if (!mac || results.some(r=>r.title.startsWith('receiver-') && r.state==='passed')) {
      await test('configured',enabled,1280,900,legacy,{calls:true})
    } else {
      await test('configured-ui',enabled,1280,900,async ({offer,page,q})=>{
        assert.equal(offer,'ready')
        await q('open').click()
        await page.evaluate(()=>document.getElementById('live-open').click())
        assert(await page.locator('#live-room').isHidden())
        assert(await q('room').isVisible())
      })
    }
  }
} finally {
  await writeFile(shots+'/'+engine+'-results.json',JSON.stringify({browser:browser.version(),results,errors},null,2))
  await browser.close()
}
assert.deepEqual(errors,[])
