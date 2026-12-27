// Diagnose missing transport with both sandboxed files and a loopback document.
// Collect states and counts only. No SDP, addresses or audio leave the tab.
import { chromium, webkit } from 'playwright'
import { createServer } from 'node:http'
import { once } from 'node:events'
import { readFile } from 'node:fs/promises'
import { pathToFileURL } from 'node:url'
import assert from 'node:assert/strict'

const path = 'artifacts/dashboard/looks/radio-preview.html'
const data = await readFile(path)
const server = createServer((request, reply)=>{
  if (request.url !== '/') return reply.writeHead(404).end()
  reply.writeHead(200, {'Content-Type':'text/html; charset=utf-8'})
  reply.end(data)
})
server.listen(0,'127.0.0.1')
await once(server, 'listening')
const urls = [pathToFileURL(path).href,'http://127.0.0.1:'+server.address().port+'/']

function observe() {
  const Peer=window.RTCPeerConnection
  const peers = []
  const started=performance.now()
  const record=window.signals={mic:0,candidates:[],states:[],peer:[],data:[],stats:[],errors:[]}
  if (navigator.mediaDevices) Object.defineProperty(navigator.mediaDevices,'getUserMedia',{value:()=>{
    record.mic++
    throw new Error('no microphone')
  }})
  const mark=(...s)=>record.states.push([Math.round(performance.now()-started),...s])
  for (const k of ['setLocalDescription','setRemoteDescription','addIceCandidate','createOffer','createAnswer','close']) {
    const old=Peer.prototype[k]
    Peer.prototype[k]=function (...args) {
      const i = peers.indexOf(this)
      mark(i,k,this.signalingState)
      return old.apply(this,args)
    }
  }
  const sender=Peer.prototype.addTrack
  Peer.prototype.addTrack=function(...args) {
    window.trackPeer(this)
    return sender.apply(this,args)
  }
  window.trackPeer = pc => {
    if (peers.includes(pc)) return pc
    const i=peers.push(pc)-1
    record.candidates[i]=0
    for (const [e,s] of [['iceconnectionstatechange','iceConnectionState'],['icegatheringstatechange','iceGatheringState'],['connectionstatechange','connectionState']]) {
      pc.addEventListener(e,()=>mark(i,e,pc[s]))
    }
    pc.addEventListener('icecandidate',e=>{ if(e.candidate)record.candidates[i]++;else mark(i,'complete-candidates') })
    pc.addEventListener('icecandidateerror',e=>record.errors.push(['ICE',e.errorCode]))
    pc.addEventListener('track',()=>mark(i,'track'))
    return pc
  }
  window.connect=async mode=>{
    const context = new AudioContext()
    await context.resume()
    const output = context.createMediaStreamDestination()
    const source = context.createConstantSource()
    source.offset.value=0
    source.connect(output)
    source.start()
    const a=trackPeer(new Peer({iceServers:[]}))
    const b=trackPeer(new Peer({iceServers:[]}))
    const streams = [output.stream, context.createMediaStreamDestination().stream]
    const dc = a.createDataChannel('local')
    dc.onopen=()=>dc.send('hi')
    b.ondatachannel=({channel})=>{channel.onmessage=({data})=>record.data.push(data==='hi')}
    const add = (pc,candidate)=>{
      if(candidate)pc.addIceCandidate(candidate).catch(e=>record.errors.push(['candidate',e.name]))
    }
    const early = new Map([[a,[]],[b,[]]])
    function pass(local,remote) {
      local.onicecandidate = ({candidate})=>{
        if (!remote.remoteDescription) early.get(remote).push(candidate)
        else add(remote,candidate)
      }
    }
    pass(a,b)
    pass(b,a)
    async function sdp(src,dst,description) {
      await src.setLocalDescription(description)
      await dst.setRemoteDescription(description)
      for (const item of early.get(dst)) add(dst,item)
    }
    try {
      if (mode === 'media') a.addTrack(streams[0].getAudioTracks()[0],streams[0])
      await sdp(a,b,await a.createOffer())
      if (mode === 'media') b.addTrack(streams[1].getAudioTracks()[0],streams[1])
      await sdp(b,a,await b.createAnswer())
      for(let i=0;i<60;i++){
        if(i>=3 && record.data.length)break
        await new Promise(r=>setTimeout(r,200))
      }
      for(const peer of [a,b]){
        const stats = await peer.getStats()
        record.peer.push([peer.iceConnectionState,peer.iceGatheringState,peer.connectionState])
        record.stats.push([...stats.values()].filter(x=>x.type==='inbound-rtp').map(x=>[x.kind,x.packetsReceived]))
      }
    } catch(e) {record.errors.push([e.name,e.code])}
    finally {a.close();b.close(); for(const stream of streams)for(const t of stream.getTracks())t.stop();await context.close()}
  }
}

try {
  for (const engine of [webkit,chromium]) {
    const browser=await engine.launch()
    console.log(engine.name(),browser.version())
    try {
      for (const url of urls) for(const mode of engine===webkit?['native','media','data']:['native']) {
        const context=await browser.newContext({locale:'ko-KR'})
        try{
          const page=await context.newPage()
          page.on('pageerror',e=>console.error(e.name))
          await page.addInitScript(observe)
          await page.goto(url)
          await page.locator('#diagnose').click()
          if(mode==='native'){
            await page.locator('#preview-run').click()
            await page.waitForFunction(()=>document.getElementById('preview-result').dataset.state!=='busy', null, {timeout:30000})
          } else {
            await page.evaluate(m=>document.querySelector('#preview-run').onclick=()=>{window.done=connect(m)},mode)
            await page.locator('#preview-run').click()
            await page.evaluate(()=>window.done)
          }
          const result=await page.evaluate(()=>[document.getElementById('preview-result').dataset.state,signals])
          console.log('Network',engine.name(),new URL(url).protocol,mode,JSON.stringify(result))
          assert.equal(result[1].mic,0)
        } finally {await context.close()}
      }
    } finally {await browser.close()}
  }
} finally {server.close()}
