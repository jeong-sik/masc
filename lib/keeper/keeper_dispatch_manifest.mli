(** The identity of one dispatch, over all its candidates, and the
    runtime-manifest rows written about it. Each row names the dispatch, is
    numbered in the order it was written, and is timed from the start of the
    dispatch. *)

type t

val start :
  ?context:Keeper_runtime_manifest.turn_context ->
  ?append:(Keeper_runtime_manifest.t -> unit) ->
  unit ->
  t
(** Without a [context] or an [append] no row is written. *)

val routing_run_id : t -> string
(** A fresh id. A Keeper turn that dispatches again gets another one. *)

val keeper_turn_id : t -> int option

val emit :
  t ->
  runtime_id:string ->
  ?status:string ->
  ?decision:Yojson.Safe.t ->
  Keeper_runtime_manifest.event_kind ->
  unit
(** A [decision] that is not an object is written under ["decision"]. *)
