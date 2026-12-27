// The words of a draft, brought together from the folder of bytes.
import type { Asset } from '../compose.ts'
import type { Frame } from '../eyes/look.ts'
import type { CustomFontAsset } from '../fonts.ts'
import { readFrame } from '../frames.ts'
import type { Draft } from '../protocol.ts'
import { pageFor } from '../specimen.ts'
import type { Job } from '../studio.ts'
import type { Bytes } from './bytes.ts'
import { settled } from './lines.ts'
import { refuse } from './refused.ts'

export const frameOf = (text: string): Frame => readFrame(text) ?? refuse('unreadable', `"${text}" is not a frame; write a width such as 390, a size such as 1080x1350, or parts for the parts of the draft, and "dark" after it for a dark screen`)

export async function jobOf(
  { lang, foundation, order, sheet, parts, pictures, fonts = [] }: Draft,
  frames: readonly Frame[],
  bytes: Bytes,
  brief?: string,
): Promise<Job> {
  const [html, markup, assets, customFonts] = await Promise.all([
    bytes.find(sheet, 'the page'),
    Promise.all(parts.map(async ({ name, text }) => ({ name, html: (await bytes.find(text, `the part ${name}`)).toString('utf8') }))),
    Promise.all(pictures.map(async ({ name, type, bytes: sha }): Promise<Asset> => ({ name, type, data: await bytes.find(sha, `the picture ${name}`) }))),
    Promise.all(fonts.map(async ({ family, type, bytes: sha, weight, italic }): Promise<CustomFontAsset> => ({
      family, type, data: await bytes.find(sha, `the font ${family}`),
      ...(weight === undefined ? {} : { weight }),
      ...(italic === undefined ? {} : { italic }),
    }))),
  ])
  const decided = foundation && settled(foundation, order)
  return {
    ...pageFor({ html: html.toString('utf8') }, decided, lang),
    lang, foundation: decided, parts: markup, assets: new Map(assets.map(a => [a.name, a])), frames,
    ...(customFonts.length ? { fonts: customFonts } : {}),
    ...(brief === undefined ? {} : { brief }),
  }
}
