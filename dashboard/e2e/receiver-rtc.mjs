import { chromium, firefox, webkit } from 'playwright'
import assert from 'node:assert/strict'
import { writeFile } from 'node:fs/promises'

const [origin] = process.argv.slice(2)
const mac = process.platform === 'darwin'
const results = []
const issues = []
const shots = 'artifacts/dashboard/looks'

function observe() {
  const p = window.stats = {mic:0, peers:[], contexts:[], stages:[], tracks:[], sends:0, echoes:0}
  if (navigator.mediaDevices) Object.defineProperty(navigator.mediaDevices, 'getUserMedia',
    { value: () => { p.mic++; throw new Error('no capture allowed') } })
  const PC = window.RTCPeerConnection, AC = window.AudioContext
  window.RTCPeerConnection = class extends PC {
    constructor(options) {
      super(options)
      const evidence=this.evidence={events:[],gathered:0,names:0,remote:0,packets:0,sent:0,errors:0,remoteFailures:0,
        iceServers:this.getConfiguration().iceServers.length}
      p.peers.push(this)
      for(const k of ['icegatheringstatechange','iceconnectionstatechange','connectionstatechange']) {
        this.addEventListener(k,()=>evidence.events.push([this.iceGatheringState,this.iceConnectionState,this.connectionState]))
      }
      this.addEventListener('icecandidate',({candidate:c})=>{
        if (c?.candidate) {
          evidence.gathered++
          if(c.address?.endsWith('.local')) evidence.names++
        }
      })
      this.addEventListener('icecandidateerror',()=>evidence.errors++)
    }
    async addIceCandidate(c) {
      try {
        await super.addIceCandidate(c)
        if (c?.candidate) this.evidence.remote++
      } catch(e) {this.evidence.remoteFailures++;throw e}
    }
    createDataChannel(...args) {
      const channel=super.createDataChannel(...args)
      const send=channel.send.bind(channel)
      channel.send=(msg)=>{p.sends++;send(msg)}
      channel.addEventListener('message',()=>p.echoes++)
      return channel
    }
    async getStats(...args) {
      const values=await super.getStats(...args)
      for(const s of values.values()) {
        if(s.type==='inbound-rtp' && s.kind==='audio')this.evidence.packets=s.packetsReceived
        if(s.type==='outbound-rtp' && s.kind==='audio')this.evidence.sent=s.packetsSent
      }
      return values
    }
    close() {
      this.evidence.final=[this.iceGatheringState,this.iceConnectionState,this.connectionState]
      super.close()
    }
  }
  window.AudioContext = class extends AC {
    constructor(...args){super(...args);p.contexts.push(this)}
    createMediaStreamDestination(...args) {
      const out=super.createMediaStreamDestination(...args)
      p.tracks.push(out.stream.getAudioTracks()[0])
      return out
    }
  }
}

