(** What one effective Skill costs a turn: the line that offers it and the body
    a read returns. *)

type profile = private
  { reference : Skill_reference.t
  ; body_bytes : int
  ; discovery_bytes : int
  }

val of_skill_with_reference : Skill_reference.t -> Keeper_skill_catalog.skill -> profile
val of_catalog : Keeper_skill_catalog.t -> profile list
val tool_component_bytes : Agent_core.Tool.t -> int
