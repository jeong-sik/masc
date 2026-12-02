(** When a settings change takes effect, as reported by the configuration
    schema and patch endpoints. *)
type t = Hot_reload | Next_turn | Restart_required

val to_string : t -> string
val of_string : string -> t option
(** [None] for a value outside the settings wire contract. *)

val combine : t -> t -> t
(** The latest point at which both changes will have taken effect. *)
