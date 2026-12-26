(** Which chat stream buffer a Keeper has, and which chunks reach it. What a
    chunk changes in the buffer is {!Chat_stream_step}. *)

open Masc_tui_core
open Masc_tui_protocol

val apply_chat_history :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_chat_history.chat_history_page ->
  Fleet_state.t ->
  Fleet_state.t

val start_chat_stream : keeper:string -> request_id:string -> Fleet_state.t -> Fleet_state.t

val apply_chat_stream_chunk :
  ?allow_takeover:bool ->
  ?position:Chat_frame_position.t ->
  keeper:string ->
  request_id:string ->
  Wire_chat_stream.chat_stream_chunk ->
  Fleet_state.t ->
  Fleet_state.t
(** Strictly enforces [request_id] ownership on [chat_streams[keeper]]:
    late chunks/errors from a different [request_id] are dropped unless
    [allow_takeover = true] and either the prior buffer is inactive or the chunk
    signals explicit execution start ([Chunk_run_started] /
    [Chunk_accepted { state = Running }]). When [position] is present, records it in
    [seen_positions] (and drops already-seen duplicates) so an observer takeover
    after transport disconnect will not replay earlier deltas. *)

val apply_observer_chat_stream_chunk :
  keeper:string ->
  operation_id:string ->
  position:Chat_frame_position.t option ->
  Wire_chat_stream.chat_stream_chunk ->
  Fleet_state.t ->
  Fleet_state.t
(** Apply an AG-UI chunk received over observer SSE
    ([keeper_chat_operation_event]) into [chat_streams[keeper]]. Never
    overwrites or double-appends into an active direct [POST /chat/stream]
    buffer or a buffer whose [terminal_seen = true]. When a direct stream ended
    on transport EOF/error or epoch detach ([not active && not terminal_seen])
    for the same operation, hands off ownership to the observer while preserving
    accumulated content and [seen_positions] deduplication. Avoids spawning ghost
    buffers on lone terminal or ignored frames. *)

val clear_inactive_chat_stream_error : keeper:string -> Fleet_state.t -> Fleet_state.t

val finish_chat_stream :
  keeper:string -> request_id:string -> error:string option -> Fleet_state.t -> Fleet_state.t
(** Close a direct [POST /chat/stream] buffer on transport EOF/error without
    setting [terminal_seen = true], so observer SSE frames for a still-running
    operation can take over cleanly. No-op when the keeper's current buffer is
    already owned by the observer ([from_observer = true]). *)

val detach_chat_streams : Fleet_state.t -> Fleet_state.t
(** End every active stream buffer and keep what it received without setting
    [terminal_seen = true]. For a new epoch, whose guard drops the frames prior
    direct streams still send while allowing new-epoch observer SSE frames to
    resume an in-flight operation. *)

val chat_queue_for : keeper:string -> Fleet_state.t -> Fleet_state.chat_queue
val set_chat_queue :
  keeper:string -> Fleet_state.chat_queue -> Fleet_state.t -> Fleet_state.t

val queue_read_slot : Fleet_state.chat_queue -> unit Observed.t
(** The slot a queue read's transition starts from. The queue read holds no
    data, so a finished read counts as no answer ([Observed.without_value]).
    The slot is [Loading] from a
    read's first partial page, or from the run-next POST and its read-back,
    until the answer;
    the queue GETs the planner and the SSE handler send are not reserved.
    [Reply_chat_queue]'s guard drops pages of a read sent before the one the
    slot holds. *)
