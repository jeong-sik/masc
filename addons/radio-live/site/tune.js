import { Receiver } from './player.js'

const $ = id => document.getElementById(id)
const message = (id, value) => { $(id).textContent = value }
function node(tag, text) {
  const el = document.createElement(tag)
  if (text != null) el.textContent = text
  return el
}
function key() {
  const bytes = crypto.getRandomValues(new Uint8Array(32))
  return Array.from(bytes, v => v.toString(16).padStart(2, '0')).join('')
}
async function access(path, data = null) {
  const params = { cache: 'no-store', signal: AbortSignal.timeout(9000) }
  if (data) Object.assign(params, { method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(data) })
  const response = await fetch(path, params)
  if (!response.ok) throw new Error(String(response.status))
  return response.json()
}
const fmt = options => new Intl.DateTimeFormat('en-GB', { timeZone: 'Asia/Seoul', hourCycle: 'h23', ...options })
const hm = fmt({hour:'2-digit', minute:'2-digit'})
const full = fmt({hour:'2-digit', minute:'2-digit', second:'2-digit'})
const date = fmt({day:'2-digit', month:'2-digit'})
const time = s => hm.format(s*1000)
const range = show => time(show.start) + ' – ' + time(show.end)
const clockNow = () => performance.now() / 1000 + offset
let offset = (Date.now()-performance.now())/1000
let lastSong, nextHistory, historyVersion=0, current, seenGrid='', picked=false, refresh
for (let i=0; i<120; i++) {
  const tick = node('i')
  tick.style.setProperty('--tick', (3*i)+'deg')
  $('scale').append(tick)
}
function dial() {
  const stamp = clockNow()
  message('clock', full.format(stamp*1000))
  $('needle').style.setProperty('--turn', ((stamp+9*3600)%86400/240)+'deg')
}
dial()
setInterval(dial, 1000)

function programme(show) {
  const item = node('details'), row = node('summary'), more = node('div')
  row.append(node('time',range(show)), node('b',show.title), node('span',show.sound), node('span',show.host || '섭외 중'))
  more.className = 'details'
  more.append(node('p', show.audience + '을 위한 ' + show.concept), node('p',show.topic),
    node('p',show.aim),node('p',show.lens))
  const pick = node('a','이 프로그램에 곡 신청하기 ↗')
  pick.href = '#requests'
  pick.addEventListener('click', () => { $('programme').value=String(show.start); picked=true; reenable() })
  more.append(pick)
  item.append(row,more)
  return item
}
$('programme').addEventListener('change', () => { picked=true; reenable() })
function timetable(shows) {
  const version = JSON.stringify(shows)
  if (seenGrid === version) return
  seenGrid = version
  const previous = Number($('programme').selectedOptions[0]?.dataset.index)
  const choices = shows.map(show => {
    const option = node('option',range(show) + '  ' + show.title)
    option.dataset.index = show.index
    option.value = String(show.start)
    return option
  })
  $('programme').replaceChildren(...choices)
  if (picked && Number.isFinite(previous)) $('programme').value = String(shows.find(s=>s.index===previous).start)
  $('shows').replaceChildren(...shows.map(programme))
  if ($('matches').childElementCount) reenable()
}

