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
    none: { ko: '막음', en: 'Blocked' },
    inherit: { ko: '제한 없음', en: 'No limit' },
    policy: { ko: '허용한 주소만', en: 'Allowed hosts only' },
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
    deferred: { ko: '필요할 때 검색', en: 'Search on demand' },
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

/** What `inherit` gives a Keeper on remote SSH: the internet of the machine, which for the VMs of a Firecracker pool is
 *  the pool's own switch. */
export function sshInternetWord(from: 'machine' | 'pool' | 'unknown'): string {
  if (from === 'unknown') return resolveCopy({
    ko: 'SSH 연결 설정을 따름 · 연결 종류 미확인',
    en: 'Follows SSH settings · Endpoint type unknown',
  })
  return from === 'machine'
    ? resolveCopy({ ko: '기기의 인터넷 그대로', en: 'What the machine has' })
    : resolveCopy({ ko: 'VM 인터넷 설정을 따름', en: 'What the VM pool allows' })
}

/** Keep the stored endpoint name intact while saying that it starts a VM. */
export function configFieldChoiceWord(
  field: { readonly full_key: string; readonly workspace_pools?: readonly string[] },
  value: string,
): string {
  if (field.full_key === 'keeper.remote_endpoint' && field.workspace_pools?.includes(value)) {
    return `${value} · Firecracker VM`
  }
  return configChoiceWord(field.full_key, value)
}
