// The folder of a release as a package for Flutter, with the fonts and the
// pictures that its screen shows.
import type { Made } from '../writer.ts'
import { packageFor } from './code.ts'
import { familyOf } from './theme.ts'

export const PUBSPEC = 'pubspec.yaml'
/** What the code can need beside Flutter. */
const OTHERS = { flutter_svg: '^2.6.0', material_ui: '^1.14.0' }

export function pubspecFile(design: string, { files, fonts, pictures }: Pick<Made, 'files' | 'fonts' | 'pictures'>): string {
  const pack = packageFor(design), code = [...files.values()], others = Object.entries(OTHERS).filter(([name]) => code.some(text => text.includes(`'package:${name}/`)))
  const shown = [
    ...(pictures.length ? ['  assets:', ...pictures.map(file => `    - pictures/${file}`)] : []),
    ...(fonts.length ? ['  fonts:', ...fonts.flatMap(face => [`    - family: ${familyOf(face)}`, '      fonts:', `        - asset: fonts/${face.file}`])] : []),
  ]
  return [
    `# ${design} as a package for Flutter. In the folder of the app, with this one inside:`, `#   flutter pub add "${pack}@{path: ${design}}"`,
    `name: ${pack}`, 'publish_to: none', '',
    'environment:', '  sdk: ^3.13.0', "  flutter: '>=3.47.0'", '',
    'dependencies:', '  flutter:', '    sdk: flutter', ...others.map(([name, version]) => `  ${name}: ${version}`),
    ...(shown.length ? ['', 'flutter:', ...shown] : []), '',
  ].join('\n')
}
