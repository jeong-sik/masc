val sha256_hex_parts : string list -> string
val canonicalize_json_for_digest : Yojson.Safe.t -> Yojson.Safe.t
val task_transition_revision_digest : task_id:string -> action_tag:string -> details:Yojson.Safe.t -> string

val task_created_action_tag : string
(** The revision tag of a Task's creation. No task action is named this
    ([Masc_domain.task_action_to_string]), so a creation's revision never
    equals a move's. *)

val task_created_revision_digest : task_id:string -> string
(** A new Task has no transition details, so its revision names the Task
    alone. *)
