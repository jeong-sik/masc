/** What the board calls each kind of code, and what it says to do with it. */

import type { Start } from './design-answers'

export type Kit = Start['kit']
export type Lines = Start['writes'][number]

interface KitWords {
  readonly name: string
  /** What the design becomes a screen of. */
  readonly into: string
  /** Where its folder goes. */
  readonly folder: string
  /** Where there are no lines to copy, an agent can be asked to write them. */
  readonly ask?: (design: string) => string
}

export const KITS: Readonly<Record<Kit, KitWords>> = {
  'web': { name: '웹', into: '웹 페이지', folder: '페이지 옆에 둡니다.' },
  'react': { name: 'React', into: 'React 앱', folder: '소스 폴더에 넣습니다.' },
  'swiftui': { name: 'iOS', into: 'iOS 앱', folder: 'Xcode의 File → Add Package Dependencies… → Add Local…에서 고릅니다.' },
  'compose': { name: 'Android', into: 'Android 앱', folder: '앱 프로젝트에 넣습니다.' },
  'react-native': { name: 'React Native', into: 'React Native 앱', folder: '소스 폴더에 넣습니다.' },
  'flutter': { name: 'Flutter', into: 'Flutter 앱', folder: '앱 폴더에 넣습니다.' },
  'other': {
    name: '그 밖의 앱', into: '앱', folder: '앱 프로젝트에 넣습니다.',
    ask: design => `${design}/DESIGN.md를 읽고, 이 프로젝트에 ${design} 화면을 만들어 줘.`,
  },
}

/** What to do with lines that name no file. */
export const PLACES: Readonly<Record<Extract<Lines['at'], string> | 'ask', string>> = {
  'start': '앱이 시작하는 파일에 한 번만 적습니다.',
  'page': '디자인을 보여 줄 곳에 적습니다.',
  'address': '화면 전체는 이 주소로 열립니다.',
  'part': '부품 하나만 쓸 때는 보여 줄 곳에 적습니다.',
  'shell': '터미널을 열고 앱 폴더에서 실행합니다.',
  'shell-without-expo': 'Expo 없이 만든 앱이면 앱 폴더에서 먼저 실행합니다.',
  'ask': 'AI에게 이렇게 부탁합니다.',
}

export const needed = ({ name, from, or }: Start['needs'][number]) => `${name} ${from} 이상${or ? ` 또는 ${or.name} ${or.from} 이상` : ''}`
