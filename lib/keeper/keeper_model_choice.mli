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
(** Check the current assignment and move every visit that answers with the
    chosen model to the front of this walk. The visits keep their order on
    both sides, duplicates included. Quota, modality and tool admission still
    run afterwards. *)

val for_request :
  keeper_name:string option -> t option -> Runtime_lane.t ->
  (Runtime_lane.t, Agent_core.Error.t) result
(** A missing preference preserves the lane. A choice without its Keeper
    or for a changed route is a local refusal. *)

module For_testing : sig
  val displayable : string -> bool
  val options :
    name_of:(string -> string option) -> keeper_name:string -> Runtime_lane.t -> t list
  val prioritize :
    name_of:(string -> string option) -> keeper_name:string -> t ->
    Runtime_lane.t -> (Runtime_lane.t, string) result
end
