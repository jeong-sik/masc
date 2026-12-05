(** How the turn a stimulus started ended, as recorded on its [turn_finished]
    reaction (#32468). The server writes the word and the TUI reads it back
    through this one definition. *)
type t =
  | Completed
  | Checkpointed
  | Input_required
  | Cancelled
  | Skipped
  | Failed
  | Rested

val all : t list
val to_string : t -> string

val of_string : string -> t option
(** [None] for a word outside the wire contract. *)
