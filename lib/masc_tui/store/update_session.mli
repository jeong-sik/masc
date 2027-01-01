(** Session identity, credentials, and locally observable state transitions. *)

open Masc_tui_core

val close_setup_login_input : login_id:string -> Model.t -> Model.t
(** Close the input form owned by this login and restore its return overlay. *)

val purge_disallowed_state :
  session:Rbac.auth_session -> Model.t -> Model.t
(** Purge cached slices, active modals, token-editor drafts, and overlays that
    [session] is not allowed to observe. *)

val apply_runtime_token_swap :
  now:Clock.Mono.t ->
  token:string option ->
  Model.t ->
  Model.t * Cmd.t list
(** Apply a runtime Bearer/PAT token rotation ([Some tok]) or clear ([None]):
    wipe the masked draft, bump [epoch], purge disallowed state, stop active
    SSE streams, update [Cmd_executor]'s bearer token, clear workspace guard,
    and trigger a fresh [/health] handshake without restarting the TUI. *)

val revert_runtime_token_to_default :
  now:Clock.Mono.t ->
  Model.t ->
  Model.t * Cmd.t list
(** Clear any runtime bearer override and reload the default discovered
    credential ([$MASC_TOKEN] / [.masc/auth/local-operator.session]) with a
    fresh epoch bump, disallowed/personal state purge, SSE drain, and [/health]
    re-probe. *)

val suspend_verification_reason : Model.t -> Model.t
(** Hide an unsent rejection during a handshake. Only the same signed-in
    owner can recover its fields, still bound to the original submission. *)

val restore_verification_if_visible : Model.t -> Cmd.t list -> Model.t * Cmd.t list
(** A verified owner may still be looking at another overlay when the
    probe finishes. Reopen the draft as soon as the overlay closes. *)

val apply_auth_session_transition :
  now:Clock.Mono.t ->
  next_session:Rbac.auth_session ->
  Model.t ->
  Model.t * Cmd.t list
(** Transition [model.auth_session] to [next_session], handling initial auth
    completion, [Nav.Auth_gate] entry on auth loss, and in-place privilege
    demotion / identity-switch cleanup (epoch bump, modal/editor teardown,
    restricted cache purge, and SSE stream resync). A successful workspace
    move with the same verified identity and binding retains an open unsent
    rejection reason on its original target with a review notice. *)


val maybe_recheck_auth : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
(** Re-probe the current server identity after an unexpected 403/401 on an
    authenticated session, subject to a cooldown. *)

val recover_server_starting :
  now:Clock.Mono.t -> Msg.startup_probe_error -> Model.t -> (Model.t * Cmd.t list) option
(** Schedule a health retry for a startup refusal, or for a failure that
    waiting can still end while that server starts: a timeout, a dropped
    connection, retryable 5xx or 429. Use the advertised delay when it
    exceeds the minimum retry interval. Authorization-zone, protocol and
    decode errors go to the normal health or identity handler. *)

val server_starting_retry_deadline : Model.t -> Clock.Mono.t option
(** Next health retry during startup, or [None] when no retry is scheduled. *)

val mark_starting_check_in_flight : Model.t -> Model.t
(** Consume a scheduled retry when a health or identity check is dispatched,
    including a manual refresh of the same server. *)

val retry_server_starting : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
(** Dispatch a due health check once. Keep the observed startup step through
    that check and the subsequent identity probe. *)

val start_local_server : Model.t -> Model.t * Cmd.t list
(** Ask for a server on this machine. While [freshness.server_offline],
    [server_starting] is that server and not one that answered: the executor
    waits for it, so no check is scheduled. *)

val forget_local_start : Model.t -> Model.t
(** The start asked for with {!start_local_server} is over: another server
    answered, or the started one ended or refused the health check. *)
