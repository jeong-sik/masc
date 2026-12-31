(** Unified Attachment Store HTTP surface.

    Endpoints (HTTP/1.1 & HTTP/2):
    - [POST /api/v1/attachments] ([CanBroadcast]): accepts raw binary body
      ([Content-Type], optional percent-encoded [X-Filename]) or
      [multipart/form-data] with a [file] part. Uploads request [User_upload]
      and [Durable]. The authenticated caller supplies the creator. Reusing
      bytes keeps the original creator, name and origin, and
      promotes ephemeral retention. Client origin, retention and keeper
      hints are ignored. Opaque binaries are refused. Returns [201 Created]
      [{ "ok": true, "data": <meta_wire_json> }]. A single optional
      [X-Masc-Upload-Id] (canonical UUIDv7) adds the same [upload_id] to this
      success response. It identifies the HTTP attempt and is never persisted
      on the shared attachment or used for authorization or deduplication.
    - [GET /api/v1/attachments/limits] ([CanReadState]): the largest file the
      store takes now, [{ "ok": true, "data": { "max_bytes", "max_video_bytes" } }]
      ({!Attachment_store.max_bytes}, {!Attachment_store.max_video_bytes}).
    - [GET /api/v1/attachments/<id>] and [HEAD /api/v1/attachments/<id>]
      ([CanReadState]): serves verified binary bytes with [Content-Type],
      [Accept-Ranges: bytes], RFC 9110 byte [Range] streaming ([206 Partial
      Content] / [416 Range Not Satisfiable]), [X-Content-Type-Options: nosniff],
      [Content-Security-Policy: default-src 'none'; sandbox],
      caller-scoped [ETag] (derived from [sha256] and the active caller cache
      scope), [Cache-Control: private, max-age=31536000, immutable],
      conditional [If-None-Match] -> [304 Not Modified], optional
      [?download=1] (with RFC 5987 [filename*=UTF-8''] for non-ASCII names),
      [?poster=1] (video keyframe PNG extraction via [ffmpeg]),
      [?format=png], and [?max_px=N] (quantized to [[160; 320; 640; 1280]]).
      Internal opaque binaries persisted via {!Attachment_store.put_opaque} are
      ALWAYS served as [application/octet-stream] with
      [Content-Disposition: attachment] (never inline).
      For [Ephemeral] attachments, [Admin] / unauthenticated-dev operators are
      permitted, while non-admin [Bearer] callers must hold an active ephemeral
      pin for the attachment ([403 Forbidden] otherwise).
    - [GET /api/v1/attachments/<id>/meta] ([CanReadState], same ephemeral scope):
      returns [200 OK] [{ "ok": true, "data": <meta_wire_json> }].
    - [GET /api/v1/attachments/<id>/rendition] ([CanReadState], same ephemeral
      scope): returns [200 OK] [{ "ok": true, "data": <outcome_json> }] for any
      supported document attachment ([415 not_a_document] otherwise).
      [Rendered] and [Refused] carry [Cache-Control: private, no-cache] and a
      renderer-bound [ETag] with conditional [304 Not Modified]; [Unavailable]
      carries [Cache-Control: no-store] and no [ETag].
    - [GET /api/v1/attachments/<id>/pages/<n>] ([CanReadState], optional
      [?max_px=N]): returns page [n] PNG ([image/png]) with renderer-bound
      [ETag], [Cache-Control: private, no-cache], and conditional [304].
    - [GET /api/v1/attachments/<id>/rendition.pdf] ([CanReadState], optional
      [?download=1]): returns rendered [application/pdf] (appending [.pdf] to
      non-PDF filenames on download) with renderer-bound [ETag] and [304].
    - [GET /api/v1/attachments/<id>/text] ([CanReadState]): returns extracted
      [text/markdown; charset=utf-8] for non-PDF documents ([404
      pdf_text_not_served] for PDF). Every rendition route attaches
      [X-Content-Type-Options: nosniff] and
      [Content-Security-Policy: default-src 'none'; sandbox]. *)

(** Who a response with stored attachment bytes goes to. It decides the cache
    and CORS headers, errors included. *)
type delivery =
  | Dashboard
  (** A browser of this installation or a member through the account
      server. Inline audio and video use [private, no-store] so that
      playback seeks return to the attachment reader. Other responses
      keep the immutable private cache. *)
  | Shared_read
  (** The shared route: [private, no-store] and no CORS header. *)

val attachment_security_headers :
  ?playback:bool ->
  delivery ->
  etag:string ->
  disposition:string ->
  Httpun.Request.t ->
  (string * string) list
(** The headers of a response with attachment bytes: [nosniff], the sandbox
    content security policy, the [ETag], the cache and CORS headers of the
    delivery and the disposition. [playback] marks raw inline media. *)

(** The query of a byte read. *)
type fetch_query =
  { download : bool
  ; poster : bool
  ; target_format : Attachment_store.target_format
  ; max_px : int option  (** Quantized. *)
  }

val parse_fetch_query : Httpun.Request.t -> (fetch_query, string) result
(** [download], [poster], [format] and [max_px] of the request. [Error] says
    why a [format] or a [max_px] is refused. *)

val invalid_query : string -> Httpun.Status.t * Yojson.Safe.t
(** How the byte routes answer an [Error] of {!parse_fetch_query}: 400
    [invalid_query] with that reason. *)

val upload_permission : Masc_domain.permission
val read_permission : Masc_domain.permission

val serve_attachment_by_sha256 :
  base_path:string ->
  sha256:Agent_core_sha256.t ->
  Httpun.Request.t ->
  Http_reqd.t ->
  bool
(** Serve an existing attachment by bare 64-hex [sha256] if present in
    {!Attachment_store}. Returns [true] if handled (including [304 Not Modified]
    or error response for a corrupt entry), or [false] when absent; the caller
    then answers [404]. *)

val serve_get_subpath :
  may_read:
    (Attachment_store.t ->
    Attachment_store.meta ->
    (bool, Attachment_store.get_error) result) ->
  extra_headers:(string * string) list ->
  base_path:string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
(** [GET /api/v1/attachments/limits], [<id>], [<id>/meta], [<id>/rendition],
    [<id>/pages/<n>], [<id>/rendition.pdf], and [<id>/text] for a caller the
    route has already admitted. [may_read] decides each attachment found; a
    refusal answers [403 forbidden_ephemeral_scope] and an [Error _]
    [503 attachment_unreadable]. The single-user route
    passes the token rule above; {!Server_account_dashboard_bridge} passes its
    own. [extra_headers] go on every byte/rendition response and its [304]; the
    account server adds [Vary: Cookie, Authorization] so that a cache revalidates
    once credentials change. *)

val serve_get_subpath_with_runner :
  ?runner:Document_renderer.runner ->
  may_read:
    (Attachment_store.t ->
    Attachment_store.meta ->
    (bool, Attachment_store.get_error) result) ->
  extra_headers:(string * string) list ->
  base_path:string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
(** Same as {!serve_get_subpath}, with an injectable {!Document_renderer.runner}
    for deterministic tests. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t

val authorize_http_read_meta :
  store:Attachment_store.t ->
  meta:Attachment_store.meta ->
  (bool, Attachment_store.get_error) result
(** Whether the caller of the current request may read this attachment. Ask on
    the fiber of the request. *)

val format_content_disposition : download:bool -> fallback_name:string -> string -> string
(** A [Content-Disposition] value for this file name. A name outside ASCII is
    also sent as [filename*], beside an ASCII one or [fallback_name]. *)
