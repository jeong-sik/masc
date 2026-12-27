/** An offline reader for the measured screens in this artifact only. */
import assert from 'node:assert/strict'
import { writeFile, access } from 'node:fs/promises'
import { pathToFileURL } from 'node:url'
import { join } from 'node:path'

export async function saveGallery(browser, out, m, entries) {
 const run=process.env.GITHUB_RUN_ID
 const by=k=>m.results.find(x=>x.label===k)
 const data=entries.map(({id,name})=>{
 const frame=id+'-1040-140',lg=by(id+'-1600-59'),sm=by(frame),k=by(id+'-keyboard'),a=by(frame+'-interaction'),v=by(id+'-viewer'),o=by(id+'-outside')
 return {id,name,wide:`${lg.visible} / ${lg.all}`,small:`${sm.visible} / ${sm.all}`,overflow:Math.max(lg.overflow,sm.overflow),card:`${k.bounds.width} × ${Math.round(k.bounds.height)} px`,actual:k.actual,viewer:v.opened.id,scroll:a?.scrolled,who:a?.reveal.id,release:o?.release.y,writes:o?.moves.length}
 })
 if(data.length!==m.results.filter(x=>x.label?.endsWith('-viewer')).length||!data.length)throw Error('Mismatch')
 const mood = data.filter(t=>t.id==='quiet'||t.id==='dusk')
 const order=[...mood,...data.filter(d=>!mood.includes(d))]
 const zero = m.results.filter(r=>r.label?.endsWith('-quiet'))
 const direct = m.results.filter(r=>r.label?.endsWith('-direct'))
 if(mood.length!==2||zero.length!==4||direct.length!==2||zero.some(x=>x.ticks!==0||x.requests.some(Boolean)||x.outside.length||x.overlaps.length)||direct.some(d=>d.gpu.length||d.overflow||d.saved!=='dusk'))throw Error('Ambient measurements incomplete')
 const observations = id => m.results.filter(r => r.label === 'chromium-'+id+'-roster')
 const readings = observations('quiet').map((r,i) => {
   const other = observations('dusk')[i]
   assert.equal(r.expected,other.expected)
   assert.ok(r.same && other.same)
   return { number:i, count:r.expected, active:r.active, missing:r.missing, quiet:r.changed, dusk:other.changed }
 })
 const url='https://github.com/jeong-sik/masc/actions/runs/'+run
 const report=`<!doctype html>
<html lang="ko"><head><meta charset="UTF-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>흐름 그림 ${data.length}종 · 브라우저 실측</title>
<style>
:root{color-scheme:dark;font:15px/1.65 -apple-system,BlinkMacSystemFont,'Apple SD Gothic Neo',system-ui,sans-serif;background:#111723;color:#ebeef3;--dim:#b8c0cd;--warm:#ffd3a8}*{box-sizing:border-box}body{max-width:1580px;margin:auto;padding:34px clamp(16px,3vw,50px) 60px}h1,h2,p{margin:0 0 10px;word-break:keep-all}h1{font-size:clamp(24px,2.8vw,44px);letter-spacing:-1.3px;line-height:1.3}h2{font-size:22px}small,.sub,figcaption{color:var(--dim)}small{font-size:13px}a{color:var(--warm);text-underline-offset:4px}button{font:inherit;color:inherit;cursor:pointer;border:1px solid #394351;border-radius:7px;background:#1c222b;padding:6px 12px;text-align:left}button:hover{border-color:var(--warm)}button:focus-visible,a:focus-visible{outline:3px solid #f3cc88;outline-offset:3px}button[aria-pressed=true]{background:#f3cc88;border-color:#f3cc88;color:#1b1714}nav,.actions{display:flex;gap:9px;flex-wrap:wrap;margin:20px 0}nav{padding-top:18px;border-top:1px solid #333942}.actions{margin:0 0 14px}.grid{display:grid;grid-template-columns:minmax(0,1fr) minmax(240px,20%);gap:20px}figure{margin:0;min-width:0}img{display:block;max-width:100%;border-radius:6px}#large{width:100%;background:#090b0e}figcaption{padding-top:9px}section{margin-top:34px}aside{padding:16px;background:#1b2029;border-radius:7px}dl{margin:10px 0 16px}dt{color:var(--dim);margin-top:8px;font-size:13px}dd{margin:0;font-size:17px;overflow-wrap:anywhere}em{color:var(--warm);font-style:normal}.scroll{overflow:auto}table{border-collapse:collapse;width:100%;white-space:nowrap;font-variant-numeric:tabular-nums}td,th{padding:10px;text-align:right;border-bottom:1px solid #353c47}td:first-child,th:first-child{text-align:left;color:var(--warm)}th{color:var(--dim);font-size:13px;font-weight:500}details{border-top:1px solid #343d4c;padding:13px 0}summary{cursor:pointer;font-weight:650}details[open] summary{margin-bottom:12px}.two{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:14px}footer{margin-top:48px;font-size:14px;color:var(--dim)}@media(max-width:800px){.grid,.two{grid-template-columns:1fr}button{padding:6px 10px}dl{display:grid;grid-template-columns:auto 1fr;gap:10px}dt{margin:0}dd{text-align:right}nav{gap:5px}}
#observed{scroll-margin:1.5rem}.pair{display:grid;grid-template-columns:1fr 1fr;gap:16px}.pair img{display:block;width:100%;height:auto;border-radius:12px}.pair figure{min-width:0;margin:0}#turnFacts{overflow-wrap:anywhere;min-height:3em}@media(max-width:800px){.pair{grid-template-columns:1fr}}
</style></head><body>
<small>대시보드 · 원격 브라우저 실측 · ${m.commit.slice(0,12)}</small>
<h1>흐름을 보는 ${data.length}가지 그림</h1>
<p class="sub">기본 보기는 목록입니다. 그림 이름 옆 화살표로 원하는 그림을 바로 고를 수 있습니다. 이름을 누르면 마지막으로 본 그림이 열립니다. 전에 본 그림이 없으면 이름 단추로 유리가 열립니다. 좁은 창에서는 저장한 선택을 유지한 채 목록으로 돌아갑니다.</p>
<p><a href="#observed">같은 화면의 실행 인원 변화 6단계 보기</a></p>
<nav aria-label="그림">${order.map(t=>`<button data-id="${t.id}">${t.name}</button>`).join('')}</nav>
<div class="actions" role="group" aria-label="화면 크기와 조작"><button data-view="1600-59">1600 × 900</button><button data-view="1040-140">1040 × 504</button><button data-view="1040-140-end">아래로 스크롤</button><button data-view="1304-4">Keeper 4명</button><button data-view="1304-0">비어 있는 장면</button><button data-view="keeper-card">키보드로 연 카드</button><button data-view="chromium-focus">포커스 · Chromium</button><button data-view="webkit-focus">포커스 · WebKit</button></div>
<div class="grid"><figure><a id="source" href=""><img id="large" alt=""></a><figcaption id="caption" aria-live="polite"></figcaption></figure><aside><h2 id="current"></h2><dl id="stats"></dl><p id="extra" class="sub"></p></aside></div>
<section><h2>여백과 잔광</h2><p class="sub">채워진 점은 실행 중인 Keeper, 빈 원은 진행 중인 턴이 없는 Keeper입니다. 모델이 쉬고 있으면 두 줄, 멈췄으면 네모, 상태를 읽지 못했으면 물음표가 보입니다. 이름을 가리키거나 키보드로 선택하면 상태를 글자로 읽을 수 있습니다.</p><p class="sub">Chromium과 WebKit에서 두 보기를 직접 선택하는 동안 WebGL 호출은 0건이었습니다. 1304 × 730에서 움직임 줄이기를 끄고 Keeper 하나를 가리켰을 때 두 보기 모두 스스로 요청한 후속 프레임, 글자 겹침, 화면 밖 글자가 각각 0건이었습니다. 두 브라우저에서 시간을 1초 진행해도 화면이 그대로일 때는 다시 그리지 않았습니다.</p></section><section><h2>한 화면에 보이는 대상</h2><p class="sub">Keeper, 흐름, 질문의 선택 영역이 모두 들어오는 경우만 세었습니다. 1600px에서는 59명·흐름 17개·질문 2개, 1040px에서는 140명·흐름 45개·질문 2개를 배치했습니다. 아래로 더 이어지는 그림은 끝에 있는 Keeper까지 내려가 직접 열었습니다.</p>
<div class="scroll"><table><thead><tr><th>그림</th><th>1600 × 900</th><th>1040 × 504</th><th>끝 항목까지 이동</th><th>가로 넘침</th><th>키보드로 연 카드</th></tr></thead>
<tbody>${data.map(d=>`<tr><td>${d.name}</td><td>${d.wide}</td><td>${d.small}</td><td>${d.scroll===undefined?'한 화면':d.scroll+' px'}</td><td>${d.overflow} px</td><td>${d.card}</td></tr>`).join('')}</tbody></table></div></section>
<section id="observed"><h2>같은 이름, 다른 턴</h2>
<p class="sub">같은 화면에서 세 명의 턴 조회 결과만 바꿨습니다. 각 단추는 그 순간 Chromium에서 찍은 화면을 엽니다. — 는 실행 인원 미확인, + 는 확인된 최소 인원입니다. 0은 세 명의 상태를 모두 확인했을 때만 표시됩니다.</p>
<div class="actions" role="group" aria-label="턴 관측 순서">${readings.map(r=>`<button type="button" data-step="${r.number}">${r.number+1} · ${r.count}</button>`).join('')}</div>
<p id="turnFacts" aria-live="polite"></p><div class="pair">
<figure><a id="quietShot"><img alt="여백에서 본 같은 팀의 실행 상태"></a><figcaption>여백</figcaption></figure>
<figure><a id="duskShot"><img alt="잔광에서 본 같은 팀의 실행 상태"></a><figcaption>잔광</figcaption></figure>
</div></section>
<section><h2>동작과 실패 상황</h2>
${[['목록에서 바로 고른 두 그림','direct-quiet','화살표로 여백을 고른 뒤','direct-dusk','키보드로 잔광을 고른 뒤'],['심야극장 · 같은 자리에서 달라지는 미전달 기록','lodge-signal-0','미전달 정보가 없는 장면','lodge-signal-1','미전달 기록이 들어온 흐름이 같은 자리로 이동'],['잔광 · 연결이 끊긴 뒤 31분','gap-listing','명단만 다시 조회한 경우','gap-read','턴을 다시 조회한 경우'],['목록 진입과 그룹 수신처 이동','initial-list','처음 진입할 때의 목록','choose-receiver','받는 곳을 고르는 화면'],['서버가 확인한 전송량과 질문 권한','terminal-1040-0','답변 허용 · 5건','terminal-1040-1','읽기만 허용 · 확인한 3건에 + 표시'],['유리 카드의 배경 비교','below-solid','단색 배경을 따로 칠한 경우 · 투명 픽셀 '+by('below-solid').pixels.n.toLocaleString('ko-KR')+'개','below-trace','색을 배경 이미지에 함께 칠한 경우 · 투명 픽셀 '+by('below-trace').pixels.n+'개'],...(by('chromium-read-only')?[['열어 둔 카드에서 쓰기 권한 변경','chromium-csp-read-only','읽기 전용','chromium-csp-restored-write','쓰기 권한 회복']]:[])].map(([topic,a,left,b,right])=>`<details><summary>${topic}</summary><div class="two">${[[a,left],[b,right]].map(([name,desc])=>`<figure><a href="${name}.png"><img loading="lazy" src="${name}.png" alt="${desc}"></a><figcaption>${desc}</figcaption></figure>`).join('')}</div></details>`).join('')}</section>
<footer><p>실제 화면 모듈에 합성 데이터와 고정 응답을 제공했습니다. 응답을 준비하지 않은 API는 503을 반환하므로 일부 캡처에 오류가 표시됩니다. 운영 계정에 저장하지 않았습니다. 수치는 이 검증 커밋의 결과입니다.</p>
<a href="report.json">측정 원본</a> · <a href="${url}">GitHub 실행 기록</a></footer>
<script>
const data=${JSON.stringify(data).replaceAll('<','\\u003c')};let picture=data.find(t=>t.id===location.hash.substring(1))||data.find(t=>t.id==='quiet'),view='1600-59';
const byId=id=>document.getElementById(id);
const readings=${JSON.stringify(readings)};
function showReading(r){
  for(const id of ['quiet','dusk']){
    const a=byId(id+'Shot');a.href=id+'-turn-'+r.number+'.png';a.querySelector('img').src=a.href;
  }
  document.querySelectorAll('[data-step]').forEach(b=>b.setAttribute('aria-pressed',String(Number(b.dataset.step)===r.number)));
  byId('turnFacts').textContent='실행이 확인된 사람 '+(r.active || '없음')+' · 상태 미확인 '+(r.missing || '없음')+
    (r.number?' · 이전 화면에서 바뀐 픽셀은 여백 '+r.quiet.toLocaleString()+'개, 잔광 '+r.dusk.toLocaleString()+'개입니다.':'');
}
document.querySelectorAll('[data-step]').forEach(b=>b.onclick=()=>showReading(readings[Number(b.dataset.step)]));showReading(readings[0]);
function draw(){
const d=picture, calm=['quiet','dusk'].includes(d.id); if(view.endsWith('-focus')&&!calm)view='1304-4'; if(view==='1040-140-end'&&d.scroll===undefined)view='1040-140';
document.querySelectorAll('[data-id]').forEach(b=>b.setAttribute('aria-pressed',String(b.dataset.id===d.id)));
document.querySelectorAll('[data-view]').forEach(b=>{b.setAttribute('aria-pressed',String(b.dataset.view===view));b.hidden=(b.dataset.view==='1040-140-end'&&d.scroll===undefined)||(b.dataset.view.endsWith('-focus')&&!calm)});
const src=d.id+'-'+view+'.png', title=d.name+' · '+document.querySelector('[data-view="'+view+'"]').textContent;
byId('source').href=src;byId('large').src=src;byId('large').alt=title;byId('caption').textContent=title+'  ·  그림을 누르면 원본 크기로 열립니다.';byId('current').textContent=d.name;
const stats=[['1600px에서 보임',d.wide],['1040px에서 보임',d.small],['가로 넘침',d.overflow+' px'],['카드 크기',d.card],['키보드로 선택',d.actual],['단독 화면에서 선택',d.viewer]];
if(d.scroll!==undefined)stats.push(['아래로 이동',d.scroll+' px'],['이동 후 선택',d.who]);
const list=byId('stats');list.replaceChildren();for(const [key,value] of stats){const a=document.createElement('dt'),b=document.createElement('dd');a.textContent=key;b.textContent=value;list.append(a,b)}
byId('extra').textContent=d.scroll===undefined?'긴 장면의 모든 선택 영역이 화면 안에 들어왔습니다.':'높이 504px인 그림에서 y='+Math.round(d.release)+'px에 놓았을 때 연결 요청은 '+d.writes+'건이었습니다.';
}
document.querySelectorAll('[data-id]').forEach(b=>b.onclick=()=>{picture=data.find(v=>v.id===b.dataset.id);draw()});
document.querySelectorAll('[data-view]').forEach(b=>b.onclick=()=>{view=b.dataset.view;draw()});draw()
</script></body></html>`.replace('서버가 확인한 전송량과 질문 권한','전송량과 질문 권한이 바뀐 경우')
const all=[...data.flatMap(d=>['1600-59','1040-140','1304-4','1304-0','keeper-card',...(d.scroll===undefined?[]:['1040-140-end']),...(mood.includes(d)?['chromium-focus','webkit-focus']:[])].map(name=>d.id+'-'+name+'.png')),...Array.from(report.matchAll(/href="([a-z0-9-]+\.png)"/g),x=>x[1])]
for (const r of readings) for (const id of ['quiet','dusk']) all.push(id+'-turn-'+r.number+'.png')
for (const file of all) await access(join(out,file))
 const file = join(out,'index.html')
 await writeFile(file,report)
 const context = await browser.newContext({ viewport:{width:1360,height:820}, locale:'ko-KR' })
 try {
   const page = await context.newPage()
   const errors = []
   page.on('pageerror',e=>errors.push(e.message))
   await page.goto(pathToFileURL(file).href)
   assert.equal(await page.locator('[data-id]').count(),entries.length)
   const current = page.locator('#large')
   const read = async (id,view) => {
     assert.equal(await current.getAttribute('src'),id+'-'+view+'.png')
     await current.evaluate(image => image.decode())
     assert.equal(await page.evaluate(() => document.documentElement.scrollWidth-innerWidth),0)
   }
   await read('quiet','1600-59')
   for (const r of readings) {
     await page.locator('[data-step="'+r.number+'"]').click()
     for(const id of ['quiet','dusk']){
       const anchor=page.locator('#'+id+'Shot')
       assert.equal(await anchor.getAttribute('href'),id+'-turn-'+r.number+'.png')
       await anchor.locator('img').evaluate(el=>el.decode())
     }
   }
   await page.locator('[data-id=dusk]').click()
   await page.locator('[data-view=webkit-focus]').click()
   await read('dusk','webkit-focus')
   await page.setViewportSize({width:390,height:844})
   await page.locator('[data-id=najeon]').click()
   await read('najeon','1304-4')
   await page.locator('[data-view="1040-140-end"]').click()
   await read('najeon','1040-140-end')
   await page.locator('[data-id=glass]').click()
   await read('glass','1040-140')
   assert.deepEqual(errors,[])
   console.log('OFFLINE_GALLERY',entries.length, all.length, '1360x820', '390x844')
 } finally { await context.close() }
}
