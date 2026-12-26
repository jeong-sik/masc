(** The answer a request already has in its Keeper's transcript.

    A turn stores its answer before its runner returns, so a server that stops
    in between leaves an answered operation Running. The answer row is the
    record that the request was answered. *)

val hand_over :
  base_path:string -> keeper_name:string -> Keeper_chat_operation.t list -> string option
(** The outcome reference of the answer that [keeper_name] stored for a batch,
    whose first operation is the one that ran. Call it once no fiber of that
    turn is left: a turn that still runs can store its answer after this
    looked.

    When another Keeper asked, the answer is in that Keeper's queue before this
    returns, once, however often this is called.

    [None] when the transcript holds no answer, and after an error in the log
    when the transcript cannot be read or the asking Keeper cannot be told.
    [None] also when the row is not the delivery: an answer for Discord, Slack,
    Telegram or iMessage is stored before it is sent, and the operation's own
    record says how far that send came ({!Keeper_chat_answer_send}); an unrouted
    one is never sent. Raises only the cancellation
    of the calling fiber. *)
