/** `<AttachmentGallery>` for the attachments of a GraphQL entity. */

import { graphql, useFragment } from 'react-relay'
import type {
  AttachmentMediaKind,
  AttachmentNodes_attachments$data,
  AttachmentNodes_attachments$key,
  AttachmentOrigin as OriginNode,
} from '../../__generated__/AttachmentNodes_attachments.graphql'
import { inferAttachmentKind, type AttachmentKind, type AttachmentOrigin, type AttachmentRef } from '../../api/attachments'
import { html } from '../../lib/html'
import { AttachmentGallery } from './attachment-gallery'

const attachmentsFragment = graphql`
  fragment AttachmentNodes_attachments on AttachmentResult @relay(plural: true) {
    __typename
    ... on Attachment {
      attachmentId
      sha256
      url
      mimeType
      kind
      bytes
      width
      height
      filename
      origin
    }
    ... on AttachmentUnavailable {
      attachmentId
      detail
    }
  }
`

type AttachmentNode = AttachmentNodes_attachments$data[number]

function kindOf(kind: AttachmentMediaKind, mimeType: string): AttachmentKind {
  switch (kind) {
    case 'IMAGE': return 'image'
    case 'AUDIO': return 'audio'
    case 'VIDEO': return 'video'
    case 'DOCUMENT': return 'document'
    default: {
      const unnamed: '%future added value' = kind
      void unnamed
      return inferAttachmentKind(mimeType)
    }
  }
}

function originOf(origin: OriginNode): AttachmentOrigin | undefined {
  switch (origin) {
    case 'USER_UPLOAD': return 'user_upload'
    case 'TOOL_CAPTURE': return 'tool_capture'
    case 'MODEL_GENERATED': return 'model_generated'
    case 'CONNECTOR_INBOUND': return 'connector_inbound'
    default: {
      const unnamed: '%future added value' = origin
      void unnamed
      return undefined
    }
  }
}

const refOf = (node: Extract<AttachmentNode, { readonly __typename: 'Attachment' }>): AttachmentRef => ({
  id: node.attachmentId,
  attachment_id: node.attachmentId,
  sha256: node.sha256,
  url: node.url,
  mime_type: node.mimeType,
  kind: kindOf(node.kind, node.mimeType),
  bytes: node.bytes,
  width: node.width,
  height: node.height,
  filename: node.filename,
  origin: originOf(node.origin),
})

const absenceOf = (node: AttachmentNode): string =>
  node.__typename === 'AttachmentUnavailable' ? `${node.detail} (${node.attachmentId})` : '이 화면이 모르는 답입니다.'

export function AttachmentNodes(props: {
  readonly attachments: AttachmentNodes_attachments$key
  readonly compact?: boolean
  /** Posts an edited copy, by its attachment id, where these stand. Rejects with why it could not. */
  readonly publish?: (attachmentId: string, caption: string) => Promise<unknown>
}) {
  const { publish } = props
  const attachments = useFragment(attachmentsFragment, props.attachments)
  return html`
    <${AttachmentGallery}
      compact=${props.compact}
      publishEdited=${publish && (async (copy: AttachmentRef, caption: string) => {
        await publish(copy.attachment_id, caption)
      })}
      attachments=${attachments.flatMap((node) => node.__typename === 'Attachment' ? refOf(node) : [])}
    />
    ${attachments.map((node, place) => node.__typename !== 'Attachment' && html`
      <div key=${place} className="ap-error sev-warn" role="status">첨부 파일을 읽지 못했습니다: ${absenceOf(node)}</div>
    `)}
  `
}
