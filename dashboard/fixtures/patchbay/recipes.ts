import { useState } from 'react'
import { html } from '../../src/lib/html'
import { describeCableFlow, type PatchbayPatch } from '../../src/patchbay/patchbay-model'
import { RecipeBrowser } from '../../src/workspaces/lanes/recipes/browser'
import { CopyText } from '../../src/workspaces/lanes/recipes/guide'
import { exampleInventory as inventory } from '../../src/workspaces/lanes/recipes/example-inventory'

const names = new Map(inventory.groups.map(g => [g.id, g.name]))

export function RecipeExample() {
  const [patch, setPatch] = useState<PatchbayPatch | null>(null)
  const [view, setView] = useState(false)
  const utilities = new Map(patch?.utilities.map(item => [item.id, item]))
  return view && patch ? html`
    <section className="panel">
      <h2>${patch.name} · 꺼진 예시</h2>
      <p>서버에 저장되지 않습니다. 실제 적용할 때는 해당 작업 공간의 출력과 수신자를 다시 고르세요.</p>
      <ul>${patch.cables.map(c => html`<li key=${c.id}>${describeCableFlow(c, names, utilities)}</li>`)}</ul>
      <div className="row">
        <button type="button" onClick=${() => setView(false)}>다른 조합 이어 붙이기</button>
        <${CopyText} label="TOML 복사" text=${patch.toml} />
      </div>
      <pre className="recipe-example-toml">${patch.toml}</pre>
    </section>
  ` : html`
    <div className="recipe-example">
      <${RecipeBrowser} inventory=${inventory} canWrite=${true} isAdmin=${false} base=${patch}
        taken=${patch ? [patch.id] : []} blocked=${null} trial=${{ kind: 'example' }}
        onDraft=${(draft: PatchbayPatch) => { setPatch(draft); setView(true) }} />
    </div>
  `
}
