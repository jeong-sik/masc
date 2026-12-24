(** MCP Protocol Utilities — JSON-RPC types, protocol-version negotiation,
    and HTTP content negotiation for the Streamable HTTP transport.

    This module is the SSOT for {b JSON-RPC core} (request/response types,
    builders, validators), {b protocol version} (supported set, validation,
    normalization), and {b HTTP negotiation} (delegates parsing to
    {!Mcp_protocol.Http_negotiation} from the SDK; layers MASC's
    Streamable HTTP Accept classification). *)

(** {1 JSON-RPC Core Types} *)

type jsonrpc_request = {
  jsonrpc : string;
  id : Yojson.Safe.t option; [@default None]
  method_ : string;
  params : Yojson.Safe.t option; [@default None]
} [@@deriving yojson { strict = false }]
(** JSON-RPC 2.0 request. [id = None] denotes an absent ID (a notification);
    explicit JSON null remains [Some `Null] for both [id] and [params] so
    admission can distinguish it from omission. The [method_] field maps to
    JSON ["method"]. *)

type request_id
(** Exact MCP request identity. Integer ids retain their canonical JSON
    lexeme so callers never round-trip through a binary float. *)

type request_id_error =
  | Null_request_id
  | Non_lossless_number
  | Invalid_integer_lexeme of string
  | Invalid_request_id_kind

val request_id_of_yojson :
  Yojson.Safe.t -> (request_id, request_id_error) result
(** Parses the MCP request-id contract: string or integer only. [`Float _]
    is rejected even when mathematically integral because Yojson has already
    discarded the producer's exact decimal lexeme. *)

val request_id_to_yojson : request_id -> Yojson.Safe.t
(** Lossless wire projection of a typed request id. *)

val request_id_equal : request_id -> request_id -> bool

val request_id_error_to_string : request_id_error -> string

val has_field : string -> Yojson.Safe.t -> bool
(** [has_field key json] is [true] when [json] is an [`Assoc] containing [key]. *)

val is_jsonrpc_v2 : Yojson.Safe.t -> bool
(** Returns [true] iff [json] has a top-level field [jsonrpc = "2.0"]. *)

val has_unique_jsonrpc_fields : Yojson.Safe.t -> bool
(** The JSON-RPC envelope fields used for admission must not be duplicated. *)

val is_jsonrpc_response : Yojson.Safe.t -> bool
(** Recognizes an [`Assoc] with [jsonrpc = "2.0"], an [id], either
    [result] or [error], and no [method] — i.e. a JSON-RPC response. *)

val is_notification : jsonrpc_request -> bool
(** A request is a notification iff its [id] is [None]. *)

val get_id : jsonrpc_request -> Yojson.Safe.t
(** Returns the request id, defaulting to [`Null] for notifications. *)

val is_valid_request_id : Yojson.Safe.t -> bool
(** MCP requests admit string or integer ids. Null and floating-point ids are
    rejected, as required by the MCP request contract. *)

val initialize_protocol_version : Yojson.Safe.t option -> (string, string) result
(** Checks that [params] for the MCP [initialize] method contain
    [protocolVersion : string], [clientInfo : { name; version }], and
    [capabilities] objects, and returns the requested [protocolVersion].
    Whether that version is supported is {!validate_protocol_version}'s
    question. Returns a human-readable error string on missing or
    wrong-typed fields. *)

(** {1 subscriptions/listen (2026-07-28)} *)

type subscription_filter =
  { tools_list_changed : bool
  ; prompts_list_changed : bool
  ; resources_list_changed : bool
  ; resource_subscriptions : string list
  }
(** The notification types one [subscriptions/listen] request asked for. A
    record of the four the specification defines rather than a list of strings:
    an unrecognised key in the request cannot become a subscription, and a type
    added later is a compile error at every match instead of a silent no-op.

    The server {b MUST NOT} send a type the client did not request. *)

val empty_subscription_filter : subscription_filter
(** Subscribed to nothing. What an absent [notifications] object means. *)

val subscription_filter_of_params : Yojson.Safe.t option -> subscription_filter
(** Reads [params.notifications]. Every field is optional and omitting one is
    "equivalent to not subscribing to that notification type", so a missing
    object is {!empty_subscription_filter} rather than an error. *)

val validate_subscription_filter_params :
  Yojson.Safe.t option -> (subscription_filter, string) result
(** Strict wire admission for [subscriptions/listen]. The [notifications]
    object is required; known fields must be unique and have their specified
    types. Unknown extension fields are ignored. *)

val subscription_filter_to_json : subscription_filter -> Yojson.Safe.t
(** The subset the server agreed to honour, for the acknowledgement. A type
    that was not asked for is {b absent} rather than [false], matching "types
    the server does not support are omitted". *)

val subscription_acknowledged : string
(** Method of the first notification on every accepted listen stream. *)

val max_subscription_uri_bytes : int
val max_subscriptions_per_session : int
(** MASC's per-resource and per-session limits for explicit URI selection. *)

val subscription_id_meta_key : string
(** ["io.modelcontextprotocol/subscriptionId"] — the [_meta] key every message
    on a subscription stream carries, whose value is the JSON-RPC id of the
    [subscriptions/listen] request that opened it. *)

val tag_notification_with_subscription :
  subscription_id:Yojson.Safe.t -> Yojson.Safe.t -> Yojson.Safe.t
(** Adds {!subscription_id_meta_key} to a notification's [params._meta],
    creating [params] or [_meta] if absent and leaving an id already present
    alone. On stdio one channel carries every subscription, so a client
    {b MUST} use this field to demultiplex. *)

(** {1 JSON-RPC Response Builders} *)

val server_info_meta_key : string
(** ["io.modelcontextprotocol/serverInfo"] — the reserved [_meta] key a server
    identifies itself under on every result (2026-07-28 basic/index,
    per-response protocol fields). *)

val server_info_meta_value : Yojson.Safe.t
(** This server's [Implementation]: name, title, and version, the last from
    {!Build_version}. Sole owner of those three — {!Mcp_server.server_info}
    extends this rather than restating them, so the handshake identity and the
    per-result identity cannot drift.

    Self-reported and unverified by the protocol: the spec has it used for
    display, logging, and debugging, never for a behavioural or security
    decision. *)

val make_response : id:Yojson.Safe.t -> Yojson.Safe.t -> Yojson.Safe.t
(** [make_response ~id result] builds [{jsonrpc:"2.0", id, result}].

    When [result] is an object without a [resultType] member, ["complete"]
    is inserted (SEP-2322, protocol revision 2026-07-28).  A [result] that
    already carries [resultType] is passed through unchanged, so a handler
    can answer ["input_required"] for a Multi Round-Trip turn. *)

val make_error :
  ?data:Yojson.Safe.t ->
  id:Yojson.Safe.t ->
  int ->
  string ->
  Yojson.Safe.t
(** [make_error ?data ~id code message] builds the JSON-RPC error
    envelope. [data] is appended to the [error] object when provided. *)

val jsonrpc_notification : ?params:Yojson.Safe.t -> string -> Yojson.Safe.t
(** [jsonrpc_notification ?params method_name] builds an id-less
    [{jsonrpc:"2.0", method, params?}] notification. *)

val encode_header_value : string -> string
(** Encode an MCP name or parameter value for an HTTP header, using the
    2026-07-28 Base64 sentinel when the value is not safe as plain ASCII or
    already has the sentinel shape. *)

val decode_header_value : string -> (string, string) result
(** Decode and validate an MCP name or parameter header value. Malformed
    Base64, unsafe plain header values and non-UTF-8 decoded bytes are errors. *)

(** {1 HTTP Content Negotiation} *)

module Http_negotiation : sig
  (** MASC-specific accept classification.

      [Streamable] — Accept header advertises both [application/json] and
      [text/event-stream] (the spec-compliant mode).

      [Rejected] — neither mode applies. *)
  type accept_mode =
    | Streamable
    | Rejected

  val sse_content_type : string
  (** Re-export of {!Mcp_protocol.Http_negotiation.sse_content_type}. *)

  val json_content_type : string
  (** Re-export of {!Mcp_protocol.Http_negotiation.json_content_type}. *)

  val accepts_sse_header : string option -> bool
  (** [true] iff the header advertises [text/event-stream]. *)

  val accepts_json : string option -> bool
  (** [true] iff the header advertises [application/json] or [*\/*]. *)

  val is_json_content_type : string option -> bool
  (** [true] iff the Content-Type value is exactly [application/json],
      allowing media-type parameters such as [charset]. Wildcards and
      comma-separated Accept-style lists are rejected. *)

  type response_media = Json | Event_stream

  val response_media : (string * string) list -> response_media option
  (** Classify a single Content-Type including its parameters. *)

  val accepts_streamable_mcp : string option -> bool
  (** [true] iff the header advertises both JSON and SSE
      (the Streamable HTTP transport requirement). *)

  val classify_mcp_accept : string option -> accept_mode
  (** Top-level classification: [Streamable] if both media types are
      advertised, else [Rejected]. *)
end

type http_reply =
  | No_reply of string
  | Conflicting_reply of string
  | Selected of Yojson.Safe.t

val select_http_reply :
  ?discovery_version:string -> id:Yojson.Safe.t -> headers:(string * string) list -> string -> http_reply
(** Distinguish a peer that did not answer the request from contradictory
    replies for the requested id. Discovery can use absence as a reason to
    try initialization. A conflicting reply cannot select a protocol.
    Supply [discovery_version] only for HTTP 400 on a discovery probe. A
    version rejection before the server read the id must name that version. *)

val decode_http_response :
  id:Yojson.Safe.t -> headers:(string * string) list -> string ->
  (Yojson.Safe.t, string) result
(** Decode a Streamable HTTP POST response according to Content-Type and
    select the unique JSON-RPC response for the request id. *)

(** {1 Protocol Version} *)

val protocol_version_2026_07_28 : string
(** Current stateless revision implemented by this module. *)

val supported_protocol_versions : string list
(** Published MCP revisions supported on the MASC transport. *)

val default_protocol_version : string
(** The session-based revision offered by [initialize]. *)

val is_supported_protocol_version : string -> bool
(** Membership test against {!supported_protocol_versions}. *)

val is_stateless_protocol_version : string -> bool
(** [true] for protocol revisions that do not use the initialize
    handshake or [Mcp-Session-Id] as protocol state. *)

val validate_protocol_version : string -> (string, string) result
(** [Ok v] if supported, otherwise [Error msg] listing the supported set. *)

val normalize_protocol_version : string -> string
(** Returns the input if supported, else {!default_protocol_version}. *)

val negotiate_initialize_version : string -> string
(** Return the requested session-based revision when supported, otherwise
    offer {!default_protocol_version}. *)

val protocol_version_from_params : Yojson.Safe.t option -> string
(** Extract [protocolVersion] from a JSON-RPC [params] object,
    falling back to {!default_protocol_version}. *)

val client_capabilities_meta_key : string
(** ["io.modelcontextprotocol/clientCapabilities"] — the second [_meta] field
    2026-07-28 marks required on every client request. A request missing a
    required field is malformed and answered with [-32602]. *)

val request_meta_has_object : string -> string -> bool
(** Whether the named per-request metadata field is a JSON object. *)

val protocol_version_meta_key : string
(** Fully qualified per-request [_meta] key used by the 2026-07-28
    stateless protocol: ["io.modelcontextprotocol/protocolVersion"]. *)

type request_protocol = Legacy_protocol | Stateless_protocol of string

type request_protocol_error =
  | Invalid_request_meta of string
  | Unsupported_request_version of string

val request_has_continuation_fields : Yojson.Safe.t option -> bool
(** Whether params contain [requestState] or [inputResponses], regardless of
    field values; the server decides whether it issued a resumable request. *)

val request_supports_form_elicitation : Yojson.Safe.t option -> bool
(** A declared [elicitation.form] object or the protocol's empty shorthand
    supports the form mode. URL-only or malformed declarations do not. *)

val request_declares_extension : string -> Yojson.Safe.t option -> bool
(** Whether the request's own client capabilities carry [extensions.<name>]
    as an object. A declaration on an earlier request does not count. *)

module Method : sig
  (** The closed vocabulary of JSON-RPC method names this server admits,
      dispatches or gates on, decoded once from the wire string. A name
      outside the vocabulary is [Unknown] carrying the raw word; the
      permission predicates below answer [false] for it, so a method this
      build does not know is never admitted by a set it was not named in.
      Adding a method here is a compile error at every predicate until
      each one judges it. *)

  type t =
    | Initialize
    | Notifications_cancelled
    | Notifications_initialized
    | Ping
    | Server_discover
    | Subscriptions_listen
    | Tools_call
    | Tools_list
    | Resources_list
    | Resources_read
    | Resources_subscribe
    | Resources_unsubscribe
    | Prompts_get
    | Prompts_list
    | Logging_set_level
    | Tasks_cancel
    | Tasks_get
    | Tasks_update
    | Skills_get
    | Skills_list
    | Unknown of string

  val of_string : string -> t
  val to_string : t -> string
  val removed_from_stateless_protocol : t -> bool
  (** Methods the stateless revision removed (initialize, the initialized
      notification, ping, resource subscriptions, setLevel). *)

  type continuation_kind =
    | Tools_call_continuation
    | Other_continuation
    | Not_continuation
  (** Whether a method may carry a resumable continuation at all. *)

  val continuation_kind : t -> continuation_kind

  val is_async_request : t -> bool
  (** Methods the stdio loop serves through its async request path. *)

  val is_seat_allowed : t -> bool
  (** Methods reachable through the seat door. *)

  val is_modern_only : t -> bool
  (** Methods that require stateless protocol metadata of themselves. *)
end

val classify_request_protocol :
  require_stateless:bool -> method_:string -> params:Yojson.Safe.t option ->
  (request_protocol, request_protocol_error) result
(** Classify a request using its own reserved metadata, without assuming that
    a prior modern request selected an era for later requests. A caller which
    has not established a legacy lifecycle can require stateless metadata.
    Modern-only methods require it independently. Required fields must occur
    exactly once and have their specified JSON types. *)

val protocol_version_from_request_meta_json : Yojson.Safe.t -> string option
(** Extract the per-request protocol version from
    [params._meta.io.modelcontextprotocol/protocolVersion]. Returns
    [None] for legacy initialize-only messages or malformed shapes. *)

val protocol_version_from_request_meta_body : string -> string option
(** Parses a JSON-RPC body and delegates to
    {!protocol_version_from_request_meta_json}. Returns [None] on
    malformed JSON. *)

val body_uses_stateless_protocol : string -> bool
(** [true] iff the JSON-RPC body declares a stateless protocol version
    in per-request [_meta]. *)

val protocol_version_from_body : string -> string option
(** Convenience: parses [body_str] as JSON then delegates to
    {!protocol_version_from_initialize_request_json}. Returns [None] on
    malformed JSON. *)
