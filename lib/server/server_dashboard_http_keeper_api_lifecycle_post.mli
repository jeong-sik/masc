(** Lifecycle POST handler (boot/up/shutdown/reset/clear) for keeper dashboard
    API. *)

type lifecycle_action =
  | Lifecycle_boot
  | Lifecycle_up
  | Lifecycle_shutdown
  | Lifecycle_reset
  | Lifecycle_clear

val lifecycle_action_to_string : lifecycle_action -> string

val handle_keeper_lifecycle_post :
  ?body_str:string ->
  sw:Eio.Switch.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Time.clock ->
  action:lifecycle_action ->
  Mcp_server.server_state ->
  string -> Httpun.Request.t -> Http_reqd.t -> unit
(** Generic handler for boot / up / shutdown / reset / clear posts; the
    [action] parameter selects the keeper FSM event. Boot rejects an ordinary
    paused owner instead of implicitly resuming it, and wakes an already-live
    keeper instead of dispatching [masc_keeper_up]. Up skips both boot-only
    paths so the dispatch reaches [masc_keeper_up]'s own create-or-update
    contract: the body carries the TOML-level settings and a changed keeper is
    intentionally stopped and restarted by that contract. *)

type surface_refresh =
  | Surfaces_refreshed
  | Surfaces_partly_dropped of string list
(** Which cache prefixes a refresh could not drop. [Surfaces_partly_dropped]
    names them, so a caller that cannot leave a Keeper's caches half-dropped
    reacts to the fact instead of to the warning text (#37175). *)

val refresh_keeper_execution_surfaces :
  config:Workspace.config ->
  name:string ->
  Keeper_lifecycle_events.lifecycle_event ->
  surface_refresh
(** Invalidate caches and patch execution-surface dependents after a keeper
    lifecycle transition. *)

val invalidate_keeper_execution_surfaces : config:Workspace.config -> unit -> unit
(** Invalidate snapshot/projection/execution caches without per-keeper
    patching (used on wakeup/reset paths). *)

type lifecycle_outcome =
  | Succeeded
  | Already_live
  | Already_absent
  | Rejected of string
  | Dispatch_none
  | Persist_failed of string
(** Outcome of a lifecycle action. The failing variants carry the sentence the
    caller was given; the same value goes to the HTTP response, so the log and
    the response cannot drift. Three gates answer [Rejected] — operator-paused
    meta, a paused registry lane, and the dispatched tool's own error — and
    they are indistinguishable without the payload. *)

val lifecycle_log_line :
  action:string ->
  name:string ->
  actor:string ->
  duration_ms:int ->
  lifecycle_outcome ->
  Log.level * string
(** The severity and the single log line for one lifecycle outcome. Severity
    follows the structured log contract in docs/spec/18-log-severity-taxonomy.md.
    A carried reason is appended last as [reason=...] with newlines collapsed
    to spaces, so free text from a dispatched tool stays on one log line. *)


type shutdown_outcome =
  | Shutdown_submitted
  | Shutdown_target_absent

val shutdown_outcome_of_data : Yojson.Safe.t -> (shutdown_outcome, string) result
(** Read what [keeper_down] did from its data: [accepted] means it took the
    shutdown (a new operation or one already running), [already_absent] means
    the name has no lane and no metadata, so there is nothing to pause. Data
    that carries neither is an [Error], never a submission. *)

type up_workspace_error =
  | Invalid_workspace_precondition
  | Workspace_precondition_failed

val validate_up_workspace :
  config:Workspace.config -> Yojson.Safe.t -> (Yojson.Safe.t, up_workspace_error) result
(** Validate an optional canonical base/root precondition before Up dispatch,
    stripping the HTTP-only field from tool arguments. A mismatched or
    unreadable receiving workspace fails closed. Other Up clients may omit it. *)

val complete_resume_missing_registry_lane :
  sw:Eio.Switch.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Time.clock ->
  Mcp_server.server_state ->
  config:Workspace.config ->
  name:string ->
  request:Keeper_paused_work_resume_transaction.request ->
  Keeper_paused_work_resume_transaction.success ->
  Keeper_paused_work_resume_transaction.success
(** When [Resume_owner] cleared durable pause for a Keeper that had no live
    registry entry (e.g. paused before server restart), start keepalive for
    the exact resumed trace and replay registry projection while preserving the
    initial [commit_status]. *)
