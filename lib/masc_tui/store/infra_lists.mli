(** Lists an Infra pane shows: the Keepers at work, and the code files a query finds. *)

val acting_keepers : Model.t -> string list

val code_fuzzy_matches : query:string -> Model.t -> string list
