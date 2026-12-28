(** The two explicit references in a presenter's spoken line. *)

val needs_label : string -> bool
val previous :
  channel:string -> waiting:bool -> Radio_store_piece.kept option -> (string * string, string) result
(** The spoken title and id of the adjacent track. *)

val expand :
  selected:Radio_store_copy.recording option -> previous:(unit -> (string * string, Radio_store_command.trouble) result) ->
  string -> (string * string option, Radio_store_command.trouble) result
(** Resolve the earlier sound at most once. Check the complete spoken
    line after expansion, without interpreting any inserted title. *)
