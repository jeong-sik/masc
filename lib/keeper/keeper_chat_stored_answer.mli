(** What a Keeper's transcript holds in the place of a request's answer.

    A turn stores its answer before its runner returns, so a server that stops
    in between leaves an answered operation Running. The answer row is the
    record that the request was answered. *)

val visible_text : Keeper_chat_store.chat_message -> string option
(** Text of a stored assistant answer. Status rows and empty replies provide
    no answer, even if they occupy the terminal transcript slot. *)

val place :
  base_path:string ->
  keeper_name:string ->
  Keeper_chat_operation.t list ->
  Keeper_operation_runner.answer_place
(** For a batch of [keeper_name], whose first operation is the one that ran.
    Call it once no fiber of that turn is left: a turn that still runs can
    store its answer after this looked.

    An answer for the dashboard, a Gate client or another Keeper is given once
    it is in the transcript. One for Discord, Slack, Telegram or iMessage is
    stored before it is sent, no record says whether it went out, and an
    unrouted one is never sent: those are [Not_an_answer]. So is a transcript
    that does not read, which is logged as an error. Raises only the
    cancellation of the calling fiber. *)