let searchVersion=0
function reenable() {
  for (const button of $('matches').querySelectorAll('button')) button.refresh?.()
  message('result','')
}
const requests=new Map()
function option(song) {
  const row=node('li'), label=node('div',song.title), choose=node('button','신청')
  label.append(node('span',song.artist+' · '+song.channel))
  const ref=song.video || song.ref
  if (song.store) {
    const provider=song.provider || (song.store.startsWith('https://www.youtube.com/') ? 'YouTube' : 'Apple Music')
    const link=node('a',provider+'에서 열기 ↗')
    link.href=song.store
    link.rel='noopener noreferrer'
    link.target='_blank'
    label.append(link)
  }
  if (!requests.has(ref)) requests.set(ref,{issued:new Map(),saved:new Set(),pending:new Set()})
  const {issued,saved,pending}=requests.get(ref)
  choose.refresh=()=>{
    const start=Number($('programme').value)
    choose.disabled=saved.has(start) || pending.has(start)
    choose.textContent=saved.has(start) ? '접수됨' : pending.has(start) ? '접수 중' : song.video ? '신청' : '확인 요청'
  }
  choose.type='button'
  choose.refresh()
  choose.addEventListener('click',async()=>{
    const start = Number($('programme').value)
    const show = current?.shows.find(s=>s.start===start)
    if (!show) return
    if (!issued.has(start)) issued.set(start,key())
    const ticket=issued.get(start)
    pending.add(start)
    choose.refresh()
    try {
      const selection=song.video ? {video:song.video} : {ref:song.ref}
      const result=await access('/request',{ id:ticket, start, ...selection })
      const state=result.status==='verification_pending' ? ' 공식 영상 확인 요청을 보냈습니다.' : ' 신청을 받았어요.'
      message('result',show.title+'에 '+song.artist+' 〈'+song.title+'〉'+state)
      saved.add(start)
    } catch {
      message('result','신청을 확인하지 못했습니다. 프로그램 시간을 보고 다시 시도해 주세요.')
    } finally {
      pending.delete(start)
      for (const button of $('matches').querySelectorAll('button')) button.refresh?.()
    }
  })
  row.append(label,choose)
  return row
}
$('search').addEventListener('submit',async e=>{
  e.preventDefault()
  const word = $('query').value.trim(), version=++searchVersion
  if (!word || !current) return
  message('result','검색 중입니다.')
  $('matches').replaceChildren()
  try {
    const { songs }=await access('/songs?q='+encodeURIComponent(word))
    if (version!==searchVersion) return
    $('matches').replaceChildren(...songs.map(option))
    message('result',songs.length ? '듣고 싶은 곡을 선택해 주세요.' : '방송국 목록에 없어요. 위의 ‘더 찾기’로 확인 요청을 남길 수 있어요.')
  } catch {
    if (version===searchVersion) message('result','검색을 마치지 못했습니다. 잠시 후 다시 시도해 주세요.')
  }
})

