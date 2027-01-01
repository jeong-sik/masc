// What can be done in the Studio, in the words of somebody who wants to do it.
// What the lesson teaches as well is written down there, and can be tried from here.
import { insertKey, onMac, takeBeforeKey, takeKey } from './context-menu.mjs'
import { steps } from './score-lesson.mjs'

const command = /Mac|iPhone|iPad/.test(navigator.platform) ? '⌘' : 'Ctrl+'
const alt = command === '⌘' ? '⌥' : 'Alt+'
const taught = (id, keys = '', also = '') => {
  const { title, how } = steps.find(step => step.id === id)
  return { id, title, how: how + also, keys }
}
const topics = [
  ['음', [
    taught('enter', '0–9 · Enter'),
    { title: '같은 음 되풀이하기', keys: 'C', how: '음을 하나 넣고 C를 누르세요. 누를 때마다 바로 뒤에 같은 음이 하나씩 들어갑니다. 음이나 화음을 골랐으면 고른 것이 되풀이됩니다.' },
    taught('longer', '+ · − · .', ' 「짧게」(+)는 반으로 줄이고 「점」은 점음표로 바꿉니다. 고른 음이 없으면 다음에 넣을 음의 길이가 바뀝니다. 단축키는 오선보와 TAB에서 듣습니다.'),
    taught('hold', 'L', ' 고른 음이 없으면 커서 바로 앞 음이 이어집니다.'),
    { title: '슬라이드와 해머온', keys: 'S · H', how: '기타나 베이스 트랙에서 앞의 음에 누르면 같은 줄의 다음 음까지 이어집니다. S는 미끄러지고, H는 피크 없이 울립니다. 낮아지면 풀오프입니다. 다음 음을 아직 안 넣었으면 넣을 때 이어집니다. 한 번 더 누르면 풀립니다. 여러 음을 고르면 고른 음끼리 이어집니다.' },
    { title: '박 끼우고 빼기', keys: insertKey + ' · ' + takeKey + ' · ' + takeBeforeKey, how: `${insertKey}는 여기에 쉼표를 끼우고 뒤를 밉니다. ${takeKey}는 고른 박이나 여기 있는 박을, ${takeBeforeKey}는 앞의 박을 빼고 그 마디의 뒤를 당깁니다. 쉼표에서 ${takeKey}를 누르면 다음 음이 여기로 옵니다.` },
    { title: '높이와 자리 옮기기', keys: '↑ ↓ ← →', how: '음을 끌거나, 고른 뒤 화살표를 누르세요. ↑↓는 반음씩, ←→는 한 칸씩 움직입니다.' },
    { title: '같은 음을 다른 줄로', keys: alt + '↑ · ' + alt + '↓', how: 'TAB에서 음 하나를 고르고 누르면, 소리는 그대로 두고 줄과 프렛만 바꿉니다.' },
    { title: '숫자로 정확히 고치기', keys: 'I', how: '음을 고르고 악보나 피아노 롤 아래의 「속성 I」를 누르세요. 높이, 시작, 길이, 세기를 적고 Enter로 적용하거나 Esc로 취소합니다. 시작과 길이는 박이나 틱으로 적습니다.' },
    { title: '여러 음 고르기', keys: command + 'A', how: '한 마디의 빈 곳에서 끌면 지나간 음이 골라집니다. 떨어진 음은 Shift를 누른 채 하나씩 누르세요.' },
    { title: '피아노 롤에서 크게 보기', keys: 'Z · + · − · F', how: 'Z는 건반을, +와 −는 박자 폭을 키우고 줄입니다. 고른 음을 놓쳤으면 F를 누르세요. 그 음이 있는 곳으로 돌아갑니다.' },
    { title: '쉼표 넣기와 지우기', keys: 'R · Delete', how: `음을 고르고 「쉼표」나 「음 지우기」를 누르세요. 고른 음이 없으면 ${onMac ? '⌦는 커서에 있는 음을, ⌫는' : 'Delete는 커서에 있는 음을, Backspace는'} 바로 앞 음을 지웁니다. 뒤의 음은 움직이지 않습니다.` },
    { ...taught('undo', command + 'Z'), id: null },
  ]],
  ['마디', [
    { title: 'TAB에서 음부터 마디까지 고르기', keys: 'Shift+←→ · M', how: '프렛을 친 뒤 Shift와 ←→로 앞뒤 음까지 고릅니다. 반대로 가면 선택이 줄어듭니다. Shift와 ↑↓로 한 박의 화음을 고릅니다. M을 누르면 고른 음이 든 마디 전체가 선택됩니다.' },
    { title: '다음 마디에 붙이기', keys: 'M · ' + command + 'C · → · ' + command + 'V', how: 'TAB에서 M으로 마디를 고르고 복사하세요. ←→는 같은 줄에서 마디 이동, Shift와 ←→는 여러 마디 선택입니다. 마지막 마디에서 →를 누르면 빈 마디에 들어갑니다. 음을 쓰거나 붙여넣으면 곡이 길어집니다.' },
    { title: '여러 마디 고르기', how: '마디 번호를 누르세요. 번호 위에서 옆으로 끌거나, Shift를 누른 채 다른 마디를 누르면 그 사이가 모두 골라집니다.' },
    taught('insert'),
    { title: '마디 지우기', how: '마디를 고르고 「마디 삭제」를 누르세요. 모든 트랙에서 지워지고 뒤가 당겨집니다. 음만 비우려면 「잘라내기」를 쓰세요.' },
    taught('paste', command + 'C · ' + command + 'V'),
    { title: '복사한 곳으로 돌아가기', keys: 'J', how: '음이나 마디를 복사하고 다른 위치로 이동한 뒤 J로 원래 자리를 보세요. 다시 J를 누르면 방금 있던 트랙과 구간으로 돌아갑니다. 붙여 넣기 전후에 모두 됩니다.' },
    { title: '바로 뒤에 한 번 더', keys: command + 'D', how: '마디를 고르고 「마디 복제」를 누르세요. 음을 골랐으면 「음 복제」입니다.' },
    taught('meter'),
    taught('sign'),
    { title: '음까지 다른 조로', how: '마디를 고르고 「조 옮기기」에서 바꿀 조를 고르고 「옮기기」를 누르세요. 드럼을 뺀 모든 트랙의 음이 함께 움직입니다.' },
    { title: '고른 마디에 관해 Keeper에게 묻기', keys: 'K', how: '마디를 고르고 K를 누르세요. 편집 중이라면 「곡 저장」으로 저장하세요. 받는 Keeper와 마디를 확인한 뒤 「질문 보내기」를 누르세요. 질문창에서 Esc를 누르면 초안을 두고 편집으로 돌아갑니다.' },
    { title: 'Keeper에게 변주 맡기기', how: '마디를 고르고 「Keeper 변주」에서 방향과 Keeper를 고르세요. 답이 오면 들어 보고 「이 마디에 바꿔 넣기」를 누릅니다.' },
  ]],
  ['듣기와 연습', [
    { title: '피아노 롤과 TAB 오가기', keys: 'V', how: 'V를 누르거나 재생 단추 옆의 「피아노 롤」과 「악보 · TAB」을 누르세요. 고른 음과 보던 마디가 그대로 이어집니다.' },
    taught('play', 'Space'),
    { title: '고른 마디만 되풀이', keys: 'Shift+L', how: '마디를 고르고 「선택 반복」을 누르세요. 한 마디보다 짧게는 피아노 롤의 마디 숫자 줄을 옆으로 끄세요. 악보에서는 Shift+L로, 피아노 롤에서는 L로 반복을 끄고 켭니다.' },
    { title: '같은 마디를 A/B/C로 바꿔 듣기', keys: 'B → A · B · C', how: '마디를 고르고 B를 누르면 원본은 A에 남고 B에서 바로 편집할 수 있습니다. 다른 마디를 복사하고 B로 돌아와 붙여도 됩니다. A와 B로 같은 박에서 바꿔 듣고 K로 각 안에 관해 물어보세요. 「비교 끝내기」를 누르면 지금 들리는 안이 곡에 남습니다.' },
    { title: '천천히 연습하기', how: '「빠르기」를 낮추고 「메트로놈」을 켜세요. 「한 마디 세기」를 켜면 한 마디를 센 뒤에 시작합니다.' },
    taught('practise'),
  ]],
  ['악보와 파일', [
    { title: '불러온 원본 고치기', how: '「편집용 MIDI 사본 만들기」가 보이면 그것부터 누르세요. 사본에서 고치고 원본은 그대로 남습니다.' },
    { title: 'Guitar Pro 악보 고치기', how: '「GP 기보 편집」을 누르세요. 단축키는 Guitar Pro와 같습니다. C 되풀이, L 붙임줄, S 슬라이드, H 해머온, P 팜 뮤트입니다. 나머지는 「명령」이나 ?로 찾습니다.' },
    { title: '저장하고 내보내기', keys: command + 'S', how: '「저장」을 누르세요. 단축키는 악보나 피아노 롤을 누른 뒤에 듣습니다. MIDI나 소리 파일로 내보내는 메뉴는 「···」에 있습니다.' },
  ]],
]

