// The folder of a release as a Swift package. Xcode takes such a folder as a
// whole, with its fonts and pictures, and what stands in a package never meets
// what an app or another design calls the same.
import { typeFor } from '../code.ts'
import { CATALOG } from './files.ts'
import { quoted } from './code.ts'

export const PACKAGE = 'Package.swift'
/** What an app imports. Xcode does not build an app that has the name of its package, and an app is often called as its design is. */
export const moduleFor = (design: string): string => `${typeFor(design)}Design`
interface Given {
  readonly design: string
  /** The folder of the code. */
  readonly code: string
  /** The fonts and the pictures that the code asks for. */
  readonly asks: readonly string[]
  /** Everything that the release has. */
  readonly files: readonly string[]
}
/** Xcode warns of every file that nobody said something of, and of every word about a file that is not there. */
export function packageFile({ design, code, asks, files }: Given): string {
  const module = moduleFor(design), catalog = `${code}${CATALOG}`, resources = [...(files.some(file => file.startsWith(`${catalog}/`)) ? [catalog] : []), ...asks], isIn = (file: string) => file.startsWith(code) || asks.includes(file)
  const left = [...new Set(files.filter(file => !isIn(file)).map(file => { const [folder = ''] = file.split('/'); return files.some(other => isIn(other) && other.startsWith(`${folder}/`)) ? file : folder }))]
  const listed = (all: readonly string[], by: string) => all.toSorted().map(one => `${by}${one},`)
  return `${[
    '// swift-tools-version: 5.9', 'import Foundation', 'import PackageDescription', '',
    '// Files for other kinds of apps, where they came along.', 'let others = [', ...listed(left.map(quoted), '  '),
    '].filter { FileManager.default.fileExists(atPath: "\\(Context.packageDirectory)/\\($0)") }', '',
    'let package = Package(', `  name: ${quoted(module)},`, '  platforms: [.iOS("18.0"), .macOS("15.0")],', `  products: [.library(name: ${quoted(module)}, targets: [${quoted(module)}])],`,
    '  targets: [', '    .target(', `      name: ${quoted(module)},`, '      path: ".",',
    // It finds the code by itself. A folder that is named for its code has no place for pictures.
    '      exclude: others,',
    '      resources: [', ...listed(resources.map(one => `.process(${quoted(one)})`), '        '), '      ]', '    )', '  ]', ')',
  ].join('\n')}\n`
}