function discoveryLabel() {
  const word=$('query').value.trim()
  const link=/^https:\/\/(?:youtu\.be\/|(?:(?:music|www|m)\.)?youtube\.com\/watch\?)/i.test(word)
  const address=/(?:\b[a-z][a-z0-9+.-]*:\S|\/\/|(?:[\p{L}\p{N}_-]+\.)+[\p{L}\p{N}_-]{2,}(?:[/?#:\s]|$))/iu.test(word)
  const raw=/^[a-zA-Z0-9_-]{11}$/.test(word)
  message('discover',link ? 'YouTube에서 더 찾기 ↗' : address ? '링크 확인' : 'Apple Music에서 더 찾기 ↗')
  message('scope',link ? '유효한 영상 번호가 방송국에 없을 때만 YouTube에 보냅니다.'
    : address ? 'YouTube 영상 링크만 지원합니다. 다른 주소는 외부로 보내지 않습니다.'
    : raw ? '등록된 영상 번호는 방송국에서 찾고, 그 외 검색어는 Apple에 보냅니다.'
    : '누르면 검색어를 Apple에 보냅니다.')
}
discoveryLabel()
$('query').addEventListener('input',()=>{
  ++searchVersion
  $('matches').replaceChildren()
  message('result','')
  discoveryLabel()
})
$('discover').addEventListener('click',async()=>{
  const word=$('query').value.trim()
  if (!word || !current) { $('query').focus(); return }
  const version=++searchVersion
  message('result','외부 목록을 찾고 있습니다.')
  $('discover').disabled=true
  try {
    const {songs}=await access('/discover',{query:word})
    if (version!==searchVersion) return
    $('matches').replaceChildren(...songs.map(option))
    message('result',songs.length ? '‘확인 요청’은 방송 가능한 영상을 찾은 뒤 선곡에 반영됩니다.' : '다른 곡명이나 가수 이름으로 찾아보세요.')
  } catch (e) {
    if (version!==searchVersion) return
    message('result',e.message==='429' ? '외부 검색이 붐빕니다. 잠시 뒤에 다시 시도해 주세요.'
       : e.message==='400' ? '곡명, 가수 이름이나 YouTube 영상 주소만 입력해 주세요.'
       : '외부 검색에 연결되지 않았어요. 방송국 목록은 검색할 수 있습니다.')
  } finally { $('discover').disabled=false }
})

let originals=false
function changeList(next) {
  if (next===originals) return
  originals=next
  $('records').setAttribute('aria-pressed',String(!next))
  $('originals').setAttribute('aria-pressed',String(next))
  $('tracks').replaceChildren()
  $('more').hidden=true
  message('historyNotice','목록을 불러오고 있습니다.')
  historyPage()
}
$('records').addEventListener('click',()=>changeList(false))
$('originals').addEventListener('click',()=>changeList(true))

function track(item) {
  const row = node('li')
  const stamp = date.format(item.placed*1000).split('/').reverse().join('.')+'\n'+time(item.placed)
  if (originals) {
    const info=node('div',item.title)
    info.append(node('span','주파수 24 · 방송국 연주곡'))
    row.append(node('time',stamp),info)
    return row
  }
  const link = node('a',item.title+' ↗')
  link.target='_blank'
  link.rel='noopener noreferrer'
  link.href='https://www.youtube.com/watch?v='+encodeURIComponent(item.video)
  const state={observed:'재생 응답 있음',cued:'방송 선곡',reported_error:'재생 제한 신고'}[item.playback]
  const info=node('div')
  info.append(link,node('span',item.artist+' · '+state))
  row.append(node('time',stamp),info)
  return row
}
async function historyPage(more=false) {
  const version=++historyVersion
  $('more').disabled=true
  try {
    const params=new URLSearchParams()
    if (originals) params.set('kind','intervals')
    if (more) params.set('before',nextHistory)
    const page=await access('/playlist'+(params.size ? '?'+params : ''))
    if (version!==historyVersion) return
    if (!more) $('tracks').replaceChildren()
    $('tracks').append(...page.tracks.map(track))
    nextHistory=page.before
    $('more').hidden=!nextHistory
    const filled=$('tracks').childElementCount>0
    if (originals) {
      message('historyNotice',filled ? '시작 전에 안내한 방송국 자작곡입니다. DJ가 돌아오면 곡이 끝나기 전에도 방송을 이어갑니다.'
        : '안내 후 실제로 시작한 자작곡이 여기에 기록됩니다.')
    } else {
      message('historyNotice',filled ? '곡 소개가 끝나고 방송에 나간 순서입니다. 최근 곡이 위에 있어요.'
        : '새 생방송의 첫 선곡이 여기에 기록됩니다.')
    }
  } catch {
    if (version===historyVersion) message('historyNotice','선곡표를 불러오지 못했습니다.')
  } finally {
    if (version===historyVersion) $('more').disabled=false
  }
}
$('more').addEventListener('click',()=>historyPage(true))
document.querySelectorAll('[data-vote]').forEach(button=>button.addEventListener('click',async()=>{
  if (!current) return
  try {
    await access('/signal',{id:key(),start:current.shows[0].start,vote:button.dataset.vote})
    message('feedback','DJ에게 전할게요.')
  } catch { message('feedback','전달을 확인하지 못했어요.') }
}))

const receiver=new Receiver(access,()=>{ if (!originals) historyPage() })
$('tune').addEventListener('click',()=>receiver.toggle())
const compact=new URLSearchParams(location.search).get('player')==='1'
const pip=window.documentPictureInPicture
let mini=null
if (compact) document.body.classList.add('compact')
if (pip) message('pop','항상 위 미니 플레이어 ↗')
$('pop').addEventListener('click',async()=>{
  if (mini && !mini.closed) { mini.focus(); return }
  if (!pip) {
    const popup=window.open('/?player=1','radio24Player','popup,width=490,height=780,resizable=yes')
    if (popup) {
      receiver.stop()
      mini=popup
      $('tune').hidden=true
      popup.focus()
      const closed=setInterval(()=>{
        if (!popup.closed) return
        clearInterval(closed)
        if (popup===mini) { mini=null; $('tune').hidden=current?.mode==='off' }
      },500)
    }
    else message('notice','작은 창을 열려면 이 사이트에 팝업을 허용해 주세요.')
    return
  }
  try {
    const panel=await pip.requestWindow({width:490,height:640})
    const doc=panel.document
    doc.title='주파수 24 • 미니 라디오'
    doc.documentElement.lang='ko'
    doc.body.style.cssText='background:#181c20;margin:0;width:100vw;height:100vh'
    const frame=doc.createElement('iframe')
    frame.title='주파수 24 · 생방송'
    frame.allow='autoplay; encrypted-media; fullscreen; picture-in-picture'
    frame.dataset.radioPlayer='listen'
    frame.src=new URL('/?player=1',location.href).href
    frame.style.cssText='display:block;border:0;width:100%;height:100%'
    panel.addEventListener('pagehide',()=>{
      mini=null
      $('tune').hidden=current?.mode==='off'
      message('pop','항상 위 미니 플레이어 ↗')
    },{once:true})
    receiver.stop()
    mini=panel
    $('tune').hidden=true
    message('pop','미니 창에서 지금 듣기를 눌러 주세요 ↗')
    doc.body.append(frame)
  } catch {
    message('notice','브라우저에서 미니 창을 열지 못했습니다. 이 창을 화면에 띄워 두면 청취할 수 있어요.')
  }
})
function show(data, air) {
  current=data
  const first=data.shows[0], off=data.mode==='off', rehearsal=data.mode==='rehearsal'
  const broadcasting = ['voice','song'].includes(air.kind)
  offset=data.now-performance.now()/1000
  message('motto',data.motto)
  message('slot',range(first)+' KST')
  message('title',first.title)
  message('credit',first.host ? 'DJ  '+first.host + ' · ' + (off ? '진행 수락' : air.panel ? '초대 패널 '+air.host : '진행 중') : '진행자 섭외 중')
  message('topic',first.topic)
  message('aim',first.aim)
  message('genre',first.sound)
  message('concept',first.concept)
  message('lamp',off ? '방송 중지' : rehearsal ? '비공개 리허설' : air.interval ? '방송 사이' : broadcasting ? '생방송' : 'DJ 연결 중')
  $('lamp').classList.toggle('active',!off && broadcasting)
  message('notice',off ? '지금은 방송을 쉬고 있습니다. 편성표와 신청곡 접수는 열려 있어요.'
    : '다른 작업을 할 때는 미니 창에서 ‘지금 듣기’를 눌러 주세요. 탭을 숨기면 YouTube 음악이 멈추고 돌아오면 방송 시점에 맞춰요.')
  $('tune').hidden=off || !!mini
  $('pop').hidden=off || compact
  $('reactions').hidden=off
  if (off) receiver.stop()
  timetable(data.shows)
  dial()
}
async function update() {
  clearTimeout(refresh)
  let period=15000
  try {
    const data=await access('/station')
    const air=data.mode==='off' ? {kind:'off'} : await access('/on-air')
    if (data.mode!=='off' && air.start!==data.shows[0].start) { period=500; return }
    if (data.mode!=='off' && !['voice','song'].includes(air.kind)) period=3000
    const song=air.kind==='song' ? air.id : null
    const changed=originals ? current?.last_interlude!==data.last_interlude : song!==lastSong
    if (current?.mode!==data.mode || changed) historyPage()
    lastSong=song
    show(data,air)
  } catch {
    message('lamp','연결 확인 중')
    $('lamp').classList.remove('active')
    message('notice','방송국과 다시 연결하고 있습니다.')
    period=4000
  } finally {
    const end=current?.shows[0].end
    if (end && end>clockNow()) period=Math.min(period,(end-clockNow())*1000+150)
    refresh=setTimeout(update,period)
  }
}
update()
