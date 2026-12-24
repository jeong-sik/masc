(** Shared helpers, constants, and content-block serialization.

    @stability Internal
    @since 0.93.1 *)

val api_version : string
val max_response_body : int

(** Maximum HTTP response body size (64 MiB) for image-generation endpoints and
    in-turn image-output responses that carry multi-image base64 JSON payloads. *)
val max_image_response_body : int

(** Allocate an opaque, process-unique tool-use identity.

    Use this only when the provider does not supply an identity.  The result is
    independent of model-generated tool names and arguments and is safe to
    allocate concurrently from multiple OCaml 5 domains. *)
val fresh_tool_use_id : unit -> string

val string_is_blank : string -> bool
val sanitize_url_for_log : string -> string
val text_blocks_to_string : Types.content_block list -> string

val error_message_of_body : string -> string option
(** The cause a provider error body names, when it names one: the string
    under a flat [error] key or under [error.message]. [None] for a body that
    is not JSON, carries neither, or carries a blank message, which is what an
    edge in front of the origin returns. *)

(** Raise [Invalid_argument] for a media source carrier unsupported by a backend.
    Backends should use this helper instead of silently reinterpreting the payload as
    another carrier. *)
val unsupported_media_source
  :  backend:string
  -> block:string
  -> Types.media_source
  -> 'a

(** Convert a base64 media block into a data URL. Non-base64 carriers fail
    closed with {!unsupported_media_source}. *)
val base64_media_data_url
  :  backend:string
  -> block:string
  -> media_type:string
  -> Types.media_source
  -> string

(** Return the raw base64 payload for backends whose wire format separates the
    media type from the base64 data. Non-base64 carriers fail closed. *)
val base64_media_payload
  :  backend:string
  -> block:string
  -> Types.media_source
  -> string

(** {2 Document admission}

    A [Document] block must never be emitted as some other modality (agent-core boundary:
    the OpenAI-compatible Chat Completions serializer used to relabel it
    [image_url], so the model saw a picture where the caller sent a file, and
    nothing reported it). Two typed facts decide whether a document may go out:
    which native part the wire has ({!document_wire_form}) and whether the
    resolved model row accepts documents
    ([Capabilities.supports_document_input]). {!admit_document_blocks} checks
    both before serialization, so every serializer's [Document] arm has exactly
    one native form and no fallback. *)

(** Native document representation of a request wire. No wildcard arm: a wire
    with no document part declares {!Document_unrepresentable}. *)
type document_wire_form =
  | Document_source_block (** Anthropic [{"type":"document","source":{…}}]. *)
  | Document_inline_data (** Gemini [inlineData] with the document MIME. *)
  | Document_input_file_part (** OpenAI Responses [input_file] + [file_data]. *)
  | Document_chat_file_part
  (** OpenAI Chat Completions [{"type":"file","file":{"file_data":…}}]. *)
  | Document_unrepresentable
  (** Ollama native [/api/chat]: scalar [content] plus an [images] array
          only. *)

val document_wire_form_to_string : document_wire_form -> string

type document_admission_error =
  | Document_wire_has_no_representation of
      { wire_form : document_wire_form
      ; media_type : string
      }
  | Document_input_not_declared of
      { model_id : string
      ; media_type : string
      }

val document_admission_error_to_string : document_admission_error -> string

(** [admit_document_blocks ~wire_form ~model_id ~supports_document_input blocks]
    is [Ok ()] when every [Document] in [blocks] may be placed on a wire whose
    native form is [wire_form], and [Error] naming the first one that may not.
    Only [Document] blocks are inspected: image and audio admission is
    unchanged, so this cannot alter what a working provider emits for them. *)
val admit_document_blocks
  :  wire_form:document_wire_form
  -> model_id:string
  -> supports_document_input:bool
  -> Types.content_block list
  -> (unit, document_admission_error) result

(** The visible text block an unrepresentable document is replaced with. Names
    the media type so the omission is legible to the model and, through it, the
    user — the degrade is not silent. *)
val document_omitted_placeholder : media_type:string -> 'source Types.content_block_with

(** [degrade_document_messages ~wire_form ~supports_document_input messages]
    rewrites every [Document] — including documents nested in ToolResult
    [content_blocks], where [Tool_result_projection.media_parts] reads them
    from — that cannot be placed on a wire whose native form is [wire_form]
    into {!document_omitted_placeholder}, leaving representable documents and
    every other block untouched. Returns the rewritten history and the number
    of documents degraded. The media-source type is preserved, so sizing can
    project unresolved sources without resolving them or changing their identity.

    This is the request/serialize-path remedy for agent-core boundary: a document is never
    relabelled as another modality (the original defect) and never rejects the
    turn (which retroactively broke conversations already holding a document in
    history against a model without the capability) — it degrades to a named
    placeholder, uniformly across the whole history, statelessly. *)
