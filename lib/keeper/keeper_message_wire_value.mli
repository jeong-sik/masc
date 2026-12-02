(** Structural history-message keys for caches and comparisons that must preserve
    provider input. JSON field order and IEEE-754 float bits are significant. *)
include Hashtbl.HashedType with type t = Agent_core.Types.message

val equal_json : Yojson.Safe.t -> Yojson.Safe.t -> bool
