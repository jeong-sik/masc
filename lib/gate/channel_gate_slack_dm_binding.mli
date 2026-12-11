(** Slack direct-message binding: which Keeper answers every direct message
    a person sends to the app in one workspace.

    The rows live in their own file, {!filename}, next to the Slack channel
    bindings. The channel bindings keep the shared
    {!Channel_gate_binding_store} format unchanged; this file is Slack's alone.
    A workspace has at most one row: one Slack app is one Keeper's agent. *)

type row =
  { team_id : string
        (** The workspace a direct message's Events API wrapper names
            ([payload.team_id]). *)
  ; keeper_name : string
  }

val filename : string
(** ["direct_messages.json"], in Slack's connector state directory. *)

val decode :
  Yojson.Safe.t -> (row list, Channel_gate_binding_store.binding_decode_error) result
(** Strict: an array of [{"team_id","keeper_name"}] with no other field,
    canonical non-blank strings, one row per [team_id]. *)

val encode : row list -> Yojson.Safe.t
(** Rows ordered by [team_id], so the file does not churn. *)

val find : row list -> team_id:string -> row option

val read :
  Channel_gate_binding_store.t ->
  (row list, Channel_gate_binding_store.binding_store_error) result
(** A missing file is no rows. *)

val bind :
  Channel_gate_binding_store.t ->
  team_id:string ->
  keeper_name:string ->
  actor_name:string ->
  (unit, Channel_gate_binding_store.mutation_error) result
(** Create or replace the workspace's row and append its audit record. A blank
    [team_id] or [keeper_name] is refused before the store is read. *)

val unbind :
  Channel_gate_binding_store.t ->
  ?expected_keeper_name:string ->
  team_id:string ->
  actor_name:string ->
  unit ->
  (unit, Channel_gate_binding_store.mutation_error) result
(** Remove the workspace's row. [expected_keeper_name] refuses when another
    Keeper owns it. A missing row is refused. *)
