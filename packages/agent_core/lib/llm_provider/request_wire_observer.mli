(** Caller-owned pre-dispatch serialization evidence for one provider request.

    AGENT_CORE invokes the observer after provider-specific serialization and every
    stream-field injection have completed and after the exact serialized-body
    admission check. This is pre-dispatch serialization evidence: it proves
    which bytes AGENT_CORE prepared at that boundary, but does not claim that a
    transport started or completed dispatch. The observation contains only
    structural identity, byte length, a SHA-256 digest and, for supported
    serializers, input message positions; the request body,
    prompts, tool arguments, headers, and credentials are never exposed.

    Observation is diagnostic and non-authoritative. Caller rejection or an
    ordinary callback exception is reported as typed failure evidence but does
    not rewrite the provider result. The body is the provider's to accept or
    refuse; nothing here measures it against a limit.

    @stability Evolving
    @since 0.229.1 *)

type phase = Pre_dispatch_serialization [@@deriving yojson, show]

(** Native Anthropic Messages row ancestry. Entry [n] lists zero-based
    occurrences from the serializer's input [messages] that formed
    [messages[n]] in this body. Multiple origins share a row after merges.
    An omitted occurrence has no serialized row. A carried row may have
    transformed or removed blocks. The top-level [system] and [tools]
    fields are outside these coordinates. *)
type message_rows =
  { input_message_count : int
  ; source_indices_by_wire_row : int list list
  }
[@@deriving yojson, show]

(** Chat Completions and GLM send a separate leading System row when
    [system_prefix] holds. Each subsequent row has one source occurrence
    in the input history of [history_length] messages. A Tool occurrence
    can contribute consecutive rows. An absent index has no row.
    These coordinates do not assert equality of individual blocks. *)
type chat_rows =
  { history_length : int
  ; system_prefix : bool
  ; source_by_row : int list
  }
[@@deriving yojson, show]

(** Grouped positions retain the original Messages JSON record. Chat
    positions use an object with a single [chat] field holding [chat_rows]. *)
type message_layout =
  | Grouped of message_rows
  | Chat of chat_rows
[@@deriving yojson, show]

(** Check the layout against the exact input roles. Repeated occurrences
    are valid only for a split Tool message in a Chat request. *)
val matches_history : message_layout -> http_codec:string -> roles:Types.role list -> bool

val references : message_layout -> int -> bool
(** Whether the given zero-based input message contributed to any row. *)

type observation =
  { phase : phase
  ; capture_id : string option
  ; provider : string
  ; model : string
  ; http_codec : string
  ; stream : bool
  ; body_bytes : int
  ; body_sha256 : string
  ; message_rows : message_layout option [@default None] [@opaque]
  }
[@@deriving yojson, show]

type rejection = { reason : string } [@@deriving yojson, show]

(** A synchronous offer into caller-owned observation state. Callers should
    keep the callback bounded because it runs before dispatch is attempted. *)
type try_observe = observation -> (unit, rejection) result

type failure_cause =
  | Observer_rejected of rejection
  | Observer_raised of
      { message : string
      ; backtrace : string
      }
[@@deriving yojson, show]

type failure =
  { observation : observation
  ; cause : failure_cause
  }
[@@deriving yojson, show]

(** Construct metadata for the exact [body]. *)
val observation
  :  capture_id:string option
  -> provider:string
  -> model:string
  -> http_codec:string
  -> stream:bool
  -> body:string
  -> observation

(** Offer one observation exactly once. Reserved exceptions propagate;
    rejection and ordinary exceptions become typed failure evidence. *)
val observe : try_observe -> observation -> (unit, failure) result

(** Offer the observation from a native HTTP request. The source-list identity
    can be checked during the callback without retaining the request input in
    the observation. *)
val observe_input
  :  messages:Types.message list
  -> try_observe
  -> observation
  -> (unit, failure) result

(** Check the live callback's exact source list and observation identities.
    This runs in the observer's Eio context. Equal content on another
    candidate cannot bind an archive to this request. *)
val matches_input : observation -> Types.message list -> bool
