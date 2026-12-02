(** Refresh an absent mutation target before the dispatcher's single write.
    Callers hold neither the model nor the persistence mutex. *)
type t = Post of string | Comment of string | Reply of string * string option

val prepare : Board_types.store -> t -> (unit, Board_types.board_error) result
