(** Native, per-instance acceptance of a named operator observation. *)
type phase = Queued | Calling of int | Observed of int | Instance_ended
  | Outcome_unknown of { seq : int; detail : string }
type receipt = { instance_id : string; request_id : string; phase : phase }
type entry = Waiting_for_worker | Running | Terminal of receipt

val offer : Lane_addon_store.t -> instance_id:string -> request_id:string ->
  retired:bool -> (entry, string) result
val perform : Lane_addon_store.t -> instance_id:string -> request_id:string ->
  (begin_call:(seq:int -> (unit, string) result) -> (unit, string) result) ->
  (unit, string) result