val degrade_document_messages
  :  wire_form:document_wire_form
  -> supports_document_input:bool
  -> 'source Types.message_with list
  -> 'source Types.message_with list * int

(** The visible text block an image is replaced with when the model does not
    declare [supports_image_input]. Names the media type so the omission is
    legible to the model and, through it, the user — the degrade is not
    silent. *)
val image_omitted_placeholder : media_type:string -> 'source Types.content_block_with

(** [degrade_image_messages ~supports_image_input messages] rewrites every
    [Image] — including images nested in ToolResult [content_blocks], where
    [Tool_result_projection] reads them from — into
    {!image_omitted_placeholder} when [supports_image_input] is false, and
    leaves the history untouched when it is true. Returns the rewritten
    history and the number of images degraded.

    Same agent-core boundary as {!degrade_document_messages}: the image never
    rides the wire of a model that cannot read it, the turn is never rejected
    retroactively, and the omission is named in the conversation. *)
val degrade_image_messages
  :  supports_image_input:bool
  -> 'source Types.message_with list
  -> 'source Types.message_with list * int

(** The visible text block an audio block is replaced with when the model does
    not declare [supports_audio_input]. Names the media type so the omission is
    legible to the model and, through it, the user — the degrade is not
    silent. *)
val audio_omitted_placeholder : media_type:string -> 'source Types.content_block_with

(** [degrade_audio_messages ~supports_audio_input messages] rewrites every
    [Audio] — including audio nested in ToolResult [content_blocks], where
    [Tool_result_projection.media_parts] reads them from — into
    {!audio_omitted_placeholder} when [supports_audio_input] is false, and
    leaves the history untouched when it is true. Returns the rewritten
    history and the number of audio blocks degraded.

    Same agent-core boundary as {!degrade_image_messages}: the audio never
    rides the wire of a model that cannot read it, the turn is never rejected
    retroactively, and the omission is named in the conversation. *)
val degrade_audio_messages
  :  supports_audio_input:bool
  -> 'source Types.message_with list
  -> 'source Types.message_with list * int

(** {2 Content block JSON conversion} *)

val content_block_to_json : Types.content_block -> Yojson.Safe.t

(** The members {!content_block_to_json} writes for a [ToolResult] without
    [content_blocks], as a list so callers can extend the object without
    checking that it is one. *)
val tool_result_wire_fields :
  tool_use_id:string ->
  content:string ->
  outcome:Types.tool_result_outcome ->
  (string * Yojson.Safe.t) list

(** The same fields with a structured [content] array. The caller encodes each
    block using its own media representation. *)
val tool_result_wire_fields_of_blocks :
  tool_use_id:string ->
  outcome:Types.tool_result_outcome ->
  Yojson.Safe.t list ->
  (string * Yojson.Safe.t) list

type content_block_decode_error =
  | Missing_content_block_type
  | Unsupported_content_block_type of string
  | Missing_content_block_field of
      { block_type : string
      ; field : string
      }
  | Unsupported_media_source_kind of
      { block_type : string
      ; source_type : string
      }

val content_block_decode_error_to_string : content_block_decode_error -> string

val content_block_of_json_result
  :  ?parse_tool_result_json:bool
  -> Yojson.Safe.t
  -> (Types.content_block, content_block_decode_error) result

val content_block_of_json
  :  ?parse_tool_result_json:bool
  -> Yojson.Safe.t
  -> Types.content_block option

(* Internal metadata is retained while projecting an immediate ToolResult plus
   plain User follow-up into one provider user turn; metadata is not wire
   content. *)
val merge_tool_result_followup_user_messages_with_source_indices
  :  Types.message list -> (Types.message * int list) list
(** The same merge, with the ordered occurrence indices that supply each
    output row's header or blocks. An empty merged follow-up can carry
    metadata but contributes neither. Repeated identical input records keep
    distinct coordinates. *)

val merge_tool_result_followup_user_messages : Types.message list -> Types.message list
val message_to_json : Types.message -> Yojson.Safe.t
val kimi_message_to_json : Types.message -> Yojson.Safe.t

