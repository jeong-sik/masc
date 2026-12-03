(** Session identity, credentials, and locally observable state transitions. *)

open Masc_tui_core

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

val apply_auth_session_transition :
  now:Clock.Mono.t ->
  next_session:Rbac.auth_session ->
  Model.t ->
  Model.t * Cmd.t list
(** Transition [model.auth_session] to [next_session], handling initial auth
    completion, [Nav.Auth_gate] entry on auth loss, and in-place privilege
    demotion / identity-switch cleanup (epoch bump, modal/editor teardown,
    restricted cache purge, and SSE stream resync). *)

val reset_identity_for_protocol_change : Model.t -> Model.t
(** Invalidate replies and clear scoped state before probing a different identity API. *)

val maybe_recheck_auth : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
(** Re-probe the current server identity after an unexpected 403/401 on an
    authenticated session, subject to a cooldown. *)

val server_starting_retry_deadline : Model.t -> Clock.Mono.t option
(** Next health retry after a starting-server refusal, or [None] when the
    session has no pending startup retry. *)

val retry_server_starting : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
(** One second after the identity check was refused because the server is
    starting, ask the server's health again while the session still waits on
    it. The answer decides the next step: a session, or another refusal that
    schedules the next look. Does nothing in any other state. *)
