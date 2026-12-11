(** Native, per-instance acceptance of a named operator observation. *)
type phase = Queued | Calling of int | Observed of int | Instance_ended
  | Outcome_unknown of { seq : int; detail : string }
type receipt = { instance_id : string; request_id : string; phase : phase; input_causes : Patchbay_causes.causal_root list option }
type entry = Waiting_for_worker | Running | Terminal of receipt

val offer : Lane_addon_store.t -> instance_id:string -> request_id:string ->
  retired:bool -> (entry, string) result
val offer_with_causes : Lane_addon_store.t -> instance_id:string -> request_id:string ->
  input_causes:Patchbay_causes.causal_root list option -> retired:bool -> (entry,string) result
val read : Lane_addon_store.t -> instance_id:string -> request_id:string -> (receipt option,string) result
val perform : Lane_addon_store.t -> instance_id:string -> request_id:string ->
  (causal:bool -> begin_call:(seq:int -> (unit, string) result) -> (unit, string) result) ->
  (unit, string) result

module For_testing : sig
  val read : sync_file:(Unix.file_descr -> unit) -> sync_parent:(Unix.file_descr -> unit) ->
    Lane_addon_store.t -> instance_id:string -> request_id:string -> (receipt option, string) result
end
