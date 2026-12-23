(** Cuts a reply into the pieces Slack takes, at the borders of its blocks. *)

val reply_pieces : expand_images:bool -> reserved:int -> String.t -> String.t list
