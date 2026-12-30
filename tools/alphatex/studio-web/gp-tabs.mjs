// The tools of most edits stay in view. The others open with 더 보기 and fold
// once a tool is picked, so that on a phone their rows do not take the score's
// place. One that is in use stays beside the first ones.
const first = [['notes', '음표'], ['effects', '주법'], ['measures', '마디'], ['range', '마디 복사'], ['track', '트랙']]
const more = [
  ['passage', '박 · 성부'], ['chord', '코드'], ['scale', '음계도'], ['text', '가사 · 템포'], ['notation', '기보'],
  ['performance', '발음'], ['transpose', '이조 · 조율'], ['song', '곡'], ['view', '보기'],
  ['compose', '작곡'], ['instrument', '악기 입력'], ['practice', '연습'], ['backing', '반주'], ['mix', '믹서'], ['drums', '드럼 믹스'],
]

export function toolTabs(nav, moreButton, open) {
  const tabs = new Map()
  const unfold = shown => {
    moreButton.setAttribute('aria-expanded', String(shown))
    moreButton.textContent = shown ? '접기' : '더 보기'
  }
  for (const [group, folds] of [[first, false], [more, true]]) for (const [key, title] of group) {
    const button = document.createElement('button')
    button.type = 'button'
    button.dataset.panel = key
    if (folds) button.dataset.more = ''
    button.textContent = title
    button.onclick = () => {
      open(key)
      if (button.getAttribute('aria-pressed') === 'true') unfold(false)
    }
    nav.insertBefore(button, moreButton)
    tabs.set(key, button)
  }
  moreButton.onclick = () => {
    const shown = moreButton.getAttribute('aria-expanded') !== 'true'
    unfold(shown)
    // The button comes after the tools that it shows. Tab goes on from the first of them.
    if (shown) tabs.get(more[0][0]).focus()
  }
  return tabs
}
