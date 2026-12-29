(** A cable delivery can be attributed to a turn only by its event id in
    that Keeper's stimuli. No prompt, response, subject or nearby timestamp
    is used for the join. *)
type attempt = {
  turn_ref : Ids.Turn_ref.t;
  opened_at : float;
  closed_at : float;
  outcome : Keeper_turn_log.outcome;
}

type boundary = Log_start | Window_limit | Read_error
type running = { running_ref : Ids.Turn_ref.t; started_at : float }
type history = {
  attempts : attempt list; (** Oldest first in log order, once per turn. *)
  boundary : boundary;
  active : running option;
  (** A close for this same turn supersedes a stale registry observation. *)
}

type selection = Skip | Latest | For_event of Agent_core_sha256.t
type latest = Unobserved | Unreadable | Running of running | Finished of attempt
type observation = { latest : latest; history : history option }

(** [Skip] opens no log. [Latest] reads the current status of a batch of
    deliveries, skipping queued rows and stopping at the newest exact
    match for each remaining event. [For_event] reads only the selected
    event, including its earlier attempts even while it is queued.
    Each scan reads at most {!Keeper_turn_log_finished.page_size} closed
    turns once per authorized recipient. *)
val for_lines :
  selection:selection ->
  config:Workspace.config ->
  reads_keeper:(string -> bool) ->
  pending:running option Patchbay_passage.Row_map.t ->
  Patchbay_passage.t list ->
  Patchbay_passage.t -> observation

(** Closed turns that took a Gate decision as a [Hitl] stimulus. Scan once
    for the selected Keeper's visible approval ids. A continuation can take
    more than one decision, and taking a decision does not prove execution.
    Unrequested ids and unreadable Keepers have no history. *)
val for_approvals :
  config:Workspace.config ->
  reads_keeper:(string -> bool) ->
  keeper_name:string ->
  approval_ids:string list ->
  string -> history option
