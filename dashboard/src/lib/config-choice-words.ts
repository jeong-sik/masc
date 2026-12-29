/**
 * What the fixed choices of a setting are called. The server takes the code; a
 * screen shows the words, the same ones everywhere the choice appears.
 */

import { resolveCopy, type BilingualCopy } from './copy'

const CHOICES: Readonly<Record<string, Readonly<Record<string, BilingualCopy>>>> = {
  'keeper.activation_mode': {
    manual: { ko: '직접 켤 때만', en: 'Only when started by hand' },
    on_demand: { ko: '부르면 답하기', en: 'Answers when called' },
    autonomous: { ko: '스스로 일하기', en: 'Works on its own' },
  },
  'keeper.sandbox_profile': {
    docker: { ko: 'Docker', en: 'Docker' },
    microvm: { ko: 'microVM', en: 'microVM' },
    remote_ssh: { ko: '원격 SSH', en: 'Remote SSH' },
  },
  'keeper.network_mode': {
    none: { ko: '네트워크 없음', en: 'No network' },
    inherit: { ko: '실행 환경의 네트워크 따름', en: 'Use the environment’s network' },
    policy: { ko: '허용 목록만', en: 'Allowed hosts only' },
  },
  'keeper.microvm_backend': {
    apple_container: { ko: 'Apple 컨테이너', en: 'Apple container' },
    microsandbox: { ko: 'Microsandbox', en: 'Microsandbox' },
    nerdctl_kata: { ko: 'nerdctl Kata', en: 'nerdctl Kata' },
    firecracker: { ko: 'Firecracker', en: 'Firecracker' },
  },
  'keeper.tools.native': {
    none: { ko: '끄기', en: 'Off' },
    read: { ko: '읽기만', en: 'Read only' },
    full: { ko: '제한 없이', en: 'Without limits' },
  },
  'keeper_readers.operator_keepers': {
    admins: { ko: '관리자만', en: 'Administrators only' },
    everyone: { ko: '읽기 권한이 있는 모두', en: 'Everyone who may read' },
  },
  'transport.https_port': {
    0: { ko: '꺼짐', en: 'Off' },
  },
  'skills.available-list': {
    names: { ko: '이름만', en: 'Names' },
    'names-and-descriptions': { ko: '이름과 설명', en: 'Names and descriptions' },
  },
}

/** The words for `value` of the setting `fullKey`; the code itself where it has none. */
export function configChoiceWord(fullKey: string, value: string): string {
  const words = Object.hasOwn(CHOICES, fullKey) ? CHOICES[fullKey] : undefined
  const word = words && Object.hasOwn(words, value) ? words[value] : undefined
  return word ? resolveCopy(word) : value
}

/** Keep the stored endpoint name intact while explaining its offline transport. */
export function configFieldChoiceWord(
  field: { readonly full_key: string; readonly workspace_pools?: readonly string[] },
  value: string,
): string {
  if (field.full_key === 'keeper.remote_endpoint' && field.workspace_pools?.includes(value)) {
    return `${value} · Firecracker · ${resolveCopy({ ko: '오프라인', en: 'Offline' })}`
  }
  return configChoiceWord(field.full_key, value)
}
