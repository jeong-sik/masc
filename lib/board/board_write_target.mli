(** Refresh an absent mutation target before the dispatcher's single write.
    [confirm_current] also checks a model hit before a separately durable
    attachment can be promoted. Callers hold neither mutex. *)
type t = Post of string | Comment of string | Reply of string * string option

val prepare : ?confirm_current:bool -> Board_types.store -> t -> (unit, Board_types.board_error) result
