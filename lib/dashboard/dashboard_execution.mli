type observation = Dashboard_projection_read.observation = {
  json : Yojson.Safe.t;
  next_deadline_unix : float option;
  completeness : Dashboard_projection_read.completeness;
}

val observe_current :
  ?actor:string -> ?light:bool -> config:Workspace.config ->
  sw:Eio.Switch.t -> clock:'a Eio.Time.clock ->
  proc_mgr:Eio_unix.Process.mgr_ty Eio.Resource.t option -> unit -> observation
(** Source-triggered current metadata, with policy/window deadlines from the
    same observation. It bypasses the actor and nested operator metadata TTLs.
    Keeper roster/row failures preserve readable rows with [Partial]
    completeness instead of settling an empty fleet as successful.
    The caller owns the existing compute timeout and failure retry policy;
    this function never converts a timeout into a successful JSON envelope. *)

(** [task_json ~goal_task_index task] serializes a task for the dashboard
    execution payload.  [goal_task_index] maps a task id to the goal ids it is
    linked to; the task's canonical (first) goal is projected as the
    ["goal_id"] field — [`Null] when the task is unlinked.  Exposed so
    unit tests can pin the projection without booting Eio. *)
val task_json :
  goal_task_index:(string, string list) Hashtbl.t ->
  Masc_domain.task ->
  Yojson.Safe.t

(** The rows of the execution payload's ["tasks"], one per Task in the order
    given. A row is the list projection: long descriptions become UTF-8-safe
    previews marked [detail_level=summary] with the full description SHA-256
    revision, other fields remain complete, and {!task_json} still returns
    the full description. Each row also carries ["unanswered_rejection"].
    That field is [`Null] unless the
    Task's latest verdict is a rejection nobody has answered; then
    it carries the verification id, the authority, when the rejection was
    committed and ["delivery"], a {!Shared_types.Completion_rejection_delivery}
    word: awaiting delivery until the rejection is written to the producer's
    Keeper queue, delivered after. The backlog
    drops the rejection when the Task is submitted again, completed,
    cancelled, deleted or put back to Todo, so the field is a read of the
    backlog and adds no state. *)
val task_list_rows :
  goal_task_index:(string, string list) Hashtbl.t ->
  unanswered_rejections:Workspace.unanswered_rejection list ->
  Masc_domain.task list -> Yojson.Safe.t list

(** How many terminal tasks inside the recency window the execution payload
    carries. *)
val recent_terminal_limit : int

(** [recent_terminal_tasks ~cutoff tasks] selects the tasks that reached a
    terminal status at or after [cutoff], newest terminal timestamp first,
    bounded by {!recent_terminal_limit}.

    Ordering is part of the contract. Truncating in backlog order — insertion
    order — surfaced the oldest of the qualifying tasks once more than the limit
    ended inside the window, so a panel labelled "recent" omitted the most
    recent entries. A task whose terminal timestamp does not parse is left out
    rather than pinned to an invented time.

    Pure, so the ordering is testable without booting Eio. *)
val recent_terminal_tasks :
  cutoff:float ->
  Masc_domain.task list ->
  Masc_domain.task list

module For_test : sig
  val workspace_status_json : Workspace.config -> Yojson.Safe.t
  val terminal_reason_requires_attention : Yojson.Safe.t -> bool
  (** Exact terminal-reason projection used by the execution attention queue. *)

  val agents_json :
    keepers:Yojson.Safe.t list ->
    agents:Masc_domain.agent list ->
    Yojson.Safe.t
  (** Exact production projection for the ["agents"] execution-dashboard field. *)

  val enrich_keeper_with_diagnostic :
    config:Workspace.config -> Yojson.Safe.t -> Yojson.Safe.t
  (** The per-row enrichment {!observe_current} runs on each snapshot keeper row. A
      declaration row comes back without a diagnostic or trust even when the
      Keeper's metadata exists by now: the row still describes a Keeper that
      had not booted when the snapshot was taken. *)
end
