(** What a provider stream has shown so far, for the live chat.

    One value holds the response being read and what outlives it: the tool calls
    that stopped, the rows a failure took and the calls that have a result.
    {!Keeper_chat_agent_core_stream_bridge} describes the whole. *)

type occurrence = Keeper_chat_events.tool_stream_occurrence

type call =
  { row : occurrence option  (** The row the live chat shows for it, if it has one. *)
  ; tool_call_id : string option
  }
(** A tool call as an error names it. *)

type tool =
  { occurrence : occurrence
  ; tool_call_id : string option
  ; name : string
  ; has_arguments : bool
        (** A start repeated before any argument is a replay. After one it is a
            second call at the same index. *)
  }

type media =
  { media_type : string
  ; chunks : Agent_core.Types.media_chunks
  ; encoded_bytes : int
  }
(** Media the model generates. It is stored once, when its block closes. *)

type non_tool =
  | Content of Keeper_chat_events.model_content_channel option
      (** Text or reasoning. [None] until a header or a delta says which. *)
  | Media of media
  | Broken_media  (** It grew past the limit. The rest of it is dropped. *)

type block =
  | Tool of tool
  | Broken_tool of call
      (** The block contradicted itself, or a failure took its call. *)
  | Native_tool of Keeper_chat_events.native_tool
      (** A built-in tool of an official client, still running. *)
  | Ended_native_tool of Keeper_chat_events.native_tool
  | Non_tool of non_tool

type content =
  { channel : Keeper_chat_events.model_content_channel
  ; ended : bool
  }
(** Model output that a reader was told about. *)

(** What the response may still do after a provider failure. *)
type disposition =
  | Live
  | Cut
      (** The provider reported an incomplete stream. The text and media it
          streamed stay deliverable, and the response may still close normally:
          the OpenAI Responses parser emits [StreamIncomplete] on
          [response.incomplete] and then the terminal [MessageDelta] and
          [MessageStop]. So its later events are not dropped, and
          {!Keeper_chat_bridge_failure.fail_stream} has nothing left to add. A
          response carries at most one such failure: Agent Core stops reading a
          stream once it has failed. *)
  | Poisoned  (** The failure invalidates the response: its later events are dropped. *)

type prelude =
  { id : string
  ; model : string
  ; usage : Agent_core.Types.api_usage option
  }
(** What [MessageStart] said. *)

module Blocks : Map.S with type key = int
(** By content block index. *)

type response =
  { scope : int option  (** [None] before the first event of an attempt. *)
  ; phase : Keeper_stream_phase.t
  ; disposition : disposition
  ; prelude : prelude option
  ; message_open : bool
  ; message_has_text : bool
  ; blocks : block Blocks.t
  ; content : content Blocks.t
  }
(** The provider response being read. All of it goes with its scope. *)

type finished_message =
  { scope : int
  ; had_text : bool
  }

type t =
  { generation : int
  ; response : response
  ; last_message : finished_message option  (** Of this attempt. *)
  ; finished_tools : tool list  (** Their blocks have stopped. *)
  ; quarantined : occurrence list
      (** Rows that a failure of the whole response took. A block that broke by
          itself is a [Broken_tool]. *)
  ; tools_with_result : occurrence list
  ; max_media_bytes : int
      (** Read once per stream. {!Keeper_chat_media_store.max_wire_bytes}
          resolves an env var on every call, so an operator edit landing
          mid-stream could refuse a payload that was already accepted (#24018). *)
  }

type step =
  { bridge_state : t
  ; chat_events : Keeper_chat_events.keeper_chat_event list
  }
(** The answer to one provider event. *)

val says : t -> Keeper_chat_events.keeper_chat_event list -> step
val silent : t -> step

(** {1 Scopes} *)

val empty : generation:int -> t

val is_reading : t -> scope:int -> bool

val enter : t -> scope:int -> t
(** The response at [scope]. Another one than before starts unread. *)

val next_attempt : t -> t
(** Forget the response and the last message. Calls and lost rows stay. *)

val response_id : t -> scope:int -> Keeper_chat_events.response_identity

val message_id : t -> string option
(** The provider's id of the message, when it gave one that is not blank. *)

(** {1 Blocks} *)

val block_at : t -> int -> block option
val set_block : t -> int -> block -> t
val occurrence_at : t -> scope:int -> int -> occurrence

val finish_tool : t -> int -> tool -> t
(** The block of this call stopped. Its index is empty again, but a later event
    there still meets the call ({!After_tool}). *)

type place =
  | Free
  | Held of block
  | After_tool of tool

val place_at : t -> scope:int -> int -> place
(** What an event at this index meets. *)

(** {1 Calls and their rows} *)

val call_of_tool : tool -> call
val call_of_native : Keeper_chat_events.native_tool -> call

val call_at : t -> scope:int -> int -> call option
(** The streamed tool call that holds or held this index. *)

val loses_row : t -> occurrence -> bool
(** Whether a broken stream takes the row of this call: only when the call has
    no result. *)

val is_quarantined : t -> occurrence -> bool

val tools_in_scope : t -> tool list
(** The calls of the response in block order, without the quarantined ones. *)

val tools_owed_a_result : t -> tool list
(** Those of {!tools_in_scope} that will get no result if the stream ends here. *)

(** {1 Protocol errors} *)

val protocol_error :
  ?index:int ->
  ?tool_call_id:string ->
  ?event_type:string ->
  ?reason:string ->
  ?raw_bytes:int ->
  Keeper_chat_events.stream_protocol_error_kind ->
  Keeper_chat_events.keeper_chat_event
(** An error that takes no row. *)

val call_error :
  t ->
  call ->
  index:int ->
  reason:string ->
  Keeper_chat_events.stream_protocol_error_kind ->
  Keeper_chat_events.keeper_chat_event
(** The one place that names a row in an error, which removes it for every
    reader. An error on a call whose row stays is reported without its name. *)

val break_call :
  t ->
  index:int ->
  call ->
  reason:string ->
  Keeper_chat_events.stream_protocol_error_kind ->
  step
(** The block at [index] contradicted itself, and [call] is the one it is held
    against. When that has a row, later events of the block are dropped: the
    first error stands. *)

val outside_tools :
  t -> scope:int -> index:int -> delta:string -> (non_tool option -> step) -> step
(** Hand on what a delta that is no tool input finds at [index]. At a tool's
    block it breaks the call instead. [delta] names its kind in the error. *)
