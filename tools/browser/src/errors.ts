// What a call can fail with. A code is one of those that the ego SDK knows
// (its src/ego-errors.ts), which turns it into what the script gets to see.

export type Json = null | boolean | number | string | Json[] | { [key: string]: Json | undefined }
export type Fields = { [key: string]: Json | undefined }

export type Code = 'EGO_BROWSER_UNAVAILABLE' | 'EGO_INVALID_ARGUMENT' | 'EGO_OPERATION_FAILED' | 'EGO_PROFILE_NOT_FOUND' | 'EGO_SNAPSHOT_FAILED'
  | 'EGO_PAGE_DIALOG_OPENED' | 'EGO_TASK_SPACE_INACTIVE' | 'EGO_TASK_SPACE_NOT_FOUND' | 'EGO_TASK_SPACE_NOT_SELECTED' | 'EGO_TASK_SPACE_USER_IN_CONTROL' | 'EGO_WEB_CONTENTS_UNAVAILABLE'

export class SdkError extends Error {
  readonly code: Code
  constructor(message: string, code: Code = 'EGO_OPERATION_FAILED') { super(message); this.code = code }
}

export const reason = (error: unknown): string => error instanceof Error ? error.message : String(error)

export interface WireError { message: string; code: Code }
export const toWire = (error: unknown): WireError => ({ message: reason(error), code: error instanceof SdkError ? error.code : 'EGO_OPERATION_FAILED' })
export const fromWire = ({ message, code }: WireError): SdkError => new SdkError(message, code)
