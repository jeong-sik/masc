(** Cuts a reply into the pieces Slack takes, at the borders of its blocks. *)

val reply_pieces :
  ?mask:(string -> string) -> expand_images:bool -> reserved:int -> String.t -> String.t list
(** [mask] is what {!Keeper_chat_slack_text.markdown_of_text} is given for the
    same text. *)
