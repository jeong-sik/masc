(** What one chat stream has sent so far, and how each thing it sends changes
    that. Nothing here knows which Keeper the stream belongs to or who may
    write to it: {!Fleet_chat_stream} decides that. *)

open Masc_tui_protocol

type t = Fleet_state.chat_stream_buffer

val fresh : from_observer:bool -> operation_id:string option -> request_id:string -> t

(** {1 Reading} *)

val current_model_content : t -> Wire_chat_stream.model_content_channel option

val current_tool : t -> Fleet_state.active_tool_call option
(** The newest tool that still waits. One whose block closed gives way to text
    or thinking that arrives after it. *)

val belongs_to : operation_id:string -> t -> bool
(** The buffer was opened for the operation, or by its request. *)

val is_batch_sibling : operation_id:string -> t -> bool
(** The operation runs in the same batch as the buffer's. *)

(** {1 Frame positions} *)

val max_seen_positions : int
(** How many positions a buffer remembers. The oldest are forgotten first. *)

val saw : Chat_frame_position.t option -> t -> bool

val see : Chat_frame_position.t option -> t -> t

(** {1 The run} *)

val name_operation : string option -> t -> t
(** [None] keeps the name the buffer has. *)

val accept : Keeper_chat_operation.State_name.t -> t -> t
val start_run : t -> t

val start_attempt : runtime_id:string option -> attempt_index:int option -> t -> t
(** A provider attempt writes its reply again from the start. *)

val settle : t -> t
(** The operation is over, and no later frame opens the buffer again. *)

val end_turn : turn_ref:string option -> reply:string option -> t -> t
val fail : string -> t -> t

val suspend : t -> t
(** The connection is gone, and the operation may still run. *)

val resume : operation_id:string -> t -> t
(** The observer goes on with a buffer that {!suspend} left. *)

(** {1 What the model sends} *)

val start_response : content_generation:int -> stream_scope:int -> t -> t
val stop_response : Wire_chat_journal.response_owner -> t -> t
val note_content : Wire_chat_stream.model_content_activity -> t -> t

val append_text : owner:Wire_chat_journal.text_owner -> string -> t -> t option
(** [None] rejects the whole frame, including its operation id, if a newer
    response replaced this one. The same applies to thinking. *)

val append_thinking : owner:Wire_chat_journal.response_owner -> string -> t -> t option
val replace_thinking : owner:Wire_chat_journal.response_owner -> string -> t -> t option

val take_reply :
  reply:string -> turn_ref:string option -> turn_outcome:string option -> t -> t
(** The whole reply as the server keeps it, before the turn ends. *)

val attach : Wire_chat_history.retained_image -> t -> t
(** A file the buffer already holds is not added again. *)

(** {1 Tools} *)

val start_tool :
  tool_use_id:string ->
  provider_tool_call_id:string option ->
  stream_scope:int option ->
  tool_name:string ->
  args_preview:string option ->
  t ->
  t option
(** [None] rejects a tool start from an earlier response scope. *)

val take_arguments : tool_use_id:string -> Wire_chat_stream.tool_arguments -> t -> t

val close_tool : tool_use_id:string -> t -> t
(** The model finished asking for the tool. Its result has not arrived. *)

val finish_tool :
  tool_use_id:string ->
  tool_name:string option ->
  execution_id:string option ->
  ok:bool option ->
  output_preview:string option ->
  t ->
  t

val label_tool :
  tool_use_id:string -> tool_name:string option -> label:string -> t -> t

val label_approval :
  tool_use_id:string -> tool_name:string option -> label:string -> t -> t
(** As {!label_tool}, but the event may name the call by its provider's id, or
    by an id the buffer never saw. Then the first open tool of that name takes
    the label, or the first that awaits approval when no name came. *)

(** {1 Notices} *)

val note_retry :
  runtime_id:string option ->
  attempt:int ->
  max_retries:int ->
  retry_delay_ms:int ->
  error_status:int option ->
  t ->
  t

val note_checkpoint : string -> t -> t
val warn : kind:string -> reason:string option -> t -> t

val quarantine_tool :
  tool_use_id:string -> kind:string -> reason:string option -> t -> t

val note_external_effect : t -> t

val note_batch_member : member_id:string -> execution_id:string -> t -> t
(** Remembers which execution a member of the batch runs in. *)

val bind : member_id:string -> execution_id:string -> t -> t
(** As {!note_batch_member}, for the member that this buffer shows. *)
