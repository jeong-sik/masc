/**
 * Lanes → Add-ons → package preview → Attach.
 *
 * The server reads an Attach binding in this order: it must be an object, it
 * must carry a `sources` array (`Lane_addon_sources.validate`), and then it
 * must match the package's `[interface] binding_schema` when the package
 * gives one. The input starts from the binding with no observation sources,
 * the schema is shown beside it, and the server stays the one that judges the
 * binding: its refusal is shown as it wrote it (#56654).
 */

import { describeWireType, expectRequiredRecordField, expectRequiredStringField, expectWireRecord } from '../../lib/wire-decode'
import { isRecord } from '../../lib/type-guards'

/** The binding every package accepts at the `sources` check: no observation sources. */
export const EMPTY_BINDING_TEXT = '{\n  "sources": []\n}'

export interface PackagePreview {
  readonly manifest_path: string
  readonly execution_revision: string
  readonly package: {
    readonly id: string
    readonly revision: string
    readonly title: string
    /** `[interface] binding_schema`: an object schema, or null when the package gives none. */
    readonly binding_schema: Readonly<Record<string, unknown>> | null
  }
  readonly execution: { readonly kind: string; readonly imageIssue: string | null }
}

const PREVIEW_CONTEXT = 'GET /api/v1/lane-addons/package-preview'

export function decodePackagePreview(raw: unknown): PackagePreview {
  const record = expectWireRecord(raw, PREVIEW_CONTEXT)
  const pkg = expectRequiredRecordField(record, 'package', PREVIEW_CONTEXT)
  const execution = expectRequiredRecordField(record, 'execution', PREVIEW_CONTEXT)
  const schema = pkg.binding_schema
  if (schema !== null && !isRecord(schema)) {
    throw new Error(`${PREVIEW_CONTEXT}: "package.binding_schema" 필드는 객체나 null 이어야 합니다 (${describeWireType(schema)} 수신).`)
  }
  const image = execution.image
  const imageIssue = isRecord(image) && image.state === 'unverified'
    ? expectRequiredStringField(image, 'detail', `${PREVIEW_CONTEXT} execution.image`)
    : null
  return {
    manifest_path: expectRequiredStringField(record, 'manifest_path', PREVIEW_CONTEXT),
    execution_revision: expectRequiredStringField(record, 'execution_revision', PREVIEW_CONTEXT),
    package: {
      id: expectRequiredStringField(pkg, 'id', `${PREVIEW_CONTEXT} package`),
      revision: expectRequiredStringField(pkg, 'revision', `${PREVIEW_CONTEXT} package`),
      title: expectRequiredStringField(pkg, 'title', `${PREVIEW_CONTEXT} package`),
      binding_schema: schema,
    },
    execution: { kind: expectRequiredStringField(execution, 'kind', `${PREVIEW_CONTEXT} execution`), imageIssue },
  }
}

export type ParsedBinding =
  | { readonly kind: 'binding'; readonly binding: Readonly<Record<string, unknown>> }
  | { readonly kind: 'invalid'; readonly reason: string }

/** A binding the request can carry. Whether the package accepts it is the server's call. */
export function parseBindingText(text: string): ParsedBinding {
  let value: unknown
  try {
    value = JSON.parse(text)
  } catch (err) {
    return { kind: 'invalid', reason: err instanceof Error ? err.message : String(err) }
  }
  if (!isRecord(value)) return { kind: 'invalid', reason: `JSON 객체가 필요합니다 (${describeWireType(value)} 입력).` }
  return { kind: 'binding', binding: value }
}
