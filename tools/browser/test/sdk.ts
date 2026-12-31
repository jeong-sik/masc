// The part of the ego SDK that the tests call. Only types: the functions
// themselves are in the script's process, put there by the browser.
type Json = null | boolean | number | string | Json[] | { [key: string]: Json | undefined }
type Answer = Promise<Json | undefined>

export interface Page {
  readonly label: string
  readonly targetId: string
  readonly openedBy: string
  readonly mouse: { click(x: number, y: number): Answer; move(x: number, y: number): Answer }
  readonly keyboard: { press(key: string): Answer; type(text: string): Answer; insertText(text: string): Answer; paste(content: string): Answer }
  title(): Answer
  info(): Answer
  events(): Answer
  cdp(method: string, params?: unknown): Answer
  evaluate(code: unknown, argument?: unknown): Answer
  fetch(url: string, options?: unknown): Answer
  goto(url: string, options?: unknown): Answer
  reload(): Answer
  snapshot(options?: unknown): Answer
  click(selector: string, options?: unknown): Answer
  hover(selector: string): Answer
  fill(selector: string, text: string): Answer
  focus(selector: string): Answer
  press(selector: string, key: string): Answer
  selectOption(selector: string, selection: unknown): Answer
  setInputFiles(selector: string, paths: string | string[]): Answer
  acceptDialog(text?: string): Answer
  dismissDialog(): Answer
  waitForLoadState(): Answer
  waitForURL(url: string): Answer
  waitForFunction(code: unknown): Answer
  waitForFileChooser(options?: unknown): Promise<{ isMultiple(): boolean; setFiles(paths: string | string[]): Answer }>
  waitForEvent(event: string, options?: unknown): Promise<unknown>
  close(): Answer
}
export interface TaskSpace {
  readonly spaceId: number
  readonly name: string
  readonly ownership: string
  page(label: string): Page
  tabs(): Promise<{ label?: string; targetId: string; title: string; url: string; page: Page }[]>
  newPage(): Promise<Page>
  cdp(method: string, params?: unknown): Answer
  handOff(): Answer
  waitForControl(options?: unknown): Answer
  finish(options: { keep: string[] }): Answer
}
export interface Sdk {
  taskSpace(which: string | number): Promise<TaskSpace>
  claimTaskSpace(which: string | number): Promise<TaskSpace>
  takeOverTaskSpace(which: string | number): Promise<TaskSpace>
  listTaskSpaces(): Answer
  profiles(): Answer
}
