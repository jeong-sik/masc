(** Typed HTTP client running on {!Io_domain}.

    Automatically attaches optional [X-Masc-Expected-Instance] and
    [X-Masc-Expected-Workspace] guard headers so every request validates
    workspace identity in-memory on the server without double [/health]
    pre/post-flight probes, classifying [409 Conflict] ([workspace_mismatch])
    as a first-class variant. *)

open Masc_tui_core
open Masc_tui_protocol

val expected_instance_header : string
val expected_workspace_header : string
val session_cookie_name : string
val csrf_header_name : string

type workspace_guard = {
  expected_instance : string option;
  expected_workspace : string option;
}

val no_guard : workspace_guard

type credential =
  | No_credential
  | Bearer_token of string
  | Session_cookie of {
      raw_value : string;
      csrf_token : string;
    }

val equal_credential : credential -> credential -> bool

val csrf_token_of_session_cookie : string -> string option
(** Derive the [x-masc-csrf-token] hex digest from a valid
    [<session_id>.<64-lower-hex-secret>] cookie value using the same domain
    prefix as {!Authz_browser_session.csrf_token}. Returns [None] when the
    cookie value is malformed. *)

val session_cookie_of_raw_value : string -> credential option
(** Parse a raw [<session_id>.<64-lower-hex-secret>] cookie value and derive
    its {!Session_cookie} credential, or [None] if malformed. *)

val parse_set_session_cookie : (string * string) list -> string option
(** Extract the final valid [__Host-masc_session] raw cookie value from HTTP
    response [Set-Cookie] headers. Returns [None] when absent, cleared
    (empty value), or malformed. *)

type endpoint = {
  scheme : string;
  host : string;
  port : int;
  credential : credential;
  guard : workspace_guard;
}

val make_endpoint :
  ?scheme:string ->
  host:string ->
  port:int ->
  ?credential:credential ->
  ?bearer_token:string ->
  ?guard:workspace_guard ->
  unit ->
  endpoint

val with_guard : endpoint -> workspace_guard -> endpoint
val with_credential : endpoint -> credential -> endpoint
val has_credential : endpoint -> bool

type http_error =
  | Transport of Health.transport_error
  | Workspace_mismatch of {
      expected_instance : string option;
      observed_instance : string option;
      observed_workspace_sha256 : string option;
      message : string;
    }
  | Http_error of {
      status : int;
      body : string;
      api_error : Wire_common.api_error option;
      retry_after_s : float option;
    }
  | Decode_error of string

val http_error_to_string : http_error -> string

(** {1 Pure Helpers (Testable Without Sockets)} *)

val build_url : endpoint -> path:string -> string
val build_origin : endpoint -> string

val build_headers :
  ?extra:(string * string) list ->
  ?content_type:string ->
  ?unsafe:bool ->
  endpoint ->
  (string * string) list
(** Build sanitized HTTP headers, stripping NUL and ASCII control bytes from
    values, dropping invalid/CTL header names, and automatically injecting
    [X-Masc-Expected-Instance], [X-Masc-Expected-Workspace], and either
    [Authorization: Bearer ...] (for {!Bearer_token}) or [Cookie] + [Origin]
    (+ [x-masc-csrf-token] when [unsafe = true], for {!Session_cookie}).
    Never emits both [Cookie] and [Authorization] on the same request. *)

val single_response_token : name:string -> (string * string) list -> string option
(** Require exactly one occurrence of the named header with an HTTP token value. *)

val retry_after_of_headers : now:float -> (string * string) list -> float option
(** Delay in seconds from a single [Retry-After] header containing delta-seconds
    or an IMF-fixdate (interpreted against [now], a Unix timestamp). *)

val classify_response :
  ?retry_after_s:float -> endpoint -> status:int -> body:string -> (string, http_error) result
(** Map HTTP status + body into [Ok body], [Error (Workspace_mismatch ...)] on
    [409] workspace mismatch, or [Error (Http_error ...)]. A retry delay is
    retained on [429] and typed server-starting refusals. *)

