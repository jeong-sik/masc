(** Read-only collaboration evidence for one closed turn. Each edge
    requires a delegate operation id and a visible peer. The executing
    turn comes from the peer's exact operation result. A return needs
    a completed caller turn carrying the matching Delegate stimulus.
    An interrupted turn can still have launched work recorded in the
    tool ledger. Metadata reads do not load chat. *)

type relation = Dispatched | Received
type state = Queued | Running | Succeeded | Failed | Cancelled | Unknown
type execution = {
  turn_ref : Ids.Turn_ref.t;
  opened_at : float;
  closed_at : float;
}
type reply_address
type branch = private {
  relation : relation;
  peer : string;
  operation_ref : string;
  state : state;
  created_at : float option;
  started_at : float option;
  settled_at : float option;
  execution : execution option;
  returns : execution list;
  reply_address : reply_address option;
}
type t = private {
  source_keeper : string;
  source_turn : Ids.Turn_ref.t;
  branches : branch list;
  partial : bool;
}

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

type handoff = private { turns : execution list; pending : bool }

(** On selection of a reply written before an approval, follow the
    request's retained decisions into completed turns of the same Keeper.
    This includes a failed delivery but excludes an operator cancellation.
    [pending] means the request can still hand over or some decisions
    lack a completed turn with an explicit [Hitl] input. It does not
    predict redelivery. No specific action is attributed to a decision.
    An ambiguous selection or unreadable evidence returns [None]. *)
val approval_handoff :
  config:Workspace.config ->
  reads_keeper:(string -> bool) ->
  t -> handoff option

type reply = Text of string | Missing | Ambiguous | Unreadable

(** On explicit selection, read one redacted terminal reply for an exact
    successful dispatch. Denied or stale selections disclose no status. *)
val reply :
  config:Workspace.config ->
  reads_keeper:(string -> bool) ->
  t -> peer:string -> operation_ref:string -> execution_turn_ref:string ->
  reply option
