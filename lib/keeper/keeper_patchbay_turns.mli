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
  running_since : float option;
  (** A close for this same turn supersedes a stale registry observation. *)
}

(** Only a delivered row matching [history_for] can read a turn log.
    No selection, no scan. Read at most {!Keeper_turn_log_finished.page_size}
    closed turns once per authorized recipient, even for a row still queued.
    A missing attempt outside the window cannot establish non-delivery. *)
val for_lines :
  history_for:Agent_core_sha256.t option ->
  config:Workspace.config ->
  reads_keeper:(string -> bool) ->
  pending:running option Patchbay_passage.Row_map.t ->
  Patchbay_passage.t list ->
  Patchbay_passage.t -> history option
