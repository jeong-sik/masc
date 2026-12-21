(** A preference for one direct request. The assignment remains authoritative. *)
type t

val label : t -> string
(** The model name only. A binding, provider account and endpoint are private. *)

val available : keeper_name:string -> t list
(** Materialized models on this Keeper's own assigned route, in walk order.
    A shared connector cannot choose a person's credentials or a spare. *)

val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
(** Decoding does not grant admission. A fresh walk must call {!apply}. *)

val apply :
  keeper_name:string -> t -> Runtime_lane.t -> (Runtime_lane.t, string) result
(** Check the current assignment and move a single eligible candidate to
    the front of this walk. Preserve the order of all other visits, including
    duplicates. Quota, modality and tool admission still run afterwards. *)

module For_testing : sig
  val options :
    name_of:(string -> string option) -> keeper_name:string -> Runtime_lane.t -> t list
  val prioritize :
    name_of:(string -> string option) -> keeper_name:string -> t ->
    Runtime_lane.t -> (Runtime_lane.t, string) result
end
