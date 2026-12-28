(** The text of a Discord message: redacted, within Discord's limit, and with
    the tool trail whole.

    The tool trail block rides whole on the reply, and the text gives way to
    it: a live draft cuts its text short, and a final reply splits only its
    text. A split that ran through the trail's fence started the next message
    with half a row and an unopened fence (#57193). A preview keeps only
    whole graphemes. A final answer splits a grapheme only if it could
    not fit by itself in a message. *)

val live : Keeper_chat_reply_draft.t -> trail:string option -> string * bool
(** The body of a live draft, and whether a reader sees words of the reply in
    it. The last word is held back until it is complete, so that a part of a
    secret is not shown before the redactor can see all of it, and an
    unfinished chart until its fence closes. *)

val final_parts : text:string -> trail:string option -> string list * string option
(** The answer in chunks and an optional supplementary message. The fenced
    [trail] joins the last chunk when it fits and stays separate otherwise: a
    trail carried separately is supplementary, and losing it should not retract
    a receipt for the entire answer. *)

val send_chunks :
  post:(content:string -> (unit, Discord_rest_client.error) result) ->
  string ->
  (unit, Discord_rest_client.error) result
(** Post a text of any length in order, up to the first failure. *)
