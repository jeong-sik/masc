type frame = { id : string option; data : string }
type decoder
val create_decoder : unit -> decoder

exception Frame_too_large
val create_bounded_decoder : max_frame_bytes:int -> decoder
(** As {!create_decoder}, with a positive bound on one frame, including
    fields, comments and the terminating empty line. CRLF counts as one
    newline. All read functions raise [Frame_too_large] if the frame
    exceeds the bound, even when no newline has arrived. Discard the
    decoder on failure. *)

val iter : decoder -> on_frame:(frame -> unit) -> string -> unit
(** Dispatch each completed frame before reading subsequent bytes.
    A later oversized frame cannot swallow an earlier delivery. Do not
    re-enter the same decoder from [on_frame]. *)

val feed : decoder -> string -> frame list
(** Complete events from arbitrary byte chunks. Supports LF/CRLF/CR, an initial
    BOM, and joined data fields. Unterminated EOF events are not emitted.
    [id] is the explicit field of this frame, not a persisted reconnect cursor. *)

val feed_named : decoder -> string -> (string option * frame) list
(** Like [feed], retaining the explicit SSE [event] field of each complete frame. *)

val data_payload_line : string -> string option
(** Read one SSE data field, stripping one optional space after the colon and
    a trailing CR. Bare [data] is an empty field; other fields are ignored. *)

val data_payloads_of_stream : string -> string list
(** Payloads of complete blank-line-terminated events in a buffered UTF-8
    stream. Joins data fields with LF, accepts LF/CRLF/CR and an initial BOM,
    and discards an unterminated event at EOF. Event/id/retry fields are not
    projected by this payload-only reader. *)

(** Canonical Server-Sent Events wire framing. *)

val retry_frame : milliseconds:int -> string
(** A reconnect delay directive without an event or replay position. *)

val format_event : ?id:int -> ?event_type:string -> string -> string
(** Frame a text payload. Each logical payload line receives its own [data:]
    field; optional replay identity and event type precede the payload. *)

val format_event_yojson :
  ?id:int -> ?event_type:string -> Yojson.Safe.t -> string
(** Frame JSON without allocating an intermediate serialized JSON string. *)

val format_chat_frame : ?position:Chat_frame_position.t -> string -> string
(** {!format_event} for a Keeper chat frame: the [id] field is the frame's
    position ({!Chat_frame_position.to_sse_id}). A frame without a position
    has no [id] field. *)

val format_chat_frame_yojson : ?position:Chat_frame_position.t -> Yojson.Safe.t -> string
(** {!format_chat_frame} of a JSON value, as {!format_event_yojson}. *)

val keeper_turn_observation_key : interrupt_token:string -> string
(** Correlates an observed preview with an already-read Owner slot without
    transmitting the interrupt token on the observer stream. *)

(** A JSON value with its compact encoding. Encoding a large value is most of
    the cost of broadcasting it, so a caller can encode once, off its fiber,
    and hand the result on. Only {!encode_json} and {!encoded_object} make one,
    so [text] is always the encoding of [json]. *)
type encoded_json = private
  { json : Yojson.Safe.t
  ; text : string  (** Compact JSON; it holds no line break. *)
  }

val encode_json : Yojson.Safe.t -> encoded_json

val encoded_object : (string * encoded_json) list -> encoded_json
(** The object of these fields. Its text joins the fields' texts without
    encoding them again, and is the same bytes {!encode_json} writes for the
    whole object. *)

val format_event_encoded : ?id:int -> ?event_type:string -> encoded_json -> string
(** {!format_event_yojson} of [encoded.json], written from [encoded.text]. *)

type observer_cursor = { instance_id : string; event_id : int }
type observer_reset = Instance_changed | Unscoped_cursor | Cursor_ahead
type observer_replay =
  | Fresh
  | Resumed  (** No event after the cursor left the retained window. *)
  | Resumed_after_gap of { missed_through : int }
      (** The window dropped events up to [missed_through], past the cursor.
          The replay holds what is left after it. *)
  | Reset of observer_reset
type observer_handshake = { instance_id : string; replay : observer_replay }
(** [instance_id] is a nonempty HTTP token. The server changes it when its
    process or the observer's workspace scope changes. *)

type observer_identity = { version : string; binary_commit : string option }
(** A ready server's build fields from the same scoped Observer response. *)

val instance_header : string
(** Header carrying the process and workspace generation of an observer. *)

val observer_replay_header_names : string list
(** Response headers a browser reads to validate observer replay. *)

val observer_identity_headers : observer_identity -> (string * string) list
(** Encode only valid header tokens. An invalid value advertises no identity. *)

val decode_observer_identity :
  (string * string) list -> (observer_identity option, string) result
(** [None] means unadvertised. Partial, duplicate or unsafe headers are an error.
    Authority also requires a validated replay handshake and workspace receipt. *)

val observer_cursor_headers : observer_cursor option -> (string * string) list
(** Send a numeric cursor only with the observer instance that delivered it. *)

val negotiate_observer :
  instance_id:string ->
  current_event_id:int ->
  headers:(string * string) list ->
  last_event_id:int option ->
  observer_handshake * int option
(** The returned cursor is the only cursor suitable for both registration and
    replay. A cursor from another or unspecified instance, or ahead of the
    current process counter, is discarded before either path can suppress
    new events. [Fresh] and [Reset] start live only.
    Repeated instance headers are unscoped even when their values agree.
    [Resumed] reads the retained replay window; whether events after the
    cursor expired from it is known only after the replay is read, and
    {!observer_after_replay} records it. *)

val observer_after_replay :
  observer_handshake -> missed_through:int option -> observer_handshake
(** A [Resumed] handshake becomes [Resumed_after_gap] when the replay found
    events dropped past the cursor. Any other handshake is unchanged. *)

val observer_response_headers : observer_handshake -> (string * string) list

val decode_observer_response :
  (string * string) list -> (observer_handshake, string) result
(** A successful observer response identifies its instance and replay outcome. *)

type observer_validation_error =
  | Retry_without_cursor of observer_cursor * string
  | Invalid_observer_response of string

val validate_observer_response :
  cursor:observer_cursor option -> (string * string) list ->
  (observer_handshake, observer_validation_error) result
(** Validate response metadata against the cursor actually requested.
    A resumed stream must name that cursor's instance and a gap must pass it.
    Fresh and reset responses must also be consistent with the request. Missing,
    malformed, or unscoped replay metadata rejects the current stream and asks
    the caller to discard only the named cursor before retrying. A fresh
    subscription after discarding a cursor needs a snapshot. *)
