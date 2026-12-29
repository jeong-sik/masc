(** Read-only collaboration evidence for one closed turn. Each edge
    requires a delegate operation id and a visible peer. The executing
    turn comes from the peer's exact operation result, and a return from
    the caller's Delegate stimulus. No message, input or reply is exposed. *)

type relation = Dispatched | Received
type state = Queued | Running | Succeeded | Failed | Cancelled | Unknown
type execution = {
  turn_ref : Ids.Turn_ref.t;
  opened_at : float;
  closed_at : float;
}
type branch = {
  relation : relation;
  peer : string;
  operation_ref : string;
  state : state;
  created_at : float option;
  started_at : float option;
  settled_at : float option;
  execution : execution option;
  returns : execution list;
}
type t = { branches : branch list; partial : bool }

(** Follow the caller's log back to the selected closed turn, collecting
    only returns for the exact operations it launched. Search each peer
    once until its referenced executions have been found. Missing evidence
    stays unknown. An invalid, unreadable or unclosed selection has no
    view. Read access is required on both sides before accessing a peer. *)
val read :
  config:Workspace.config ->
  reads_keeper:(string -> bool) ->
  keeper_name:string ->
  turn_ref:Ids.Turn_ref.t ->
  t option
