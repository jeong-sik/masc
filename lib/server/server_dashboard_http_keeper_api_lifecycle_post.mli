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
  body_str:string ->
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
    intentionally stopped and restarted by that contract. All actions check
    an optional [expected_workspace] before dispatch. A missing body is
    represented by the empty string and is allowed except for clear.
    A failed clear carries the tool's [effect_disposition]. Failure after
    work began or when the result is unknown returns HTTP 500. *)

type lifecycle_outcome =
  | Succeeded
  | Already_live
  | Already_absent
  | Rejected of string
  | Clear_unconfirmed
  | Clear_incomplete
  | Dispatch_none
  | Persist_failed of string
(** Outcome of a lifecycle action. A partial clear has a distinct log label
    without the possibly private error payload.
    Three gates answer [Rejected] — operator-paused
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


val wake_result :
  Keeper_registry.exact_wakeup_outcome -> (unit, [ `Conflict | `Not_found ] * string) result
(** Only a scheduling signal delivered to the captured lane is successful.
    No outcome claims that a turn has started. *)

type shutdown_outcome =
  | Shutdown_submitted of { accepted : bool; operation_id : Keeper_shutdown_types.Operation_id.t }
  | Shutdown_target_absent

val shutdown_outcome_of_data :
  name:string -> Yojson.Safe.t -> (shutdown_outcome, string) result
(** Read what [keeper_down] did from its data: [accepted=true] is new,
    [accepted=false] is the same pending operation, and [already_absent] means
    the name has no lane and no metadata, so there is nothing to pause. Data
    without a matching name and valid operation id or a distinct absence
    receipt is an [Error]. *)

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
