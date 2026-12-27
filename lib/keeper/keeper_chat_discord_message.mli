(** The one message that shows a run's draft and then holds its answer.

    The streaming POST, its retry, and the final POST after an unanswered one
    carry the reply's nonce with enforce_nonce. Discord checks a nonce only "in
    the past few minutes": a repeat inside that window gets back the message an
    earlier request created, and a repeat after it creates a second message. A
    long tool call between a failed POST and the next request can outlast the
    window. *)

type t

type writer =
  { calls : Keeper_chat_discord_calls.t
  ; receipt : Keeper_chat_discord_receipt.t
  ; first_preview : Keeper_chat_reply_draft.First_preview.t
  }

val not_requested : Discord_rest_client.nonce -> t
(** The message of a new reply. *)

val created_id : t -> string option
(** [None] also when a POST may have landed and gave no id. *)

val holds_text : t -> bool
(** A reader may see words of a response there, also after an ambiguous edit. *)

val show :
  writer ->
  t ->
  retire:bool ->
  trail:Keeper_chat_tool_trail.t ->
  Keeper_chat_reply_draft.t ->
  t
(** Bring the draft with the trail under it to the channel, when the pace
    allows. The first words a reader can see create the message; later changes
    edit it. [retire]: the text there is no answer any more. It goes even with
    no trail to show in its place. *)

val write :
  writer ->
  t ->
  selected:Keeper_chat_events.text_response option ->
  text:string ->
  trail:string option ->
  (unit, Discord_rest_client.error) result
(** Write the final text over the draft, or post it when there is none, and the
    rest after it up to the first failure. [selected] is the response whose
    draft may already show this text. *)
