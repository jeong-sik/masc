(** Wire tags shared by the Task verdict writer and its durable evidence. *)
type t = Human_operator | System_llm_agent

val to_string : t -> string
val of_string : string -> t option