import { spawn } from 'node:child_process'
import { createInterface } from 'node:readline'
import { once } from 'node:events'
import { setTimeout as delay } from 'node:timers/promises'
async function control(){
  const peers=[new RTCPeerConnection({iceServers:[]}),new RTCPeerConnection({iceServers:[]})]
  const [from,to]=peers
  const path=peers.map(()=>({local:0,mdns:0,accepted:0,rejected:0,stats:{}}))
  let timer
  try{
    const opened=new Promise(resolve=>{
      timer=setTimeout(()=>resolve('timeout'),24000)
      for (const pc of peers)pc.oniceconnectionstatechange=()=>{
        if(pc.iceConnectionState==='failed')resolve('failed')
      }
      const outgoing=from.createDataChannel('loopback')
      to.ondatachannel=({channel})=>{channel.onmessage=({data})=>channel.send(data)}
      outgoing.onopen=()=>outgoing.send('control')
      outgoing.onmessage=({data})=>resolve(data==='control'?'echo':'unexpected')
    })
    async function send(origin,target,index,description){
      const row=path[index]
      const buffer=[]
      let ready=false
      const deliver=candidate=>target.addIceCandidate(candidate).then(
        ()=>{if(candidate.candidate)row.accepted++},
        ()=>{row.rejected++})
      origin.onicecandidate=({candidate})=>{
        if(!candidate)return
        if(candidate.candidate){row.local++; if(candidate.address?.endsWith('.local'))row.mdns++}
        if(ready)void deliver(candidate)
        else buffer.push(candidate)
      }
      await Promise.all([origin.setLocalDescription(description),target.setRemoteDescription(description)])
      ready=true
      for(const c of buffer) await deliver(c)
    }
    await send(from,to,0,await from.createOffer())
    await send(to,from,1,await to.createAnswer())
    const outcome=await opened
    for(const [i,pc] of peers.entries()){
      path[i].ice=pc.iceConnectionState
      for(const r of (await pc.getStats()).values()){
        if(['local-candidate','remote-candidate','candidate-pair'].includes(r.type))
          path[i].stats[r.type]=(path[i].stats[r.type]||0)+1
      }
    }
    return {outcome,path}
  }finally{clearTimeout(timer);for(const p of peers)p.close()}
}
async function nativeFirefox(){
  const driver=spawn('geckodriver',['--host','127.0.0.1','--port','0'],{stdio:['ignore','pipe','pipe']})
  const exit=once(driver,'exit')
  const listening=new Promise((resolve,reject)=>{
    for (const input of [driver.stdout,driver.stderr]) {
      const lines=createInterface({input})
      lines.on('line', line=>{
        const port=/Listening on 127\.0\.0\.1:(\d+)/.exec(line)
        if(port)resolve('http://127.0.0.1:'+port[1])
      })
    }
    driver.on('error',reject)
    driver.on('exit',()=>reject(new Error('driver stopped before listening')))
  })
  let session
  async function request(path,body,method='POST'){
    const response=await fetch((await listening)+(session?'/session/'+session:'')+path,
      {method,headers:{'content-type':'application/json'},body:JSON.stringify(body),signal:AbortSignal.timeout(48000)})
    const value=(await response.json()).value
    if (!response.ok) throw new Error(path+': '+value.error+' '+value.message.slice(0,170))
    return value
  }
  const js=script=>request('/execute/sync',{script,args:[]})
  async function until(predicate){
    for(let round=0;round<145;round++){
      const value=await js(predicate)
      if(value)return value
      await delay(220)
    }
    throw new Error('did not reach '+predicate)
  }
  async function click(id){
    const el=await request('/element',{using:'css selector',value:'#preview-'+id})
    await request('/element/'+el['element-6066-11e4-a52e-4f735466cecf']+'/click',{})
  }
  try {
    const response=await request('/session',{capabilities:{alwaysMatch:{browserName:'firefox',
      'moz:firefoxOptions':{binary:'/Applications/Firefox.app/Contents/MacOS/firefox',args:[]}}}})
    session=response.sessionId
    const version=response.capabilities.browserVersion
    console.log('STOCK',version,process.platform)
    await request('/timeouts',{pageLoad:22000,script:36000,implicit:4000})
    await request('/url',{url:origin+'/?ch=cinema'})
    await until('return document.querySelector("#preview-open")?.hidden===false')
    const ref=await request('/execute/async',{script:'('+control.toString()+')().then(arguments[0],e=>arguments[0]({error:e.name}))',args:[]})
    console.log('NATIVE CONTROL',JSON.stringify(ref))
    await writeFile(shots+'/control.json',JSON.stringify(ref,null,2))
    assert.ok(ref.path && ref.path.length===2)
    await js('('+observe.toString()+')()')
    await click('open')
    await click('device')
    await click('audio')
    await until('return document.getElementById("preview-audio-result").dataset.state==="passed"')
    await click('run')
    await until('return document.getElementById("preview-result").dataset.state!=="busy"')
    const proof=await js('return ('+collect.toString()+')()')
    console.log('RESULT stock-firefox',version,JSON.stringify(proof))
    results.push({engine:'stock-firefox',version,width:await js('return innerWidth'),...proof})
    await writeFile(shots+'/stock-firefox.png', Buffer.from(await request('/screenshot',undefined,'GET'),'base64'))
    checkResult('stock-firefox',proof,[])
  }finally{
    try { if(session)await request('',undefined,'DELETE') }
    finally { if(driver.exitCode===null)driver.kill(); await exit }
  }
}

function collect(){
      const p=window.stats,room=document.getElementById('preview-room')
      return {state:document.getElementById('preview-result').dataset.state,
        audio:document.getElementById('preview-audio-result').dataset.state,
        peers:p.peers.map(pc=>({...pc.evidence,end:pc.signalingState})),
        microphone:p.mic,contexts:p.contexts.map(a=>a.state), tracks:p.tracks.map(t=>t.readyState),
        stages:p.stages, sends:p.sends, echoes:p.echoes,
        overflow:room.scrollWidth-room.clientWidth}
    }
function checkResult(label,proof){
    assert.equal(proof.audio,'passed')
    assert.equal(proof.microphone,0)
    assert.equal(proof.peers.length,2)
    assert.ok(proof.overflow<=1)
    assert.deepEqual(proof.contexts,['closed','closed'])
    assert.deepEqual(proof.tracks,['ended','ended','ended'])
    assert.ok(proof.peers.every(p=>p.end==='closed'&&p.iceServers===0))
    if(proof.state==='passed'){
      assert.ok(proof.sends>0 && proof.echoes>0 && proof.peers.every(p=>p.packets>0))
      console.log('ACTUAL AUDIO AND ECHO',label)
    } else {
      assert.ok(mac, 'real communication is required on Linux')
      assert.ok(proof.echoes===0 && proof.peers.every(p=>p.packets===0))
      if(proof.state==='gathering')assert.ok(proof.peers.every(p=>p.gathered===0))
      else {
        assert.equal(proof.state,'unreachable')
        assert.ok(proof.peers.some(p=>p.final[1]==='failed'||p.gathered>0))
      }
      console.log('NO CONNECTION',label,proof.state)
    }
}

