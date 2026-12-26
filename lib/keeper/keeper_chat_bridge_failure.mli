(** What a failure does to a response.

    A tool call that will get no result loses its row, and an error names it. A
    failure with no such call is reported once, by itself. *)

val poison :
  ?diagnostic:Keeper_chat_events.keeper_chat_event ->
  Keeper_chat_bridge_state.t ->
  kind:Keeper_chat_events.stream_protocol_error_kind ->
  reason:string ->
  Keeper_chat_bridge_state.step
(** End the response: its later events are dropped, and the model blocks a
    reader was told about end here. This is an activity boundary, and neither
    the provider's [MessageStop] nor the end of a Keeper turn. [diagnostic]
    stands in for the error reported when no call lost its row. *)

val cut_calls :
  Keeper_chat_bridge_state.t -> selected:(int -> bool) -> Keeper_chat_bridge_state.step
(** Withdraw unfinished calls by block index without ending their siblings
    or closing the response. A call with a result keeps its row. *)

val cut : Keeper_chat_bridge_state.t -> reason:string -> Keeper_chat_bridge_state.step
(** The provider stopped early. Only the calls are lost: what it streamed stays,
    and the response may still close. *)

val abandon : Keeper_chat_bridge_state.t -> Keeper_chat_bridge_state.step
(** What an attempt that is being replaced still owes the record. A call without
    a result is superseded. With none of those, a stream that was open and never
    stopped is reported here: {!fail_stream} reads only the last attempt of a
    turn, and the state it would read is reset at this boundary. An attempt that
    reported its own failure, cut or poisoned, has been diagnosed once. *)

val fail_stream :
  Keeper_chat_bridge_state.t -> reason:string -> Keeper_chat_bridge_state.step
(** The Completion path calls this when the last attempt ended in error, and the
    cancellation path when the stream was cancelled. An attempt that already
    reported its own failure has been diagnosed once. Of the rest, an incomplete
    stream is reported only for a stream that was open: a turn also fails with
    none open, and then no stream ended early. A call that will get no result
    loses its row either way. *)
