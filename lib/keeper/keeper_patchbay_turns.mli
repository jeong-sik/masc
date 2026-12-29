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
type wait_coverage = Reached_delivery | Earlier_needed | Clock_conflict | Not_measured
type running = { running_ref : Ids.Turn_ref.t; started_at : float }
type wake_source = Direct_request | Cadence | Queued_input
type observed_turn = { run : running; wake_source : wake_source; pending_tools : int }
type queue_state = Waiting of observed_turn option | Receiving of observed_turn
type queue_sample = { observed_at : float; state : queue_state }

(** A queue sample belongs to one recipient at one read. [Receiving] requires
    an exact cable event id in that turn's wake. [Waiting None] means the
    row was present without an observed current turn, not that the Keeper
    was idle. No input, arguments or approval details accompany another turn. *)
val current : queue_sample -> observed_turn option
val receiving : queue_sample -> running option

type activity =
  | Scheduled | Tool_result | Approval | Connector | Patchbay | Collaboration
  | Board | Task | Other | No_stimulus | Mixed
[@@deriving enumerate]

type overlap = { turn : attempt; activity : activity }

type selection =
  | Skip
  | Latest
  | For_event of Agent_core_sha256.t
  | Earlier of { event : Agent_core_sha256.t; keeper : string; before : string }

type history = {
  attempts : attempt list; (** Oldest first in log order, once per turn. *)
  boundary : boundary;
  wait_coverage : wait_coverage;
  (** Coverage of the wait for the selected delivery, independent of older log pages. *)
  before : string option;
  overlaps : overlap list;
  (** Other turns intersecting the interval from delivery to a receiving
      attempt on the same Keeper. Temporal evidence only, never a cause. *)
  sample : queue_sample option;
  (** Only for the selected, still queued recipient on the newest turn
      page. A closed turn or failed log read suppresses a stale sample. *)
  active : running option;
  (** A close for this same turn supersedes a stale registry observation. *)
}

type latest = Unobserved | Unreadable | Running of running | Finished of attempt
type observation = { latest : latest; history : history option }

(** [Skip] opens no log. [Latest] reads the current status of a batch of
    deliveries, skipping queued rows and stopping at the newest exact
    match for each remaining event. [For_event] reads only the selected
    event, including its earlier attempts even while it is queued.
    [Earlier] follows a cursor on that event and one explicit Keeper.
    Each scan reads at most {!Keeper_turn_log_finished.page_size} closed
    turns once per authorized recipient. *)
val for_lines :
  selection:selection ->
  config:Workspace.config ->
  reads_keeper:(string -> bool) ->
  pending:queue_sample option Patchbay_passage.Row_map.t ->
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
