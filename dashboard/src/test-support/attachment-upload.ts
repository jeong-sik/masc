/** The HTTP success envelope for one captured upload attempt.
 * Tests choose the stored object. The request supplies the attempt and byte count. */
export function storedUpload(request: RequestInit | undefined, file: {
  attachment_id: string
  mime_type: string
  kind: string
  filename?: string | null
  width?: number | null
  height?: number | null
  origin?: string
}): Response {
  const uploadId = new Headers(request?.headers).get('X-Masc-Upload-Id')
  if (!uploadId || request?.method !== 'POST' || !(request.body instanceof Blob)) {
    throw new Error('Expected an identified binary upload')
  }
  const id = file.attachment_id
  return Response.json({
    ok: true,
    upload_id: uploadId,
    data: {
      id, attachment_id: id, sha256: id.slice(4), url: `/api/v1/attachments/${id}`,
      bytes: request.body.size, mime_type: file.mime_type, kind: file.kind,
      filename: file.filename ?? null, width: file.width ?? null, height: file.height ?? null,
      origin: file.origin ?? 'user_upload', retention: 'durable', created_at_unix: 1_798_000_000,
    },
  }, { status: 201 })
}
