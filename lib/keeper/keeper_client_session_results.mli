(** Which unread tool results the client's own conversation already holds.

    A turn the owner stops leaves its results in the outbox
    ({!Keeper_client_tool_outbox}), because only a completed turn acknowledges
    them. The client's conversation goes on in the next turn, and it holds
    those results already. This records which ones, by conversation, so a turn
    that resumes that conversation neither sends them again nor waits for a
    completed turn to clear them. A turn that opens another conversation reads
    all of them, as before
    (RFC retained-tool-results-wait-and-resend §5.5).

    A conversation holds a result once the model has begun a response after the
    client took it. A result sent later than that may have died with the
    client, so it is not recorded and goes out again.

    The record is one file per Keeper and names one conversation. Without it,
    or when it cannot be read, every unread result is sent. *)

val held_by :
  base_path:string -> keeper_name:string -> session_id:string -> (string list, string) result
(** The receipts recorded for that conversation; none when the record names
    another one or there is no record. *)

type turn
(** What the running turn's conversation has taken in. *)

val start :
  sw:Eio.Switch.t ->
  base_path:string ->
  keeper_name:string ->
  keeper_turn_id:int option ->
  Keeper_client_tool_outbox.attempt_results ->
  turn
(** [sw] is the turn's own scope. The held results are cleared in it, beside
    the turn; what is left when it ends waits for the next time. *)

val model_answered : turn -> unit
(** The model began to answer in this conversation, so the conversation was
    resumed and has taken the turn's request. The first call clears the
    results it held from before. *)

val unread : turn -> Keeper_client_tool_outbox.snapshot list
(** The results a completed turn has to acknowledge: those its request carried,
    and the held ones that are not cleared yet. *)

val recording_owner_stop :
  turn ->
  session_id:(unit -> string option) ->
  read:(unit -> Keeper_client_tool_outbox.snapshot option) ->
  (unit -> 'a) ->
  'a
(** Runs the turn. When the owner stops it after the model answered, records
    the results its conversation holds before the exception goes on: those of
    {!unread}, and [read], the turn's own results that the conversation has
    taken in. [session_id] is the conversation the client keeps, or [None]
    when it keeps none. A record that cannot be written is logged. *)
