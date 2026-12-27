(** A single personal model turn. The authenticated owner is fixed for
    the request. [current] authenticates again on every call. *)

type caller = {
  trusted : Authz_zone.trusted;
  who : Auth_gate.authenticated;
  person : Server_setup_account_login.person;
  now : float;
}

val caller :
  Login_routes.t -> expected:Login_routes.expected_user -> Auth_gate.request ->
  (caller, Login_routes.answer) result

(** Only the caller's own Runtimes allowed for a Direct model invocation
    on the supplied credential. No account homes are read here. *)
val choices : base_path:string -> caller -> Login_routes.answer

type authorized
val admit :
  current:(unit -> (caller, string) result) ->
  runtime_id:Authz_types.Runtime_id.t ->
  (authorized, string) result

val refresh : authorized -> (caller, string) result

(** One isolated, unsaved official-client turn. Only the supplied dynamic
    tools are available. Codex must confirm isolation before receiving
    the plan, and neither client may resume a previous conversation. *)
val turn :
  env:Eio_unix.Stdenv.base -> base_path:string -> authorized ->
  prompt:string -> tools:Runtime_official_client_tool.dynamic_tool list ->
  (string, string) result
