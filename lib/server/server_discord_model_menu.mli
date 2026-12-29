(** Text commands for an already admitted Discord message. Only an explicit
    command creates a menu. A normal mention follows the existing path. *)
type t

type origin =
  { guild : string option
  ; channel : string
  ; keeper : string
  ; author : string
  ; binding : Channel_gate_discord_binding.target
  ; bot : string option
  }

type response =
  | Ordinary
  | Notice of string
  | Menu of { content : string; posted : string -> unit }
  | Confirmed of
      { question : string; question_message_id : string; choice : Keeper_model_choice.t option }
  | Ignore

val create :
  now:(unit -> float) ->
  capture:(keeper_name:string -> unit -> bool) ->
  available:(keeper_name:string -> Keeper_model_choice.t list) -> t
(** One store per gateway lifetime. [capture] supplies a check for a binding
    replacement, including one which leaves the model's name unchanged. *)

val reserved :
  t -> bot:string option -> explicit_mentions_bot:bool -> reply_message:string option -> string -> bool
(** Recognize a control or a reply to a menu before the passive/wake split.
    Only a confirmed explicit mention can be removed as a command prefix.
    This never authorizes it or opens a turn. *)

val notice_posted : t -> string -> unit
(** A reply to a correction or a failure notice remains a control. Its
    receipt can never authorize a selection. *)

val claimed : t -> message_id:string -> bool
(** Whether this message was handled as a control, even if a new delivery
    changes the text and drops its reply reference. Does not claim an ID. *)

val first_delivery : t -> message_id:string -> bool
(** Claim a rejected control once before reporting an admission failure.
    [handle] makes the same claim internally for validated controls. *)

val handle :
  t -> origin:origin -> explicit_mentions_bot:bool -> author_is_user_message:bool -> message_id:string ->
  reply_channel:string option -> reply_author:string option ->
  reply_message:string option -> has_attachments:bool ->
  render:(string -> string) -> string -> response
(** [posted] must receive the real message ID returned by Discord. Only a
    reply to that message by the same speaker on the same binding can consume
    the question. No network calls are made here. *)
