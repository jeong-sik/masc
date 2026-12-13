// The station clock lives on the server. Every join starts at its present position.
const $ = id => document.getElementById(id)
const tell = text => { $('playerStatus').textContent=text }
const seconds = () => performance.now()/1000
const duration = s => Math.floor(s/60)+':'+String(Math.floor(s%60)).padStart(2,'0')
function receipt() {
  return Array.from(crypto.getRandomValues(new Uint8Array(32)), b=>b.toString(16).padStart(2,'0')).join('')
}
function videoId(player) {
  try { return player.getVideoData()?.video_id } catch { return null }
}
function playbackTime(player) {
  try { return player.getCurrentTime() } catch { return null }
}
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
    this.request=0
    this.sequence=0
    this.reports=new Map()
    // The listener's pause survives clock expiry and frame replacement.
    this.pausedCue=null
    this.visible=false
    this.anchor=$('dock').parentElement
    this.pin=()=>{
      if (!this.running || this.current?.kind!=='song' || $('video').hidden) return
      const bounds=this.anchor.getBoundingClientRect()
      $('dock').classList.toggle('floating',bounds.top < -80 || bounds.top>innerHeight-180)
    }
    window.addEventListener('scroll',this.pin,{passive:true})
    window.addEventListener('resize',()=>{
      this.pin()
      if (this.videoWait==='width' && $('dock').clientWidth>=200) this.videoWait=null
    })
    window.addEventListener('online',()=>{
      if (this.videoWait==='network') this.videoWait=null
    })
    $('hear').addEventListener('click',()=>this.manual())
    for (const id of ['external','direct']) {
      $(id).addEventListener('click',event=>{
        if (!this.valid() || this.current?.kind!=='song') { event.preventDefault(); return }
        const url=new URL(this.current.song.url)
        url.searchParams.set('t',Math.floor(this.elapsed())+'s')
        $(id).href=url.href
      })
    }
    this.observer=new IntersectionObserver(entries=>{
      const entry=entries.at(-1)
      if (!this.ready || entry.target!==this.player?.getIframe()) return
      this.visible=entry.intersectionRatio>=.5
      if (this.parked) return
      if (document.hidden) { this.hideSong(); return }
      if (this.visible) this.offer()
      else if (this.player) {
        this.pin()
        if ($('dock').classList.contains('floating')) return
        this.player.pauseVideo?.()
        this.hint('플레이어를 화면에 띄우고 현재 시점부터 다시 들어 주세요.')
      }
    },{threshold:[0,.5]})
    document.addEventListener('visibilitychange',()=>{
      if (!this.running) return
      if (this.current && !this.valid()) { this.refresh(); return }
      // Do not reset a voice, a cued video, or the user's audio context on tab changes.
      // Only a foreground player can start or continue a YouTube video.
      if (document.hidden) { this.hideSong(); return }
      this.pin()
      this.refresh()
    })
    window.addEventListener('pagehide',()=>this.stop())
    $('resume').addEventListener('click',()=>{
      if (this.parked) return
      if (this.current && !this.valid()) { this.refresh(); return }
      this.context?.resume().catch(()=>{})
      if (this.ready && this.current?.kind==='song') this.manual()
      else this.restart()
    })
  }
  hideSong(target=this.ready ? this.player : null) {
    if (this.current?.kind!=='song') return
    this.awaitingClock=true
    this.verify=null
    if (!target) return
    // Visibility events can arrive in either order. Preserve an untried
    // offer or a pause we initiated, without resuming a user's pause.
    if (!this.armed && this.ready) {
      const state=target.getPlayerState()
      if (state===1 || state===3) this.returning=true
    }
    target.pauseVideo()
  }
  manual() {
    if (document.hidden || this.parked) return
    if (this.current && !this.valid()) { this.refresh(); return }
    this.pausedCue=this.reconnectAt=this.blockedCue=null
    $('hear').hidden=false
    $('direct').hidden=true
    if (!this.valid()) { this.restart(); return }
    this.context?.resume().catch(()=>{})
    const p=this.player
    if (!(this.ready && p && this.current?.kind==='song')) { this.restart(); return }
    this.pin()
    if (!this.visible) p.getIframe().scrollIntoView({block:'center'})
    this.pausedAt=null
    this.armed=this.returning=false
    this.firstPlay=true
    const id=this.current.song.video
    const state=p.getPlayerState()
    if (videoId(p)!==id || state===-1 || state===5 || state===0) {
      p.loadVideoById({videoId:id,startSeconds:this.elapsed()})
    } else if (state===1) p.seekTo(this.elapsed(),true)
    else {
      this.pausedAt=playbackTime(p)
      p.playVideo()
    }
    if (p.isMuted?.()) p.unMute()
    if (p.getVolume?.()===0) p.setVolume(60)
    $('sound').textContent='재생 연결 중'
    this.watchStart()
  }
  readyToPlay() {
    // A failed autoplay can leave WebKit on a black, unstarted frame.
    // Cueing presents the official player's own accessible play control.
    const p=this.player
    if (!this.ready || !p || !this.active(this.sequence) || this.current?.kind!=='song') return
    const state=p.getPlayerState()
    if (state===1) return
    this.blockedCue=this.current.id
    if (state===-1 || state===2) {
      p.cueVideoById({videoId:this.current.song.video,startSeconds:this.elapsed()})
      this.firstPlay=true
    }
    $('soundBar').hidden=false
    $('sound').textContent='영상 안의 ▶를 눌러 주세요.'
    this.hint('YouTube가 자동 재생을 멈췄습니다. 영상의 재생 버튼을 눌러 주세요.')
  }
  watchStart() {
    clearTimeout(this.guard)
    // Unstarted and buffering are not autoplay decisions. Don't reset a
    // player that is still loading, including on a slow connection.
    const n=this.sequence
    this.guard=setTimeout(()=>{
      if (!this.active(n) || this.current?.kind!=='song') return
      const state=this.player?.getPlayerState?.()
      if (state===1 || state===2 || state===0) return
      const waiting=state===3 || !this.ready
      $('soundBar').hidden=false
      $('sound').textContent=waiting ? 'YouTube 연결을 기다리고 있어요.' : '아직 소리가 시작되지 않았어요.'
      this.hint(waiting ? '영상을 불러오고 있습니다. 오래 걸리면 지금 시점부터 다시 연결해 주세요.'
        : '소리 켜고 듣기를 누르거나 YouTube에서 지금 시점부터 열어 주세요. 다음 멘트는 자동으로 이어집니다.')
    },5000)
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
    this.pausedCue=this.blockedCue=null
    this.cancel()
    this.context?.suspend().catch(()=>{})
    $('listening').hidden=true
    $('tune').textContent='지금 듣기'
  }
  clear() {
    ++this.sequence
    clearTimeout(this.expiry)
    this.deadline=null
    clearInterval(this.progress)
    clearTimeout(this.guard)
    this.voice?.abort()
    this.voice=this.verify=this.pausedAt=this.confirmed=null
    this.parked=false
    this.awaitingClock=this.returning=this.firstPlay=false
    this.retryVoice=this.loadingVideo=false
    this.reconnectAt=null
    $('direct').hidden=true
    $('hear').hidden=false
    this.videoWait=null
    this.retryAt=null
    this.observer.disconnect()
    if (this.source) { this.source.stop(); this.source.disconnect() }
    this.player?.destroy?.()
    this.current=this.source=this.player=null
    this.ready=this.armed=this.visible=false
    $('video').replaceChildren()
    $('soundBar').hidden=true
    $('dock').classList.remove('floating')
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
  valid() {
    return this.running && !this.parked && !!this.current && seconds()<this.deadline
  }
  active(n) {
    return n===this.sequence && this.valid() && (this.current.kind==='voice' || !document.hidden)
  }
  limitVoice() {
    // Web Audio enforces this even if the background tab's JS timers are
    // throttled. A later stop() moves the prior deadline on the same source.
    if (this.source) this.source.stop(this.context.currentTime+Math.max(0,this.deadline-seconds()))
  }
  renew(deadline) {
    if (deadline===this.deadline) return
    this.deadline=deadline
    this.limitVoice()
    clearTimeout(this.expiry)
    const cue=this.sequence
    this.expiry=setTimeout(()=>{
      if (cue!==this.sequence || deadline!==this.deadline) return
      this.refresh()
      tell('방송 시각을 다시 확인하고 있습니다.')
    },Math.ceil((deadline-seconds())*1000))
  }
  refresh() {
    clearTimeout(this.timer)
    this.poll(++this.generation)
  }
  expire() {
    // Keep a proven frame, never the expired permission to play it. The
    // same sequence keeps its iframe callbacks, gated by valid().
    const p=this.player, cue=this.current
    if (seconds()>=this.end) { this.clear(); return }
    if (this.parked) return
    let state
    try { state=p?.getPlayerState() } catch { this.clear(); return }
    if (!p || this.confirmed!==p || cue.kind!=='song' || videoId(p)!==cue.song.video
        || this.pausedCue===cue.id || this.blockedCue===cue.id
        || !(state===1 || state===3 || (state===2 && this.returning))) {
      this.clear()
      return
    }
    this.deadline=this.verify=this.pausedAt=null
    this.parked=this.returning=this.awaitingClock=true
    this.armed=false
    clearTimeout(this.guard)
    clearTimeout(this.expiry)
    const stop=this.expiry=setTimeout(()=>{
      if (this.expiry===stop && this.parked) this.restart()
    },Math.ceil((this.end-seconds())*1000))
    try { p.pauseVideo() } catch { this.clear(); return }
    // Take the stopped player off screen as a unit. Its controls are left intact.
    this.observer.disconnect()
    this.visible=false
    $('video').hidden=$('hear').disabled=true
    $('dock').classList.remove('floating')
    $('art').hidden=false
    $('resume').hidden=$('soundBar').hidden=$('external').hidden=true
    tell('방송 시각을 다시 확인하고 있습니다.')
  }
  async readClock(latest) {
    const read=async()=>{
      const sent=seconds()
      try {
        return {sent,air:await this.access('/on-air')}
      } catch (error) {
        // A delayed timer may have missed expiry. Finish this poll on
        // that first callback so its finally block silences the player.
        if (!latest() || (this.current && !this.valid())) return null
        throw error
      }
    }
    const first=read()
    const left=this.deadline-seconds()
    if (!this.current || !this.quickClock || left<4) return first

    // One stalled GET can outlast the previous clock. Leave it a chance
    // to answer even if the whole link slowed down, and try one more GET
    // while the current clock is still valid. Each uses its own send time.
    let timer
    try {
      const delay=new Promise(resolve=>{ timer=setTimeout(resolve,Math.min(3000,left*500)) })
      const early=await Promise.race([first,delay])
      if (early!==undefined) return early
      if (!latest() || !this.valid()) return null
      return Promise.any([first,read()])
    } finally {
      clearTimeout(timer)
    }
  }
  async poll(gen) {
    if (gen!==this.generation || !this.running) return
    if (this.current && !this.valid()) this.expire()
    const request=++this.request
    const latest=()=>gen===this.generation && request===this.request && this.running
    let ms=1100
    try {
      const sample=await this.readClock(latest)
      if (!sample || !latest()) return
      const {sent,air}=sample
      // A suspended tab can deliver an old response before its expiry timer.
      if (this.current && !this.valid() && (!this.parked || seconds()>=this.end)) {
        this.expire()
        ms=120
        return
      }
      if (air.mode==='off') { this.stop(); return }
      if (!['song','voice'].includes(air.kind)) {
        if (this.current) this.clear()
        $('cue').textContent=air.kind==='unbooked' ? '진행자 섭외 중' : 'DJ 연결 중'
        tell('새 멘트가 도착하면 실시간으로 들려 드립니다.')
        ms=600
        return
      }

      // Only the studio can renew a cue. Use the request start as a
      // conservative bound on the time left when the reply arrives.
      const cue=this.current
      // A reply from before the lapse cannot restore a parked frame.
      if (this.parked && air.now<cue.valid_until) return
      if (air.kind==='song' && !air.song?.video) { this.clear(); return }
      const same=cue && air.id===cue.id && air.kind===cue.kind && (air.kind!=='song'
        || (air.mode===cue.mode && air.start===cue.start && air.host===cue.host
            && air.started===cue.started && air.until===cue.until && air.song.video===cue.song.video
            && (!this.parked || videoId(this.player)===air.song.video)))
      if (!same) this.clear()
      if (![air.now,air.started,air.until,air.valid_until].every(Number.isFinite)) {
        if (!same) tell('방송 시각을 다시 확인하고 있습니다.')
        return
      }
      if (this.parked && document.hidden) return
      const received=seconds()
      // A sample was produced no later than its arrival. The strongest
      // observed lower bound on station time survives a lost connection.
      // An old reply cannot move the clock back or extend the original song.
      const offset=Math.max(this.clockFloor ?? -Infinity,air.now-received)
      let deadline=Math.min(sent-air.now,-offset)+Math.min(air.valid_until,air.until)
      if (same && air.valid_until===this.current.valid_until) deadline=Math.min(deadline,this.deadline)
      if (deadline<=received) {
        if (same && !this.parked) this.clear()
        ms=120
        return
      }
      if (this.parked) {
        this.parked=false
        $('video').hidden=$('hear').disabled=$('external').hidden=false
        $('art').hidden=true
        this.visible=false
        this.pin()
        this.observer.observe(this.player.getIframe())
        tell('')
      }
      const reconnect=same && this.retryStoppedVideo(air,sent)
      if (reconnect) this.clear()
      this.quickClock=received-sent<=1
      this.clockFloor=offset
      this.end=Math.min(air.until-offset,received+(air.until-air.now)-(received-sent)/2)
      this.length=air.until-air.started
      this.renew(deadline)
      this.current=air
      if (!same || reconnect) {
        this.progress=setInterval(()=>this.meter(),250)
        this.meter()
        $('words').textContent=air.words
        const n=this.sequence
        if (air.kind==='song') {
          if (!document.hidden) this.music(n,air)
          else tell('화면으로 돌아오면 음악에 합류합니다.')
        } else this.speech(n,air)
      } else if (this.active(this.sequence)) {
        if (air.kind==='voice' && this.retryVoice) this.speech(this.sequence,air)
        if (air.kind==='song') {
          this.awaitingClock=false
          if (this.videoWait==='network' && seconds()>=this.retryAt && navigator.onLine!==false)
            this.videoWait=null
          if (!this.player && !this.loadingVideo && !this.videoWait) this.music(this.sequence,air)
          else this.offer()
          this.verify?.()
          for (const report of this.reports.values()) this.send(report)
        }
      }
    } catch {
      if (latest() && !this.current) tell('방송 시각을 다시 확인하고 있습니다.')
    } finally {
      // A stalled tab can deliver the network failure before the timer fires.
      if (latest() && this.current && !this.valid()) this.expire()
      if (latest()) this.timer=setTimeout(()=>this.poll(gen),ms)
    }
  }
  elapsed() { return Math.max(0,this.length-this.end+seconds()) }
  meter() {
    if (this.parked) return
    const value=Math.min(this.elapsed(),this.length)
    $('position').value=value/this.length
    $('elapsed').textContent=duration(value)+' / '+duration(this.length)
  }
  playAudio(n,request,decoded) {
    if (this.voice!==request || request.signal.aborted || !this.active(n)) return
    if (this.context.state!=='running') { this.hint('소리를 들으려면 재생을 눌러 주세요.'); return }
    const previous=this.source
    const at=this.context.currentTime
    const live=this.elapsed()
    // Switch between decodes of the same MP3 at the same audio sample.
    // If the audio clock itself was suspended, rejoin at the station time.
    const position=at-this.audioOrigin
    const offset=previous && position>=0 && position<previous.buffer.duration
      && Math.abs(position-live)<.25 ? position : live
    if (offset>=decoded.duration) return
    const source=this.context.createBufferSource()
    source.buffer=decoded
    source.connect(this.context.destination)
    source.start(at,offset)
    this.source=source
    this.audioOrigin=at-offset
    this.limitVoice()
    if (previous) { previous.stop(at); previous.disconnect() }
    $('resume').hidden=true
    tell('')
  }
  async original(n,request,stream,receive) {
    // Station masters are verified as 128 kbit/s CBR (air_link.py / intervals.py).
    // The first 192 KiB yield about twelve seconds. A slow link may need a
    // longer prefix before EOF.
    const reader=stream.getReader()
    const parts=[]
    let size=0, next=192*1024, decodedBytes=0
    let pending
    const read=()=>receive(()=>reader.read())
    const data=()=>{
      const buffer=new Uint8Array(size)
      let cursor=0
      for (const part of parts) { buffer.set(part,cursor); cursor+=part.byteLength }
      return buffer.buffer
    }
    try {
      while (this.active(n) && !request.signal.aborted) {
        const {done,value}=await (pending ?? read())
        pending=null
        if (done) return size && size===decodedBytes ? null : data()
        if (!this.active(n) || request.signal.aborted) break
        parts.push(value)
        size+=value.byteLength
        if (size<next || size>=Math.round(this.length*16000)) continue
        const offset=this.elapsed()
        if (size/16000<offset+4) continue
        // A whole burst can arrive while the current prefix still has room.
        // Decode what we already have before it runs out, even on a quiet link.
        const wait=this.source ? this.source.buffer.duration-offset-4 : 0
        if (wait>0) {
          let timer, stop
          try {
            const refresh=new Promise(resolve=>{
              stop=()=>resolve()
              timer=setTimeout(stop,Math.ceil(wait*1000))
              request.signal.addEventListener('abort',stop,{once:true})
            })
            // Reuse this same read on the next iteration whichever wins.
            pending=read()
            pending.catch(()=>{})
            if (await Promise.race([pending,refresh])) continue
          } finally {
            clearTimeout(timer)
            request.signal.removeEventListener('abort',stop)
          }
          if (!this.active(n) || request.signal.aborted) break
        }
        let decoded
        try {
          decoded=await this.context.decodeAudioData(data())
        } catch {
          // Some decoders need the end of the file. Finish the same GET.
          next=Infinity
          continue
        }
        this.playAudio(n,request,decoded)
        decodedBytes=size
        // On a connection only slightly faster than the music, waiting
        // for twice as many bytes can exhaust the playable part.
        next=size+2*16000
      }
      // A pending read can time out after the refresh timer wins, while
      // the decoder is still busy. Route that failure through speech's retry.
      request.signal.throwIfAborted()
      request.abort()
      return null
    } finally {
      reader.releaseLock()
    }
  }
  async speech(n,air) {
    $('cue').textContent=air.interval ? (air.interval==='music' ? '방송국 자작곡 · '+air.title : '방송국 안내')
      : (air.panel ? '초대 패널  ' : 'DJ  ')+air.host+' · 지금 이야기'
    this.retryVoice=false
    const request=this.voice=new AbortController()
    // Limit each wait for network data. A valid decode can finish later.
    const receive=async operation=>{
      const timeout=setTimeout(()=>request.abort(),7500)
      try { return await operation() }
      finally { clearTimeout(timeout) }
    }
    try {
      const body=await receive(async()=>{
        const response=await fetch('/voice/'+encodeURIComponent(air.id)+'.mp3', {cache:'no-store',signal:request.signal})
        if (!response.ok || !this.active(n)) throw new Error('No live voice')
        return air.interval==='music' && response.body?.getReader ? response.body : response.arrayBuffer()
      })
      const data=body.getReader ? await this.original(n,request,body,receive) : body
      if (!data || !this.active(n)) return
      const decoded=await this.context.decodeAudioData(data)
      this.playAudio(n,request,decoded)
    } catch {
      if (!this.active(n)) return
      // The next successful station poll must still name this exact cue.
      this.retryVoice=true
      tell(air.interval==='music' ? '전환곡에 다시 연결하고 있습니다.' : 'DJ 목소리에 다시 연결하고 있습니다.')
    } finally {
      if (this.voice===request) this.voice=null
    }
  }
  report(n,outcome) {
    if (!this.active(n) || this.reports.has(outcome)) return
    const report={data:{id:this.current.id,outcome,receipt:receipt()},pending:true}
    this.reports.set(outcome,report)
    this.send(report)
  }
  async send(report) {
    if (!report.pending) return
    report.pending=false
    try {
      await this.access('/played',report.data)
    } catch (error) {
      // A lost response may already have committed. Reuse its receipt.
      const code=Number(error.message)
      report.pending=!(code>=400 && code<500 && code!==408 && code!==429)
      return
    }
    this.history()
  }
  confirm(n,target,pausedAt=null) {
    if (!this.active(n) || !this.visible || this.player!==target) return
    const video=videoId(target)
    const position=playbackTime(target)
    if (!video || !Number.isFinite(position)) {
      tell('공식 플레이어에서 재생 정보를 확인하고 있습니다.')
      return
    }
    if (video!==this.current.song.video) {
      this.verify=null
      this.hint('방송곡을 들으려면 지금 시점부터 재생해 주세요.')
      return
    }
    if (target.isMuted?.() || target.getVolume?.()===0) {
      $('soundBar').hidden=false
      $('sound').textContent='YouTube가 음소거 상태입니다.'
      return
    }
    $('soundBar').hidden=true
    const now=this.elapsed()
    // Match the one-second resolution of the on-air counter. Buffering or
    // an unrelated video must never trigger an automatic seek.
    if (Math.abs(position-now)>=1) {
      if (Number.isFinite(pausedAt) && Math.abs(position-pausedAt)<1) {
        $('resume').hidden=true
        tell('현재 방송 시점에 맞추고 있습니다.')
        try { target.seekTo(now,true) } catch { this.hint('현재 시점부터 다시 재생해 주세요.') }
      } else this.hint('방송 시점이 다릅니다. 지금 시점부터 재생해 주세요.')
      return
    }
    this.verify=null
    $('resume').hidden=true
    tell('')
    this.confirmed=target
    this.report(n,'started')
  }
  offer() {
    if (this.awaitingClock || !this.ready || !this.visible || !this.active(this.sequence)) return
    if (this.current.kind!=='song' || this.current.id===this.pausedCue || this.current.id===this.blockedCue) return
    if (this.returning) {
      this.returning=false
      if (videoId(this.player)===this.current.song.video) {
        this.player.seekTo(this.elapsed(),true)
        this.player.playVideo()
        this.watchStart()
      } else this.hint('현재 방송으로 돌아가려면 재생을 눌러 주세요.')
      return
    }
    if (!this.armed) return
    this.armed=false
    this.verify=this.pausedAt=null
    $('resume').hidden=true
    tell('')
    if (navigator.getAutoplayPolicy?.('mediaelement')==='disallowed') this.readyToPlay()
    else {
      this.player.playVideo()
      this.watchStart()
    }
  }
  unavailable() {
    $('soundBar').hidden=false
    $('hear').hidden=true
    $('direct').hidden=false
    $('sound').textContent='이 창에서 재생하지 못했습니다.'
    this.hint('YouTube에서 지금 시점부터 열 수 있습니다. 다음 DJ 멘트는 자동으로 이어집니다.')
  }
  retryStoppedVideo(air,sent) {
    // A reply to an older poll may arrive after the error or even after a cut.
    if (this.reconnectAt==null || sent<this.reconnectAt || air.kind!=='song'
        || !this.visible || document.hidden || navigator.onLine===false) return false
    const state=this.player?.getPlayerState?.()
    if (state===1 || state===3) return false
    this.reconnectAt=null
    if (this.pausedCue===air.id || this.blockedCue===air.id) return false
    if (state!==-1 || videoId(this.player)!==air.song.video) {
      $('sound').textContent='지금 시점부터 재생할 수 있습니다.'
      this.hint('재생을 누르거나 YouTube에서 열어 주세요. 다음 멘트는 자동으로 이어집니다.')
      return false
    }
    if (this.reconnectedCue===air.id) {
      this.unavailable()
      this.report(this.sequence,'unavailable')
      return false
    }
    this.reconnectedCue=air.id
    return true
  }
  async music(n,air) {
    const song=air.song
    this.loadingVideo=true
    this.firstPlay=true
    if (this.reportId!==air.id) {
      this.reportId=air.id
      this.reports.clear()
    }
    this.history()
    $('cue').textContent=song.artist+' · '+song.title
    $('external').href=$('direct').href=song.url
    $('external').hidden=false
    const box=$('video')
    $('art').hidden=true
    box.hidden=false
    if (box.clientWidth<200) {
      this.loadingVideo=false
      this.videoWait='width'
      box.hidden=true
      $('art').hidden=false
      this.hint('화면을 넓히거나 YouTube 링크로 들어 주세요.')
      return
    }
    const holder=document.createElement('div')
    holder.id='youtube'
    box.replaceChildren(holder)
    $('soundBar').hidden=false
    $('sound').textContent='YouTube 연결 중'
    $('hear').disabled=true
    this.pin()
    this.armed=this.pausedCue!==air.id && this.blockedCue!==air.id
    if (this.armed) this.watchStart()
    try {
      const YT=await youtube()
      if (n!==this.sequence) return
      this.loadingVideo=false
      if (!this.active(n)) return
      this.player=new YT.Player('youtube',{
        width:'100%',height:'100%',
        videoId:song.video,
        playerVars:{origin:location.origin,playsinline:1,controls:1,start:Math.floor(this.elapsed())},
        events:{
          onReady: e=>{
            if (n!==this.sequence || !this.valid()) return
            this.ready=true
            $('hear').disabled=false
            $('sound').textContent='소리가 안 들리세요?'
            if (this.pausedCue===air.id) this.hint('재생을 멈췄습니다. 방송은 계속 진행됩니다.')
            else if (this.blockedCue===air.id) this.hint('지금 시점부터 재생하려면 재생을 눌러 주세요.')
            const frame=e.target.getIframe()
            frame.title=song.artist+' · '+song.title+' · YouTube'
            this.observer.observe(frame)
            if (document.hidden) this.hideSong()
            this.pin()
          },
          onAutoplayBlocked:()=>{
            // The browser can notify us after the tab has gone into the background.
            if (n!==this.sequence || this.current?.id!==air.id) return
            this.blockedCue=air.id
            if (this.parked) { this.clear(); return }
            this.armed=this.returning=false
            this.reconnectAt=null
            clearTimeout(this.guard)
            $('direct').hidden=true
            $('hear').hidden=false
            if (this.active(n)) this.readyToPlay()
            else {
              $('soundBar').hidden=false
              $('sound').textContent='재생을 눌러 주세요.'
              this.hint('화면으로 돌아오면 지금 시점부터 재생할 수 있습니다.')
            }
          },
          onStateChange:e=>{
            if (n!==this.sequence) return
            // A listener pause is meaningful even if an expiry timer is late.
            // Ignore pauses requested by the receiver itself.
            if (e.data===YT.PlayerState.PAUSED && this.visible && !document.hidden
                && !this.parked && !this.awaitingClock && !this.returning) this.pausedCue=air.id
            if (e.data===YT.PlayerState.PLAYING && !this.active(n)) {
              if (document.hidden && this.valid()) this.hideSong(e.target)
              else e.target.pauseVideo()
              return
            }
            if (!this.active(n)) return
            this.verify=null
            if (e.data===YT.PlayerState.PLAYING) {
              if (!this.visible) { e.target.pauseVideo(); return }
              this.pausedCue=this.reconnectAt=this.blockedCue=null
              $('direct').hidden=true
              $('hear').hidden=false
              this.armed=this.returning=false
              clearTimeout(this.guard)
              const pausedAt=this.firstPlay ? playbackTime(e.target) : this.pausedAt
              this.firstPlay=false
              this.pausedAt=null
              this.verify=()=>this.confirm(n,e.target)
              this.confirm(n,e.target,pausedAt)
            } else if (e.data===YT.PlayerState.PAUSED) {
              this.reconnectAt=null
              clearTimeout(this.guard)
              $('sound').textContent='재생이 멈췄습니다.'
              $('direct').hidden=true
              $('hear').hidden=false
              this.pausedAt=videoId(e.target)===song.video ? playbackTime(e.target) : null
              this.hint('재생을 멈췄습니다. 방송은 계속 진행됩니다.')
            } else if (e.data===YT.PlayerState.ENDED) {
              this.confirmed=null
              this.pausedAt=null
              tell('다음 DJ 멘트에 연결합니다.')
            }
          },
          onError:e=>{
            if (n!==this.sequence || !this.valid() || this.player!==e.target || this.pausedCue===air.id) return
            const sameVideo=videoId(e.target)===song.video
            // The provider can forbid playback while the tab is hidden.
            const denied=sameVideo && [100,101,150,153].includes(e.data)
            if ((document.hidden && !denied) || (e.data===5 && this.blockedCue===air.id)) return
            if (denied) this.blockedCue=air.id
            this.confirmed=null
            clearTimeout(this.guard)
            this.armed=this.returning=false
            this.verify=this.pausedAt=null
            // The error may precede the change from PLAYING or BUFFERING
            // to UNSTARTED. Leave a playing frame alone until a fresh poll.
            const state=e.target.getPlayerState()
            if (sameVideo && e.data===5 && [-1,1,3].includes(state)) {
              this.reconnectAt??=seconds()+2
              if (state===-1 && this.reconnectedCue!==air.id) {
                $('soundBar').hidden=false
                $('sound').textContent='현재 방송에 다시 연결하고 있습니다.'
                tell('재생 오류가 있어 한 번 더 연결합니다. 다음 멘트는 자동으로 이어집니다.')
              }
              return
            }
            this.reconnectAt=null
            this.unavailable()
            if (sameVideo && !document.hidden) this.report(n,'unavailable')
          }
        }
      })
    } catch {
      if (this.sequence!==n) return
      this.loadingVideo=false
      clearTimeout(this.guard)
      // Retry once on a renewed live clock, then wait for connectivity or a listener action.
      this.videoWait='network'
      this.retryAt=this.retryAt===null ? seconds()+5 : Infinity
      if (this.active(n)) {
        $('sound').textContent='YouTube에 연결하지 못했습니다.'
        this.hint('연결을 확인하고 지금 시점부터 재생해 주세요.')
      }
    }
  }
}
