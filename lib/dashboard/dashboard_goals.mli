(** Dashboard_goals — operator goals dashboard surface:
    forest assembly, per-node JSON rendering, full tree
    JSON envelope, and per-goal detail.

    External surface (4 entries + 1 record):
    - {b tree node record} ({!tree_node}) returned by
      {!build_forest}, consumed by record-pattern access
      in [dashboard_http_keeper].
    - {b forest builder} ({!build_forest}).
    - {b per-node JSON renderer} ({!tree_node_to_json})
      consumed by [dashboard_http_keeper] when assembling
      the per-keeper goal projection.
    - {b dashboard envelope} ({!dashboard_goals_tree_json})
      consumed by [server_dashboard_http] +
      [test/test_goal_metric_unevaluated].
    - {b per-goal detail} ({!goal_detail_json}) consumed
      by [server_dashboard_http].

    Internal helpers stay private at this boundary
    ([goal_status_color], [build_goal_events_projection],
    [flatten_tree], [stagnation_seconds_of_node],
    [keeper_metas_for_goal],
    [pending_approval_count_of_goal],
    [keeper_detail_json] +
    [goal_detail_keeper] type, every per-section
    sub-renderer consumed only inside the surface
    entries above). *)

(** {1 Tree node record} *)

type tree_node = Dashboard_goals_types.tree_node = {
  goal : Goal_store.goal;
  children : tree_node list;
  tasks : Masc_domain.task list;
  last_activity_at : string;
  stagnation_seconds : int option;
  linked_keeper_names : string list;
  pending_approval_count : int;
  latest_keeper_ref : string option;
  latest_turn_ref : int option;
  activity_observation : string;
}
(** Per-goal projection node returned by
    {!build_forest}.  Concrete record because
    [dashboard_http_keeper] reaches the [.goal] /
    [.linked_keeper_names] / [.children] fields directly
    when assembling the per-keeper goal block. The same type as
    {!Dashboard_goals_types.tree_node}. *)

(** {1 Flat goal projection} *)

val build_forest :
  config:Workspace.config ->
  goals:Goal_store.goal list ->
  tasks:Masc_domain.task list ->
  pending_approvals:Yojson.Safe.t list ->
  (tree_node list, string) result
(** Projects every flat Goal as one top-level node. [children] remains an
    always-empty compatibility field in the JSON record; the Goal schema has
    no parent relation. Each node keeps its own direct task, approval,
    receipt/runtime, and activity observations. Reads primary Goal–Task links
    once; a missing or unreadable authoritative link source returns [Error]
    instead of projecting an empty association set. *)

val build_forest_with_trust_reader :
  read_trust:(config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> Yojson.Safe.t) ->
  config:Workspace.config ->
  goals:Goal_store.goal list ->
  tasks:Masc_domain.task list ->
  pending_approvals:Yojson.Safe.t list ->
  (tree_node list, string) result
(** {!build_forest} with the runtime trust reader named. [build_forest] reads
    each Keeper's {!Keeper_runtime_trust_snapshot.snapshot_json}. [read_trust]
    runs at most once per Keeper, and only for a Keeper that a goal's task is
    assigned to. *)

(** {1 Per-node JSON renderer} *)

val unlisted_goal_history_of_rows :
  listed:string list ->
  rows:Yojson.Safe.t list ->
  malformed_lines:int ->
  Yojson.Safe.t
(** The counting behind [unlisted_goal_history_json], over rows already read.
    [listed] are the goal ids [goals.json] still holds; a row naming one of them
    is skipped, because a listed goal is already on every goal surface. Separate
    from the file read so it can be exercised without a workspace on disk.
    Ordered by goal id, so two reads of one log agree. *)

val unlisted_goal_history_json :
  config:Workspace.config -> goals:Goal_store.goal list -> Yojson.Safe.t
(** What [goal_events.jsonl] remembers about goals [goals.json] no longer lists.
    [goals.json] holds only the current set, so a goal that reached a terminal
    phase and left it had no surviving record that it existed; this reads the log
    without asking the current list what to look for.

    Per goal: [opened_at] from [goal_created], [title] from the creation or
    update with the greatest committed [store_version], and [title_ordering]
    naming committed, unknown, or conflicting order. Missing/invalid snapshot
    versions or conflicting latest titles report null titles. Phase events
    retain their recorded order: the last recorded
    [final_phase], [closed_at] only when that phase is terminal, and
    [lifetime_hours] between the two. A goal opened before [goal_created] existed
    reports null rather than a guessed time, and a goal that left the list
    without a terminal phase reports no closing time rather than an invented
    outcome. [coverage] counts unordered snapshot rows, malformed lines, rows carrying no [goal_id], and
    names every event type this reader does not understand, so nothing is
    dropped in silence. *)

val verification_projection :
  config:Workspace.config -> Goal_store.goal -> Yojson.Safe.t
(** Load the authoritative proof ledger once, then project each Goal against
    its criterion revision. *)

val criterion_review_projection :
  config:Workspace.config -> Goal_store.goal -> Yojson.Safe.t
(** Read and index the creation-criterion review ledger once for this projection. *)

val tree_node_to_json :
  ?events_for_goal:(string -> Yojson.Safe.t list) ->
  ?verification_for_goal:(Goal_store.goal -> Yojson.Safe.t) ->
  ?measurement_for_goal:(Goal_store.goal -> Yojson.Safe.t) ->
  ?criterion_review_for_goal:(Goal_store.goal -> Yojson.Safe.t) ->
  tree_node ->
  Yojson.Safe.t
(** Renders a single {!tree_node} as JSON. The optional callback supplies
    per-goal lifecycle events and defaults to an empty timeline. *)

(** {1 Dashboard envelope} *)

type tree_view = Full_tree | Work_tree | Pulse_summary

val dashboard_goals_tree_for_view : config:Workspace.config -> tree_view -> Yojson.Safe.t
(** The views share the authoritative Goal, Task link and approval sources.
    Work includes linked Task references, activity, the current criterion
    verdict and the Goal's verification. Pulse reads counts and attribution. *)

val dashboard_goals_tree_for_view_with_activity_readers :
  read_receipts:(Workspace.config -> string list -> (string * Yojson.Safe.t) list) ->
  read_trust:(config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> Yojson.Safe.t) ->
  config:Workspace.config -> tree_view -> Yojson.Safe.t
(** {!dashboard_goals_tree_for_view} with the Keeper activity sources for
    Full and Work supplied by the caller. Pulse does not read either source. *)

val dashboard_goals_tree_json :
  config:Workspace.config -> Yojson.Safe.t
(** Returns the full goals dashboard envelope: forest +
    rolled-up summary + lifecycle event projection. Used
    by the [/api/dashboard/goals/tree] route and the
    regression test. Listed timelines and unlisted history share one event-log
    read, including its malformed-line count. Each call reads the log afresh. *)

(** {1 Per-goal detail} *)

val goal_detail_json :
  config:Workspace.config ->
  goal_id:string ->
  (Yojson.Safe.t, string) result
(** Returns the per-goal detail envelope for [goal_id].
    [Error msg] when the goal is not in the tree. *)
