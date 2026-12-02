(** Structural history-message keys for caches and comparisons that must preserve
    provider input. JSON field order and IEEE-754 float bits are significant. *)
include Hashtbl.HashedType with type t = Agent_core.Types.message

(** Replay requires structural equality and matching JSON float bits. A NaN
    cannot match a checkpoint value, including itself. *)
val equal_for_replay : t -> t -> bool

val equal_json : Yojson.Safe.t -> Yojson.Safe.t -> bool
