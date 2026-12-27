// A theme for files that ask something of LibreOffice and are no design.
import type { Theme } from '../src/carry/slides/theme.ts'

const GREY = '444444', faces = { latin: 'Noto Sans KR', asian: 'Noto Sans KR' }
export const plainTheme: Theme = {
  name: 'plain', dark: false, named: [], title: { faces, size: 4000 }, text: { faces, size: 1800 },
  colours: { dk1: '000000', lt1: 'FFFFFF', dk2: '000000', lt2: 'FFFFFF', accent1: GREY, accent2: GREY, accent3: GREY, accent4: GREY, accent5: GREY, accent6: GREY, hlink: '000000', folHlink: '000000' },
}
