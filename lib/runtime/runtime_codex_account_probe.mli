(** Asks the app-server which account it is signed in with, which models it lists and what is left of its limits. *)

val probe_subscription :
  mgr:_ Eio.Process.mgr ->
  clock:_ Eio.Time.clock ->
  cwd:Eio.Fs.dir_ty Eio.Path.t ->
  account:Runtime_codex_config.authorized_account ->
  Runtime_codex_config.config ->
  (Runtime_codex_config.probe_result, Runtime_codex_error.error) result
(** Start the official app-server and measure only [initialize] plus
    [account/read]. No thread or model turn is created. *)

val read_rate_limits :
  mgr:_ Eio.Process.mgr -> clock:_ Eio.Time.clock -> cwd:Eio.Fs.dir_ty Eio.Path.t ->
  account:Runtime_codex_config.authorized_account -> Runtime_codex_config.config -> (Runtime_provider_usage_window.report, Runtime_codex_error.error) result
(** Account admission followed by [account/rateLimits/read], without
    thread/start or turn/start. The windows are for the operator projection;
    the app-server's schema says clients must not infer recovery from them. *)

val delete_threads :
  mgr:_ Eio.Process.mgr -> clock:_ Eio.Time.clock -> cwd:Eio.Fs.dir_ty Eio.Path.t ->
  account:Runtime_codex_config.authorized_account -> Runtime_codex_config.config -> string list ->
  ((string * (unit, Runtime_codex_error.error) result) list, Runtime_codex_error.error) result
(** [initialize] followed by one [thread/delete] per id, in order, without
    account/read. The app-server removes the thread's rollout and state rows.
    [Error] means the client did not start or the handshake failed; otherwise
    each id carries its own answer, the app-server's refusal kept whole. *)

val parse_subscription : Yojson.Safe.t -> (Runtime_codex_config.subscription, Runtime_codex_error.error) result

type listed_model = {
  id : string; model : string; is_default : bool;
  supported_reasoning_efforts : string list;
}

val read_model_pages : Runtime_codex_wire.io -> request_id:int -> (listed_model list * int, Runtime_codex_error.error) result

val resolve_reasoning_effort : listed_model -> Llm_provider.Reasoning_effort.t -> (Llm_provider.Reasoning_effort.t, Runtime_codex_error.error) result

val admit_reasoning_effort : Runtime_codex_wire.io -> model:String.t -> requested:Llm_provider.Reasoning_effort.t option -> request_id:int -> (Llm_provider.Reasoning_effort.t option * int, Runtime_codex_error.error) result
