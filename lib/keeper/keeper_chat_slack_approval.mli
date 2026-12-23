(** The card that asks a person to approve a tool: who may post it, whether it still waits, and its later edit. *)

val enqueue_approval_update :
  ingress:Connector_ingress_lane.t ->
  keeper_name:string ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  token:string ->
  opaque_id:string ->
  authorize:(unit -> bool) ->
  edit:(authorize:(unit -> bool) -> (unit, 'error) result) ->
  (unit, Connector_ingress_lane.submit_error) result
(** Queue only the visual edit of an already settled card on its Keeper's
    lane. [Ok ()] acknowledges the handoff. The verification budget starts
    at handoff. A ready app needs no wait, even after a long queue delay.
    [authorize] must check the original registration,
    actor and destination, including on every HTTP attempt by [edit]. *)

type approval_context =
  { channel_id : string
  ; thread_ts : string option
  ; registration : string option
  }

type posted_approval =
  { ts : string
  ; tool_call_name : string
  }

val approval_settlement_label : Keeper_chat_events.approval_settlement -> string

val approval_pending : Keeper_tool_approval_registry.t -> base_path:string option -> keeper_name:string -> tool_call_id:string -> approval_id:string -> bool

val approval_poster : keeper_name:string -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> token:string -> pending:(unit -> bool) -> permitted:(unit -> bool) -> (unit -> bool) option