const entry = ({ id, title, how, keys }) => `<div><dt>${title}${keys ? ` <kbd>${keys}</kbd>` : ''}${
  id ? ` <button type="button" data-step="${id}" aria-label="${title} 해 보기">해 보기</button>` : ''}</dt><dd>${how}</dd></div>`
export const manual = `<details class="ms-popover ms-manual" data-el="manualMenu"><summary title="하려는 일과 단축키 찾기 (?)">사용법</summary><div>
  <button class="ms-primary" data-el="learn" title="연습용 악보에서 음 찍기부터 스케일 연습까지 직접 해 봅니다">처음부터 따라 하며 배우기</button>
  <p>음, 마디, 트랙을 우클릭하면 거기서 할 수 있는 일이 나옵니다. 화면에 없는 버튼은 재생 줄의 「버튼 꺼내기」에서 고르세요.</p>
  <p>악보나 피아노 롤에서 Alt+F10으로 「버튼 꺼내기」에 바로 갑니다. Mac에서는 Option+F10입니다. Enter로 열고 Esc로 닫습니다. 재생 줄에서 Esc를 누르면 편집기로 돌아갑니다.</p>
  ${topics.map(([name, entries]) => `<section><h4>${name}</h4><dl>${entries.map(entry).join('')}</dl></section>`).join('')}</div></details>`