(** {2 Image media-type helpers} *)

(** Map a known image format token or MIME string (["png"], ["jpeg"], ["jpg"],
    ["webp"], ["gif"], or their ["image/*"] forms) to its canonical MIME type.
    Returns [None] for unknown or non-raster formats (no catch-all fallback). *)
val image_mime_of_format_opt : string -> string option

(** Decode only the leading header bytes of a base64 payload and run
    {!Image_format.of_bytes}. Returns [None] on invalid base64 or
    unrecognized headers without copying the full image. *)
val sniff_image_mime_of_base64 : string -> string option

(** Resolve the canonical MIME type for a provider-generated image payload.
    When [format_hint] is supplied and non-blank, it must match a supported
    format or be confirmed by {!sniff_image_mime_of_base64}; unrecognized
    explicit formats fail closed with [Error]. When [format_hint] is omitted,
    magic bytes are sniffed first before defaulting to ["image/png"]. *)
val resolve_image_output_media_type
  :  ?format_hint:string
  -> ?base64_data:string
  -> unit
  -> (string, string) result

(** Non-empty RFC media-type sentinel (["application/octet-stream"]) used when
    a wire carrier requires a non-blank [media_type] string (such as
    {!Types.Image}) but the provider omitted an explicit MIME declaration. *)
val unknown_media_type : string

(** Return [Some trimmed] when [media_type] is non-blank and not
    {!unknown_media_type}, otherwise [None]. Lets downstream stores treat
    unknown media types as undeclared so magic-byte sniffing decides without
    false mismatch errors. *)
val declared_media_type_opt : string -> string option

(** Infer an image MIME type from an explicit file extension on an HTTP(S) URL
    path (ignoring query strings and fragments). Returns [None] when the URL
    has no recognized image extension instead of guessing ["image/png"]. *)
val infer_image_mime_of_url_opt : string -> string option

(** {2 TLS} *)

type https_init_error =
  | Ca_certs_unavailable of string
  | Tls_config_unavailable of string

val https_init_error_to_string : https_init_error -> string

(** Process-wide cached TLS client configuration.

    [Ca_certs.authenticator ()] loads the system trust store on every
    call: on macOS it spawns one [security find-certificate] subprocess
    per keychain and parses the resulting multi-hundred-KB PEM dump
    (X509 decode + fingerprints for the whole anchor set); on Linux it
    scans the certificate directories. The first successful result is
    cached for the process lifetime and reused by every subsequent
    connection. Certificate validity is still checked against the
    current time at each handshake (the authenticator captures a clock
    closure, not a timestamp). Errors are not cached: a failed load is
    retried on the next call. *)
val tls_client_config : unit -> (Tls.Config.client, https_init_error) result

type certificate_check_runner = (unit -> X509.Validation.r) -> X509.Validation.r

(** Where {!tls_client_config} checks a peer's certificate chain. The check is
    signature arithmetic, 0.2 to 5 ms of it, in the middle of the handshake;
    until a host installs a runner it runs on the fiber that opens the
    connection.

    The runner may run the check on another domain and wait for it. The check
    reads only the chain, the trust anchors and the clock. No other fiber holds
    the connection yet, and this client refuses renegotiation, so a handshake
    is the only time it is called. The last install wins. *)
val install_certificate_check_runner : certificate_check_runner -> unit

(** The name a TLS peer's certificate is checked against: a URL host is
    either an address, checked against the certificate's iPAddress names,
    or a host name, sent as SNI and checked against its dNSName names. *)
type tls_peer =
  | Peer_host of [ `host ] Domain_name.t
  | Peer_ip of Ipaddr.t

val tls_peer_of_host : string -> (tls_peer, string) result
(** [tls_peer_of_host host] reads a URL host as an address first and a host
    name second; a host that is neither is [Error] with the parser's reason.
    There is no third answer: this client never opens a TLS session with no
    name for the authenticator to check. *)

(** [make_https_result ?tls_config ()] is the function that starts a TLS
    session on a connected socket. It uses [tls_config] when given, and
    {!tls_client_config} otherwise. A given configuration decides which
    certificates are trusted, so a caller that passes one owns that decision;
    the handshake still draws from the process's default random generator,
    which this installs the same way for both. *)
val make_https_result
  :  ?tls_config:Tls.Config.client
  -> unit
  -> ( tls_peer -> [> `Close | `Flow | `R | `Shutdown | `W ] Eio.Resource.t -> Tls_eio.t
       , https_init_error )
       result