val sanitize_timeout_path : string -> string
(** Sanitize an endpoint path or URL for timeout diagnostics: strip ASCII
    control bytes, cut query strings ([?...]) and fragments ([#...]), and drop
    any RFC 3986 [<scheme>://authority] or protocol-relative [//authority]
    prefix so credentials, tokens, or query parameters never leak into error
    strings or toasts. *)

val transport_error_of_failure :
  ?path:string ->
  ?streaming:bool ->
  Masc_http_client.failure ->
  Health.transport_error
(** Map a {!Masc_http_client.failure} into {!Health.transport_error},
    preserving exact timeout phase, duration, and sanitized [?path]. When
    [streaming = true], {!Masc_http_client.Pool.Timed_out} maps to
    {!Health.Timeout_stream_header}; otherwise it maps to
    {!Health.Timeout_response}. *)

(** {1 Async HTTP Calls on [Io_domain]} *)

val get_raw :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  ?max_body_bytes:int ->
  ?extra_headers:(string * string) list ->
  endpoint ->
  path:string ->
  (string, http_error) result

type 'a revalidation_slot
val revalidation_slot : unit -> 'a revalidation_slot
(** A decoded representation for one endpoint and path. *)

type 'a revalidated =
  | Unchanged of 'a
  | Body of string * ('a option -> unit)

val get_revalidated :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  timeout_sec:float ->
  slot:'a revalidation_slot ->
  endpoint ->
  path:string ->
  ('a revalidated, http_error) result
(** A matching, cacheable 304 returns the saved value. Any other 304 discards
    the observed entry before an unconditional GET within the original timeout.
    For [Body (bytes, remember)], pass [Some decoded] after a successful,
    reusable decode, or [None]. A late response cannot replace a newer entry. *)

type limited_body_error =
  | Limit_exceeded
  | Retry_after of float
  | Unavailable
  | Unavailable_reason of string

val document_rendition_timeout_sec : float
(** HTTP timeout (90 s) for on-demand 9-format document rendition endpoints
    ([/rendition], [/pages/<n>], [/text]), whose cold container render may take
    longer than ordinary raster image fetches. *)

val raw_timeout_sec_for_path : string -> float
(** Timeout selected by {!get_raw_limited} for [path]: returns
    {!document_rendition_timeout_sec} for document page PNG routes
    ({!Wire_attachment.is_document_page_path}) and the default raw timeout
    otherwise. *)

val get_raw_limited :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  max_body_bytes:int ->
  endpoint ->
  path:string ->
  (string, limited_body_error) result
(** Read a bounded body and distinguish an oversized response, a failure that
    can be retried after the indicated delay, and an unavailable resource.
    Selects {!raw_timeout_sec_for_path} so cold document page renders are not
    aborted at the shorter raster image timeout.
    The caller owns the retry and cancellation policy. *)

val post_response :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  ?extra_headers:(string * string) list ->
  content_type:string ->
  body:string ->
  endpoint ->
  path:string ->
  (Masc_http_client.response, http_error) result

val post_raw :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  ?extra_headers:(string * string) list ->
  content_type:string ->
  body:string ->
  endpoint ->
  path:string ->
  (string, http_error) result

val get_response :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  endpoint ->
  path:string ->
  (Masc_http_client.response, http_error) result
(** {!get_raw} for a caller whose contract names one success status: the
    response keeps which status answered. *)

val put_raw :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  ?extra_headers:(string * string) list ->
  content_type:string ->
  body:string ->
  endpoint ->
  path:string ->
  (string, http_error) result

val delete_raw :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  ?extra_headers:(string * string) list ->
  ?content_type:string ->
  ?body:string ->
  endpoint ->
  path:string ->
  (string, http_error) result

val validate_event_stream : status:int -> headers:(string * string) list -> (unit, string) result
(** Validate successful response headers before exposing a stream to its consumer. *)

val post_stream :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?idle_timeout_sec:float ->
  ?header_timeout_sec:float ->
  ?extra_headers:(string * string) list ->
  content_type:string ->
  body:string ->
  on_response:(status:int -> headers:(string * string) list -> unit) ->
  on_chunk:(string -> unit) ->
  endpoint ->
  path:string ->
  (unit, http_error) result
(** Execute a streaming [POST] request (e.g. [POST /api/v1/keepers/chat/stream])
    on {!Io_domain}, delivering response chunks via [on_chunk] while classifying
    non-2xx buffered responses and [409 workspace_mismatch]. *)

val get_json :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  endpoint ->
  path:string ->
  decode:(Yojson.Safe.t -> ('a, string) result) ->
  ('a, http_error) result

val post_json :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  endpoint ->
  path:string ->
  body:Yojson.Safe.t ->
  decode:(Yojson.Safe.t -> ('a, string) result) ->
  ('a, http_error) result

(** {1 Binary Attachment Upload & Fetch ([/api/v1/attachments])} *)

val max_attachment_upload_bytes : int
(** Client pre-flight size cap for non-video attachments (20 MiB). *)

val max_video_attachment_upload_bytes : int
(** Client pre-flight size cap for video attachments (50 MiB). *)

val upload_attachment :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  ?filename:string ->
  ?content_type:string ->
  bytes:string ->
  endpoint ->
  (Wire_attachment.t, http_error) result
(** Upload raw binary bytes to [POST /api/v1/attachments], detecting MIME from
    bytes via {!Wire_attachment.sniff_attachment} (rejecting encrypted documents
    and forbidden markup) when [content_type] is omitted or
    [application/octet-stream], and attaching sanitized [X-Filename]. *)

val upload_attachment_file :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  path:string ->
  endpoint ->
  (Wire_attachment.t, http_error) result
(** Validate a readable local file within {!max_video_attachment_upload_bytes},
    read its bytes, sniff MIME type, and upload via {!upload_attachment}. *)

val get_attachment_bytes :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  ?max_body_bytes:int ->
  endpoint ->
  path:string ->
  (string, http_error) result
(** Fetch raw binary bytes from an authenticated attachment or media URL path. *)

val get_attachment_rendition :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  endpoint ->
  attachment_path_or_id:string ->
  (Wire_attachment.rendition_outcome, http_error) result
(** Fetch [GET /api/v1/attachments/<id>/rendition] and strictly decode the
    closed {!Wire_attachment.rendition_outcome}. *)

val get_attachment_page_png :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  ?max_px:int ->
  ?max_body_bytes:int ->
  endpoint ->
  page:int ->
  attachment_path_or_id:string ->
  (string, http_error) result
(** Fetch [GET /api/v1/attachments/<id>/pages/<page>] PNG bytes. *)

val get_attachment_text :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  ?max_body_bytes:int ->
  endpoint ->
  attachment_path_or_id:string ->
  (string, http_error) result
(** Fetch [GET /api/v1/attachments/<id>/text] extracted UTF-8 Markdown. *)
