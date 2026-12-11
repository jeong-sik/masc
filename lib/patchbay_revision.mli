val sha256_hex_parts : string list -> string
val canonicalize_json_for_digest : Yojson.Safe.t -> Yojson.Safe.t
val task_transition_revision_digest : task_id:string -> action_tag:string -> details:Yojson.Safe.t -> string
