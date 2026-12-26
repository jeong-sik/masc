import { channelWriterLabels } from './patchbay-channel-writers'

// Only the labels live here. The server supplies the choices and decides
// whether an effect can be held for approval.
const labels: Readonly<Record<string, string>> = {
  ...channelWriterLabels,
  web: '웹',
  addon_outside: '외부 Add-on',
  workspace_file: '작업 공간 파일',
  answers_here: '같은 대화에 게시',
  posts_elsewhere: '다른 대화에 게시',
  hands_off: '다른 주체에게 위임',
  persists: '저장하거나 변경',
  writes_outside: '외부 서비스 변경',
  sends_to_network: '네트워크 요청',
  runs_code: '코드 실행',
}

/** The name of a writer or an effect in an `[[outside_text]]` rule. */
export const approvalRuleLabel = (name: string) => labels[name] ?? name
