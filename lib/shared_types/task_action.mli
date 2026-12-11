(** Every committed Task move, including a completion issued by its authority.
    The Keeper tool accepts the subset declared by [Types_core.task_action_of_string]. *)
type t = Claim | Start | Done_action | Cancel | Release | Submit_for_verification
val to_string : t -> string
val of_string : string -> t option
val to_yojson : t -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t, string) result
