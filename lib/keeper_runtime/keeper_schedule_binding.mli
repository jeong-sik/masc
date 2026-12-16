(** A receiving Keeper's initial revision and stable arrival number. *)
type stamp = int64 * int64

val lookup :
  base_path:string -> keeper_name:string -> Keeper_event_queue_state.accepted_transfer ->
  (stamp option, string) result

val prepare :
  base_path:string -> keeper_name:string -> previous:int64 list Lazy.t ->
  Keeper_event_queue_state.accepted_transfer ->
  inserted:bool -> stamp -> (unit -> (unit, string) result, string) result
(** Read-only planning under the target lock. Attachments do not grant
    permission to insert a new row. The commit action runs before the snapshot that
    records this operation. A receipt alone cannot authorize a return. *)
