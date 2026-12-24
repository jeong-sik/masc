(** The table as one Keeper sees it. A Keeper names no seat and reads no
    rows: the host says who calls, and one answer shows the scene, the
    Keeper's character, the round, the campaigns and the proposals. *)

val table : Trpg_state.t option -> string -> Yojson.Safe.t
(** The campaign that was opened last, for the Keeper of this name. *)

val whole : Trpg_package.t -> Trpg_flow.shown -> tallies:Yojson.Safe.t list -> string -> Yojson.Safe.t
(** {!table} with the campaigns, already written, and the proposals for the
    next one. *)

val proposal_to_json : Trpg_design.proposed -> Yojson.Safe.t
val choice_to_json : int -> Trpg_event.choice -> Yojson.Safe.t
(** A choice of a scene and its number, from 1. *)

val declaration_to_json : Trpg_state.declaration -> Yojson.Safe.t
(** With its round, and what its dice came to. *)

val check_to_json : Trpg_event.roll -> Trpg_ruleset.outcome -> Yojson.Safe.t

val waits_for_a_design : Trpg_flow.shown -> Trpg_design.t -> bool
(** Whether the next campaign waits for its designer. *)

val last : int -> 'a list -> 'a list
(** This many from the end of a list, the last first. *)
