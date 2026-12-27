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

val delete_threads_timeout_s : float
(** Dedicated timeout ceiling in seconds for {!delete_threads}. Background
    thread deletion does not inherit the full turn [admission_timeout_s]. *)

val delete_threads :
  ?timeout_s:float ->
  mgr:_ Eio.Process.mgr -> clock:_ Eio.Time.clock -> cwd:Eio.Fs.dir_ty Eio.Path.t ->
  account:Runtime_codex_config.authorized_account -> Runtime_codex_config.config -> string list ->
  ((string * (unit, Runtime_codex_error.error) result) list, Runtime_codex_error.error) result
(** [initialize] followed by one [thread/delete] per id, in order, without
    account/read. The app-server removes the thread's rollout and state rows.
    Bounded by [timeout_s] when supplied, or
    [Float.min delete_threads_timeout_s config.admission_timeout_s] otherwise.
    [Error] means the client did not start, the handshake failed, or the
    connection failed mid-batch (stopping before later ids); otherwise each id
    carries its own answer, the app-server's [Rpc_error] refusal kept whole. *)

val parse_subscription : Yojson.Safe.t -> (Runtime_codex_config.subscription, Runtime_codex_error.error) result

type listed_model = {
  id : string; model : string; is_default : bool;
  supported_reasoning_efforts : string list;
  service_tiers : string list;
  (* The ids of the speeds this account lists for the model. *)
}

val service_tier : Runtime_speed.t -> string
(** The id Codex lists and takes a speed under. *)

val read_model_pages : Runtime_codex_wire.io -> request_id:int -> (listed_model list * int, Runtime_codex_error.error) result

val resolve_reasoning_effort : listed_model -> Llm_provider.Reasoning_effort.t -> (Llm_provider.Reasoning_effort.t, Runtime_codex_error.error) result

val offered_speed : listed_model -> Runtime_speed.t -> Runtime_speed.t option
(** The fastest speed the account lists for the model that is not above the one
    asked for. [None] when it lists none of them. *)

type admitted =
  { effort : Llm_provider.Reasoning_effort.t option
  ; speed : Runtime_speed.t option
  }

val admit :
  Runtime_codex_wire.io ->
  model:string ->
  effort:Llm_provider.Reasoning_effort.t option ->
  speed:Runtime_speed.t option ->
  request_id:int ->
  (admitted * int, Runtime_codex_error.error) result
(** What the account lets the turn have of the effort and the speed asked for,
    and the next free request id. Asking for neither sends no request. An effort
    the account lists no level for is an error; a speed it does not list is
    left out. *)
