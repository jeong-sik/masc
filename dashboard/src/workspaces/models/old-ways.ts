/** Why there is no order to see though the Keepers have models: the settings file gives them the old way, such as in `[runtime.lanes]`. */

import { html } from '../../lib/html'
import { RUNTIME_TOML_PATH } from '../../routes/paths'
import { haltOf } from './model-types'
import { useModels } from './models-view'
import { say } from './words'

/** Stands where the orders would be. Who may not change the file is only told why. While the server does not run the settings nobody answers, and that is said elsewhere. */
export function OldWays() {
  const { stored, mayChange } = useModels()
  return html`
    <div data-testid="models-old-ways">
      <p>
        ${say(
          '설정 파일에 모델이 옛 방식으로 적혀 있어 여기에 순서로 나오지 않습니다.',
          'The settings file gives the models the old way, so they are not shown here as orders.',
        )}${haltOf(stored) === null && say(
          ' Keeper는 지금 쓰는 모델을 그대로 씁니다.',
          ' Your Keepers go on with the models they use now.',
        )}
      </p>
      ${mayChange && html`
        <p>${say(
          '화면에서 고치려면 새 순서를 만들고 Keeper를 그 순서로 옮기세요. 지금 쓰는 레인과 모델은 「설정 → 설정 파일」에 있습니다.',
          'To change a model on the screen, make a new order and move the Keepers to it. The lanes and models they use now are under Settings → Settings file.',
        )} <a className="mdl-page" href=${`#${RUNTIME_TOML_PATH}`}>${say('runtime.toml 열기', 'Open runtime.toml')}</a></p>
      `}
    </div>
  `
}
