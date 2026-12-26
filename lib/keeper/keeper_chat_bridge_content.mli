(** The text and the reasoning of a response.

    A reader is told when the first words of a block arrive and when the block
    ends, apart from the words themselves: the reader-facing text drops block
    indices. A header alone does not establish activity, and a repeated or
    unknown stop says nothing. *)

val declared_channel : string -> Keeper_chat_events.model_content_channel option
(** Of a block header's content type. *)

val delta_channel :
  Agent_core.Types.content_delta -> Keeper_chat_events.model_content_channel option

val conflicts :
  Keeper_chat_bridge_state.t ->
  index:int ->
  channel:Keeper_chat_events.model_content_channel option ->
  bool
(** Whether the block already carries the other channel. *)

val has_ended : Keeper_chat_bridge_state.t -> int -> bool

val end_block :
  Keeper_chat_bridge_state.t -> scope:int -> index:int -> Keeper_chat_bridge_state.step

val open_ends : Keeper_chat_bridge_state.t -> Keeper_chat_events.keeper_chat_event list
(** The ends of the blocks that the response left open. *)

val end_all : Keeper_chat_bridge_state.t -> Keeper_chat_bridge_state.t

(** {1 Deltas} *)

val text :
  Keeper_chat_bridge_state.t ->
  redact_text:(string -> string) ->
  scope:int ->
  index:int ->
  string ->
  Keeper_chat_bridge_state.step

val thinking :
  Keeper_chat_bridge_state.t ->
  redact_text:(string -> string) ->
  scope:int ->
  index:int ->
  delta:string ->
  string ->
  Keeper_chat_bridge_state.step
(** [delta] names the kind of the provider's delta in an error. *)

val thinking_snapshot :
  Keeper_chat_bridge_state.t ->
  redact_text:(string -> string) ->
  scope:int ->
  index:int ->
  string ->
  Keeper_chat_bridge_state.step

val opaque_reasoning :
  Keeper_chat_bridge_state.t ->
  scope:int ->
  index:int ->
  delta:string ->
  Keeper_chat_events.keeper_chat_event list ->
  Keeper_chat_bridge_state.step
(** Reasoning a reader cannot see: its block is taken, and only these events
    tell of it. *)
