(** The operator snapshot: what [masc_operator_snapshot] answers.

    The .ml and this file include {!Operator_pending_confirm} and
    {!Operator_digest}, and {!Operator_control_action} includes this module,
    so every entry here is also reached as [Operator_control.X]. *)

include module type of struct
  include Operator_pending_confirm
end

include module type of struct
  include Operator_digest
end


(** {1 Snapshot view variant} *)

type snapshot_view =
  | Summary
  | Keepers
  | Messages
  | Full
  (** The sections a snapshot fills. An unknown or absent [view] argument
      reads as [Full]. *)

val valid_snapshot_view_strings : string list
(** Wire forms accepted by {!snapshot_view_of_string_opt}.
    The [masc_operator_snapshot] tool schema's [view] enum is a
    literal in [config/tools/masc_operator_snapshot.toml]; the
    enum-mirror test compares it against this list so adding a
    constructor fails the suite until the file follows. *)

val snapshot_view_of_string_opt : string -> snapshot_view option
(** Trim- and case-insensitive parser ({!Summary} ↔
    [summary], etc).  Returns [None] for inputs not in
    {!valid_snapshot_view_strings}. *)

(** {1 Runtime-include consumer re-exports} *)

val remote_confirm_ttl_seconds : float
(** TTL applied to remote-confirmation pending entries
    (15 minutes).  Pinned because
    {!Operator_control} reads it via the runtime-include
    of this module to compute expiration timestamps. *)

type action_result_status = ActionOk | ActionDeferred | ActionError

type confirmation_state =
  | Preview
  | Expired
  | Denied
  | Confirmed

val action_result_status_to_string : action_result_status -> string
val confirmation_state_to_string : confirmation_state -> string

type remote_client_type =
  | Mcp_remote
  | Local_api

val remote_client_type_to_string : remote_client_type -> string

type action_log_entry = {
  trace_id : string;
  actor : string;
  remote_session_id : string option;
  remote_client_type : remote_client_type;
  action_type : Operator_action_catalog.t;
  target_type : Operator_action_constants.target_type;
  target_id : string option;
  delegated_tool : string;
  confirmation_state : confirmation_state;
  result_status : action_result_status;
  latency_ms : int;
  created_at : string;
}

val append_action_log :
  Workspace.config -> action_log_entry -> unit
(** Appends [entry] to the operator action log JSONL.
    Pinned because {!Operator_control} reaches it via the
    runtime-include of this module. *)

val remote_client_type_of_context : 'a context -> remote_client_type
(** Classifies the [mcp_session_id] of an operator
    request context into a wire string (["dashboard"] /
    ["mcp"] / ["unknown"]).  Pinned because
    {!Operator_control} reaches it via the runtime-include
    of this module.  ['a context] comes from
    {!Operator_pending_confirm}. *)

(** {1 Snapshot + recent actions JSON} *)

val snapshot_json :
  ?actor:string ->
  ?view:string ->
  ?include_messages:bool ->
  ?include_keepers:bool ->
  caller:Keeper_access.caller ->
  Workspace.config ->
  Yojson.Safe.t
(** The operator snapshot, computed from its sources on every call: the
    operator CAS commands take the versions it answers. [actor] picks the
    pending confirmations listed. An unread Keeper is named under [keepers],
    an unread ledger in [board_attention_status] and an unread backlog in
    [workspace]. A trust section that did not read is [null], and the Keepers
    that are only declared are left out when the Keeper directory does not
    list; the shared log records the failure classification.

    [caller] is who reads it. Every Keeper has its row. The row of a Keeper
    that [caller] may not read ({!Keeper_access_scope.Private_read}) says the
    kind of its fault and leaves out what the Keeper, a tool, a provider or a
    store said in their own words. The pending confirmations are those of
    {!Operator_pending_confirm.pending_confirm_scope}. The rest is the
    workspace's own state, which every reader of the workspace has: Tasks,
    messages between agents, the action log without the actions' payloads.

    The Keeper rows take a processor for about two seconds on a fleet of
    fifty, so it is computed on the worker pool.
    @raise Operator_pending_confirm.Store_error when the pending confirmations
    cannot be read. *)

val recent_actions_json : Workspace.config -> Yojson.Safe.t
(** Returns the most recent operator-action log entries
    as a [`List].  Returns [`List []] when the log file
    is missing.  Pinned for the same runtime-include
    reason as {!snapshot_json}. *)

(** {1 Keeper slot helper (PR-C2)} *)

val with_keeper_slot :
  sem:Eio.Semaphore.t ->
  name:string ->
  (unit -> 'a) ->
  'a
(** Runs [f] after acquiring [sem], then releases [sem]
    via a [Fun.protect ~finally] scope so the slot is
    released on the normal-exit, exception, and
    [Eio.Cancel.Cancelled] paths (no double-release).
    Pinned for the white-box test suite
    [test/test_operator_control_snapshot_state.ml]
    which exercises the slot accounting invariant
    independent of [keepers_json].  Mirrors PR-B's
    typed-state pattern in spirit (no separate counter
    for the per-fiber slot) but expressed as a scope
    rather than a state transition. *)
