/** Why there is no order to see though the Keepers have models: the settings file gives them the old way, such as in `[runtime.lanes]`. */

import { html } from '../../lib/html'
import { RUNTIME_TOML_PATH } from '../../routes/paths'
import { useModels } from './models-view'
import { say } from './words'

/** Stands where the orders would be. Who may not change the file is only told why. */
export function OldWays() {
  const { mayChange } = useModels()
  return html`
    <div data-testid="models-old-ways">
      <p>${say(
        '설정 파일에 모델이 옛 방식으로 적혀 있어 여기에 순서로 나오지 않습니다. Keeper는 지금 쓰는 모델을 그대로 씁니다.',
        'The settings file gives the models the old way, so they are not shown here as orders. Your Keepers go on with the models they use now.',
      )}</p>
      ${mayChange && html`
        <p>${say(
          '설정 → 고급의 runtime.toml에서 그 모델들을 [runtime.orders.<이름>]으로 옮겨 적고, 기본값과 Keeper 배정에 모델이 직접 적혀 있으면 그 순서의 이름으로 바꾸면 여기서 보고 바꿀 수 있습니다.',
          'Write those models under [runtime.orders.<name>] in the runtime.toml of Settings → Advanced, and where the default or a Keeper names a model directly, put the name of the order. Then you can see and change them here.',
        )} <a className="mdl-page" href=${`#${RUNTIME_TOML_PATH}`}>${say('runtime.toml 열기', 'Open runtime.toml')}</a></p>
      `}
    </div>
  `
}
