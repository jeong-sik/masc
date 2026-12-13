// The station clock lives on the server. Every join starts at its present position.
const $ = id => document.getElementById(id)
const tell = text => { $('playerStatus').textContent=text }
const seconds = () => performance.now()/1000
const duration = s => Math.floor(s/60)+':'+String(Math.floor(s%60)).padStart(2,'0')
let loading
function youtube() {
  if (window.YT?.Player) return Promise.resolve(window.YT)
  if (loading) return loading
  loading=new Promise((resolve,reject)=>{
    const tag=document.createElement('script')
    const timer=setTimeout(failed,12000)
    function failed() {
      clearTimeout(timer)
      tag.remove()
      loading=null
      reject(new Error('YouTube'))
    }
    window.onYouTubeIframeAPIReady=()=>{
      clearTimeout(timer)
      resolve(window.YT)
    }
    tag.onerror=failed
    tag.src='https://www.youtube.com/iframe_api'
    document.head.append(tag)
  })
  return loading
}

export class Receiver {
  constructor(access, history) {
    this.access=access
    this.history=history
    this.running=false
    this.generation=0
    this.sequence=0
    this.reports=new Set()
    this.visible=false
    this.observer=new IntersectionObserver(entries=>{
      this.visible=entries.at(-1).intersectionRatio>=.5
      if (this.visible && !document.hidden) this.offer()
      else if (this.player) {
        this.player.pauseVideo?.()
        this.armed=false
        this.hint('플레이어를 화면에 띄우고 현재 시점부터 다시 들어 주세요.')
      }
    },{threshold:[0,.5]})
    document.addEventListener('visibilitychange',()=>{
      if (!this.running) return
      if (document.hidden) {
        this.cancel()
        tell('화면을 열면 현재 시점에 다시 연결합니다.')
      } else this.restart()
    })
    window.addEventListener('pagehide',()=>this.stop())
    $('resume').addEventListener('click',()=>{
      this.context?.resume().catch(()=>{})
      if (this.player && this.ready && this.visible && this.current?.kind==='song') {
        this.armed=true
        this.offer()
      } else this.restart()
    })
  }
  toggle() {
    if (this.running) { this.stop(); return }
    if (!this.context) this.context=new AudioContext()
    this.context.resume().catch(()=>{})
    this.running=true
    $('listening').hidden=false
    $('tune').textContent='청취 중지'
    this.restart()
  }
  cancel() {
    clearTimeout(this.timer)
    ++this.generation
    this.clear()
  }
  restart() {
    if (!this.running) return
    this.cancel()
    this.poll(this.generation)
  }
  stop() {
    if (!this.running) return
    this.running=false
    this.cancel()
    this.context?.suspend().catch(()=>{})
    $('listening').hidden=true
    $('tune').textContent='지금 듣기'
  }
  clear() {
    ++this.sequence
    clearTimeout(this.expiry)
    clearInterval(this.progress)
    clearTimeout(this.guard)
    this.observer.disconnect()
    if (this.source) { this.source.stop(); this.source.disconnect() }
    this.player?.destroy?.()
    this.current=this.source=this.player=null
    this.ready=this.armed=this.visible=false
    $('video').replaceChildren()
    $('video').hidden=$('resume').hidden=$('external').hidden=true
    $('art').hidden=false
    $('words').textContent=$('elapsed').textContent=$('cue').textContent=''
    $('position').value=0
    tell('')
  }
  hint(message) {
    tell(message)
    $('resume').hidden=false
  }
  active(n) {
    return n===this.sequence && this.running && !document.hidden && seconds()<this.end
  }
  async poll(gen) {
    if (gen!==this.generation || document.hidden) return
    let ms=1100
    try {
      const sent=seconds()
      const air=await this.access('/on-air')
      if (gen!==this.generation || document.hidden) return
      if (air.mode==='off') { this.stop(); return }
      if (!['song','voice'].includes(air.kind)) {
        if (this.current) this.clear()
        $('cue').textContent=air.kind==='unbooked' ? '진행자 섭외 중' : 'DJ 연결 중'
        tell('새 멘트가 도착하면 실시간으로 들려 드립니다.')
        ms=600
      } else if (air.id!==this.current?.id || air.kind!==this.current?.kind) {
        this.clear()
        const transit=(seconds()-sent)/2
        if (air.until-air.now<=transit) { ms=120; return }
        this.current=air
        this.end=seconds()+air.until-air.now-transit
        this.length=air.until-air.started
        this.expiry=setTimeout(()=>this.restart(),(this.end-seconds())*1000)
        this.progress=setInterval(()=>this.meter(),250)
        this.meter()
        $('words').textContent=air.words
        const n=this.sequence
        if (air.kind==='song') this.music(n,air)
        else this.speech(n,air)
      }
    } catch {
      if (gen===this.generation && !this.current) tell('방송 시각을 다시 확인하고 있습니다.')
    } finally {
      if (gen===this.generation && this.running && !document.hidden) this.timer=setTimeout(()=>this.poll(gen),ms)
    }
  }
  elapsed() { return Math.max(0,this.length-this.end+seconds()) }
  meter() {
    const value=Math.min(this.elapsed(),this.length)
    $('position').value=value/this.length
    $('elapsed').textContent=duration(value)+' / '+duration(this.length)
  }
  async speech(n,air) {
    $('cue').textContent='DJ  '+air.host+' · 지금 이야기'
    try {
      const response=await fetch('/voice/'+encodeURIComponent(air.id)+'.mp3', {cache:'no-store',signal:AbortSignal.timeout(7500)})
      if (!response.ok || !this.active(n)) throw new Error('No live voice')
      const decoded=await this.context.decodeAudioData(await response.arrayBuffer())
      if (!this.active(n)) return
      if (this.context.state!=='running') { this.hint('목소리를 들으려면 재생을 눌러 주세요.'); return }
      const offset=this.elapsed()
      if (offset>=decoded.duration) return
      const source=this.context.createBufferSource()
      this.source=source
      source.buffer=decoded
      source.connect(this.context.destination)
      source.start(0,offset)
    } catch {
      if (this.active(n)) this.hint('DJ 목소리에 다시 연결해 주세요.')
    }
  }
  report(n, result) {
    if (!this.active(n)) return
    const id=this.current.id
    const receipt=id+result
    if (this.reports.has(receipt)) return
    this.reports.add(receipt)
    if (this.reports.size>20) this.reports.delete(this.reports.values().next().value)
    this.access('/played',{id,outcome:result}).then(()=>this.history()).catch(()=>{})
  }
  offer() {
    if (!(this.ready && this.armed && this.visible && this.active(this.sequence))) return
    const current=this.current
    if (current?.kind!=='song') return
    this.armed=false
    $('resume').hidden=true
    tell('')
    this.player.loadVideoById({videoId:current.song.video,startSeconds:this.elapsed()})
  }
  async music(n,air) {
    const song=air.song
    this.history()
    $('cue').textContent=song.artist+' · '+song.title
    $('external').href=song.url
    $('external').hidden=false
    const box=$('video')
    $('art').hidden=true
    box.hidden=false
    if (box.clientWidth<200) { tell('화면을 넓히거나 YouTube 링크로 들어 주세요.'); return }
    const holder=document.createElement('div')
    holder.id='youtube'
    box.replaceChildren(holder)
    this.guard=setTimeout(()=>{
      if (this.active(n)) this.hint('공식 플레이어의 재생 버튼을 눌러 주세요.')
    },10000)
    this.armed=true
    try {
      const YT=await youtube()
      if (!this.active(n)) return
      this.player=new YT.Player('youtube',{
        width:'100%',height:'100%',
        playerVars:{origin:location.origin,playsinline:1,controls:1,autoplay:0},
        events:{
          onReady: e=>{
            if (!this.active(n)) return
            this.ready=true
            const frame=e.target.getIframe()
            frame.title=song.artist+' · '+song.title+' · YouTube'
            this.observer.observe(frame)
            if (frame.getBoundingClientRect().bottom>innerHeight) frame.scrollIntoView({block:'center'})
          },
          onAutoplayBlocked:()=>{
            if (this.active(n)) this.hint('자동 재생이 제한됩니다. 재생을 눌러 주세요.')
          },
          onStateChange:e=>{
            if (!this.active(n)) return
            if (e.data===YT.PlayerState.PLAYING) {
              if (!this.visible) { e.target.pauseVideo(); return }
              clearTimeout(this.guard)
              $('resume').hidden=true
              tell('')
              this.report(n,'started')
            } else if (e.data===YT.PlayerState.PAUSED) this.hint('재생을 멈췄습니다. 방송은 계속 진행됩니다.')
            else if (e.data===YT.PlayerState.ENDED) tell('다음 DJ 멘트에 연결합니다.')
          },
          onError:()=>{
            if (!this.active(n)) return
            clearTimeout(this.guard)
            this.hint('이 곡은 여기에서 재생할 수 없어요. YouTube 링크를 확인해 주세요.')
            this.report(n,'unavailable')
          }
        }
      })
    } catch {
      if (this.active(n)) this.hint('YouTube 연결을 확인해 주세요.')
    }
  }
}
