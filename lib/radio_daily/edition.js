const $=q=>document.querySelector(q), all=q=>Array.from(document.querySelectorAll(q));
const tabs=all('button[data-view]'), cards=all('[data-card]'), query=$('#query'), where=$('#where'), out=$('#count');
let current=tabs[0].dataset.view;
function apply(){
  const key=query.value.trim().toLocaleLowerCase(),ch=where.value;let n=0,solo=null;
  for(const el of all('[data-pane]'))el.hidden=current!==el.dataset.pane;
  for(const b of tabs)b.setAttribute('aria-pressed',String(b.dataset.view===current));
  for(const el of cards){
    const ok=el.dataset.card===current&&(!ch||!el.dataset.ch||el.dataset.ch.split(' ').includes(ch))&&(!key||el.textContent.toLocaleLowerCase().includes(key));
    el.hidden=!ok;
    if(ok){n++;solo=el}else el.querySelectorAll('audio').forEach(a=>a.pause())
  }
  if(n===1&&solo.tagName==='DETAILS')solo.open=true;
  $('#empty').hidden=n>0;
  out.textContent=n?n+'건':'일치하는 항목이 없습니다.';
  $('#expand').hidden=!cards.some(c=>!c.hidden&&c.tagName==='DETAILS');
  where.disabled=!cards.some(c=>c.dataset.card===current&&c.dataset.ch);
}
for(const b of tabs)b.onclick=()=>{current=b.dataset.view;query.value='';where.value='';apply()};
$('#expand').onclick=()=>{let rows=cards.filter(c=>c.tagName==='DETAILS'&&!c.hidden);let expand=rows.some(c=>!c.open);rows.forEach(c=>c.open=expand)};
$('#clear').onclick=()=>{query.value='';where.value='';apply();query.focus()};
query.oninput=apply;where.onchange=apply;
document.addEventListener('play',ev=>{for(const a of all('audio'))if(a!==ev.target)a.pause()},true);
let folded=[];window.onbeforeprint=()=>{folded=all('details:not([open])').filter(a=>!a.hidden);folded.forEach(a=>a.open=true)};
window.onafterprint=()=>folded.forEach(a=>a.open=false);
apply();