async function examine(browser, engine, width) {
  const context=await browser.newContext({viewport:{width,height:width===320?568:830},locale:'ko-KR',
    timezoneId:'Asia/Seoul',serviceWorkers:'block',hasTouch:width<480,isMobile:width<480&&engine!=='firefox'})
  const page=await context.newPage()
  const failed=[],blocked=[]
  const label=engine+'-'+width
  page.on('pageerror',e=>failed.push(e.message))
  page.setDefaultTimeout(14000)
  await page.addInitScript(observe)
  try {
    await context.route('**/*',route=>{
      const req=route.request(), dst=new URL(req.url())
      if(req.method()!=='GET'||dst.pathname==='/live/session'||dst.pathname==='/request') {
        blocked.push(req.method());return route.abort()
      }
      if(dst.origin!==origin)return route.abort()
      if(dst.pathname==='/events')return route.fulfill({status:204})
      if(dst.pathname==='/discover')return route.fulfill({json:{items:[]}})
      return route.continue()
    })
    const q=id=>page.locator('#preview-'+id)
    const info=page.waitForResponse(r=>new URL(r.url()).pathname==='/station'&&r.ok())
    await page.goto(origin+'/?ch=cinema',{waitUntil:'domcontentloaded'})
    assert.equal((await (await info).json()).capabilities.live_voice,'preview')
    await page.locator('#request-form[lang=ko] #request-submit:enabled').waitFor()
    await q('open').click()
    await q('device').click()
    await q('audio').click()
    await page.waitForFunction(()=>document.querySelector('#preview-audio-result').dataset.state!=='busy')
    assert.equal(await q('audio-result').getAttribute('data-state'),'passed')
    assert.equal(await page.evaluate(()=>stats.peers.length),0)
    await page.evaluate(()=>{
      const result=document.querySelector('#preview-result')
      new MutationObserver(()=>window.stats.stages.push(result.textContent)).observe(result,
        {childList:true,subtree:true,characterData:true})
    })
    await q('run').click()
    await page.waitForFunction(()=>document.getElementById('preview-result').dataset.state!=='busy',null,{timeout:33000})
    await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>resolve(true)))))
    const geometry=await page.evaluate(()=>{
      const node=id=>document.querySelector('#preview-'+id)
      const r=node('result').getBoundingClientRect(), parent=node('result').closest('dl').getBoundingClientRect()
      const covered=['run','audio','result'].filter(k=>{
        const el=node(k), box=el.getBoundingClientRect()
        return !el.contains(document.elementFromPoint(box.left+box.width/2,box.top+box.height/2))
      })
      return {overflow:Math.max(0,r.bottom-parent.bottom,parent.top-r.top),covered,
        overlap:Math.max(0,r.bottom-node('run').getBoundingClientRect().top)}
    })
    console.log('GEOMETRY',label,JSON.stringify(geometry))
    const proof=await page.evaluate(collect)
    console.log('RESULT',label,JSON.stringify(proof))
    results.push({engine,version:browser.version(),width,...proof})
    await page.screenshot({path:shots+'/'+label+'.png',animations:'disabled'})
    assert.deepEqual(blocked,[])
    assert.deepEqual(failed,[])
    assert.deepEqual(geometry.covered,[]);assert.ok(geometry.overlap<=1 && geometry.overflow<=1)
    checkResult(label,proof)
    await page.evaluate(()=>{document.getElementById('preview-run').click();document.getElementById('preview-listener').click()})
    await page.waitForFunction(()=>window.stats.contexts.length===3 && window.stats.contexts.every(c=>c.state==='closed'))
    assert.equal(await q('result').getAttribute('data-state'),'cancelled')
    assert.equal(await page.evaluate(()=>window.stats.mic),0)
    assert.deepEqual(blocked,[])
    assert.deepEqual(failed,[])
  } catch (e) {
    issues.push(label)
    console.error(label,'ERROR',e.message,failed,blocked)
    await page.screenshot({path:shots+'/'+label+'-failure.png'}).catch(()=>{})
  } finally {await context.close()}
}
if (mac) {
  try { await nativeFirefox() }
  catch(error) { console.error('STOCK ERROR',String(error)); issues.push('stock-firefox') }
}
for(const [engine,launcher] of Object.entries(mac ? {firefox,chromium,webkit} : {chromium,firefox})) {
  const browser=await launcher.launch(engine==='chromium'?{headless:false,args:['--disable-background-networking','--mute-audio']}: {})
  try {
    console.log('ENGINE',engine,browser.version(),process.platform)
    for (const width of [1280,320])await examine(browser,engine,width)
  }finally{await browser.close()}
}
await writeFile(shots+'/receiver.json',JSON.stringify({os:process.platform,results,issues},null,2))
assert.deepEqual(issues,[])
