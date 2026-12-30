// The SDK numbers the refs of a snapshot. Here they are also written as the
// newest ego lite writes them and as a script gives them back: `[ref=12]` is `@12`.
import { rewriteSnapshotRefIds as numbered } from 'ego-sdk/snapshot-result'
export * from 'ego-sdk/snapshot-result'

const REF = /^((?:[^"\n]|"(?:[^"\\\n]|\\.)*")*?)\[ref=(\d+)\]/gm
export const rewriteSnapshotRefIds = (content: string, refIds: ReadonlyMap<string, string>): string => numbered(content, refIds).replace(REF, '$1@$2')
