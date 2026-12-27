(** Which layer the value of a configuration field comes from, as the schema
    endpoint, GraphQL and the TUI name it. *)
type t =
  | Prov_default
  | Prov_global
  | Prov_project
  | Prov_keeper
  | Prov_env_override

val all : t list
val to_string : t -> string

val of_string : string -> t option
(** [None] for a word {!to_string} does not write. *)
