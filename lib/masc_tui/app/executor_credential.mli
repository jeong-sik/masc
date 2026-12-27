(** Which credential the executor sends: the one found on this machine, the one an operator set, and what the server says about it. *)

open Masc_tui_net
open Masc_tui_store

val fetch_health_with_anon_fallback :
  fetch:
    (Http_client.endpoint ->
    (Masc_tui_protocol.Wire_common.server_health, Msg.startup_probe_error) result) ->
  Http_client.endpoint ->
  (Masc_tui_protocol.Wire_common.server_health, Msg.startup_probe_error) result
(** Probe [/health] using [ep]. If an authenticated probe fails with HTTP 401
    or 403, retry [/health] once anonymously ([credential = No_credential])
    without mutating the caller's stored endpoint so [Public_health] resolves
    [auth_methods] for the subsequent auth handshake. *)

val set_bearer_token : Executor_state.t -> string option -> unit
(** Replace ([Some tok]) or clear ([None]) the runtime bearer credential on
    [t]'s endpoint and {!Sse_hub}, pinning explicit credential override so
    subsequent identity and health probes preserve the runtime selection. *)

val reset_bearer_token_to_default : Executor_state.t -> unit
(** Clear explicit credential override, reload the default CLI/env/local
    operator credential ([--token] / [$MASC_TOKEN] /
    [.masc/auth/local-operator.session] / [.masc/auth/local-operator.pat]),
    update [t]'s endpoint and {!Sse_hub}, and drop stale in-flight GET dedup
    entries. The health probe refreshes the discovered host credential. *)

val update_workspace_guard :
  Executor_state.t -> instance_id:string option -> workspace_sha256:string option -> unit

val refresh_discovered_credential : Executor_state.t -> unit

val use_session_signed_in_elsewhere : Executor_state.t -> refused:Http_client.credential -> bool
(** Read the credential of this machine again after the server refused
    [refused]. [true] when a session other than [refused] is in use now: another
    terminal of the workspace, or [masc login], signed in meanwhile and saved
    it. A caller asks this before {!refresh_local_session_via_login}, which
    replaces the session in the file with one more. An explicit credential is
    left as it is. *)

val refresh_local_session_via_login : Executor_state.t -> (unit, string) result

val http_credential_rejected : Masc_tui_store.Msg.startup_probe_error -> bool
