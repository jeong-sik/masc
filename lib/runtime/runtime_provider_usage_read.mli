(** Asking a provider for its own usage windows without a model turn.

    Turn events alone cannot report the windows of an account that the router
    stopped picking. Codex, HTTP, Antigravity and Muse Code reads record provider reports
    in [Runtime_provider_usage_window] for the operator projection. Routing
    and admission do not read that observation table. An HTTP account read
    after a 403, a 429 that states no wait, or a hard quota that states no
    reset ({!read_after_account_refusal}), can also rest a spent scope on
    {!Runtime_quota_window}.

    Codex answers [account/rateLimits/read] after account admission, with no
    thread or turn. agy answers a print-mode [/usage] in a disposable HOME
    seeded from the OAuth file an ACP binding of the Antigravity driver
    declares ({!Runtime_antigravity_usage}), and the Muse Code CLI
    answers [muse usage --json] on the operator's own sign-in
    ({!Runtime_muse_usage}), each at server start and after the runtime
    catalogue changes.
    A provider that declares [usage-read] in runtime.toml is
    asked with one HTTP GET to that URL, authenticated with the key its HTTP
    runtime was built with, and the answer is decoded by the declared shape.
    OpenRouter's optional [usage-read.credit.url] is also read and recorded as
    an observation-only account Credit report; primary and Credit failures do
    not suppress each other's successful report. A provider that also declares
    [usage-read.refresh-s] is asked again that many seconds after each read
    ends. runtime.toml refuses [usage-read] on an official-client protocol. *)

val read_timeout_s : float
(** The bound on one client admission/request or each HTTP GET, including an
    auxiliary OpenRouter Credit read. *)

val read_codex :
  mgr:_ Eio.Process.mgr ->
  clock:_ Eio.Time.clock ->
  cwd:Eio.Fs.dir_ty Eio.Path.t ->
  scope:Runtime_quota_window.scope ->
  Runtime_execution.codex_app_server ->
  (unit, string) result
(** Read one Codex account and record its windows under [scope]. The answer
    rests nothing: this is the start read ({!watch_declared}). The read is a
    call of the operator ({!Runtime_account_access.Operator_call}): a refused
    read starts no CLI and answers the refusal as its error. *)

type http_error
(** Why one HTTP read recorded nothing. *)

val http_error_to_string : http_error -> string
(** Names the failure without the response body or the key. *)

type http_read =
  { credential : Llm_provider.Provider_config.credential_source * Llm_provider.Secret.t
    (** The credential source and key of the runtime's materialized HTTP
        execution: the key its quota scope was derived from at load. *)
  ; usage_read : Runtime_schema.usage_read
  }

(** What an Antigravity read needs from an ACP binding of the Antigravity
    driver: the command of [agy] and the account's OAuth file. A binding that
    declares no OAuth file has no account to read. *)
type antigravity_read =
  { cli_path : string
  ; oauth_source : string
  }

type how =
  | Codex of Runtime_execution.codex_app_server
  | Antigravity of antigravity_read
  | Muse of Runtime_execution.acp_client  (** An ACP binding of the Muse Code driver. *)
  | Http of http_read

type readable =
  { scope : Runtime_quota_window.scope
  ; how : how
  }

val read_scopes :
  codex:(scope:Runtime_quota_window.scope ->
         Runtime_execution.codex_app_server ->
         (unit, string) result) ->
  antigravity:(scope:Runtime_quota_window.scope ->
               antigravity_read ->
               (unit, string) result) ->
  muse:(scope:Runtime_quota_window.scope ->
        Runtime_execution.acp_client ->
        (unit, string) result) ->
  fetch:(api_key:Llm_provider.Secret.t -> string -> (string, http_error) result) ->
  readable list ->
  unit
(** Read each scope in order with [codex], [antigravity], [muse] or [fetch] (one GET
    of each declared URL), decode, and record.  A failed or raising read is logged
    with its scope (and shape) and does not stop the scopes after it; only
    {!Eio.Cancel.Cancelled} is re-raised.  A read that states no windows logs
    one info line.  An HTTP read with an empty key fails without a request. *)

val refresh_readables :
  clock:_ Eio.Time.clock ->
  fetch:(api_key:Llm_provider.Secret.t -> string -> (string, http_error) result) ->
  catalogue:(unit -> readable list) ->
  unit
(** Repeat the read of every HTTP account in [catalogue ()] whose provider
    declares [usage-read.refresh-s], each waiting its own period from the
    call. An account whose static key is empty is not repeated: that read
    never reaches a request, and the key stays empty while the runtime lives.
    Before each repeat the account is looked up in [catalogue ()] again. Its
    repeats end when it is gone, no longer declares [refresh-s], or can no
    longer answer; otherwise the period it declares then is the wait after
    that read. A failed or raising read is logged the way {!read_scopes}
    logs it, and the repeats go on; only {!Eio.Cancel.Cancelled} is
    re-raised. Returns when every account's repeats have ended. *)

val watch_readables :
  clock:_ Eio.Time.clock ->
  codex:(scope:Runtime_quota_window.scope -> Runtime_execution.codex_app_server -> (unit, string) result) ->
  antigravity:(scope:Runtime_quota_window.scope -> antigravity_read -> (unit, string) result) ->
  muse:(scope:Runtime_quota_window.scope -> Runtime_execution.acp_client -> (unit, string) result) ->
  fetch:(api_key:Llm_provider.Secret.t -> string -> (string, http_error) result) ->
  resting_period_s:(unit -> float) ->
  catalogue:(unit -> readable list) ->
  revision:(unit -> int) ->
  await_change:(after:int -> int) ->
  unit
(** Read the current catalogue immediately, then maintain its declared HTTP
    repeats. The accounts that their own client reads (Codex, Antigravity and
    Muse Code) and that wait for a usage window
    ({!Runtime_provider_usage_window.waits_for_room}) are read again in rounds,
    one after another; an account that does not wait, or that a refusal is
    having read ({!read_codex_after_spent_usage_refusal}), is left out. A
    round starts [resting_period_s ()] seconds after the one before it ended.
    A catalogue publication cancels that generation's reads and repeats
    and starts a fresh read, including Codex, Antigravity and Muse Code. An empty catalogue
    waits for publication. The surrounding switch owns cancellation. *)

val watch_declared :
  mgr:_ Eio.Process.mgr ->
  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  clock:_ Eio.Time.clock ->
  cwd:Eio.Fs.dir_ty Eio.Path.t ->
  unit
(** {!watch_readables} over Runtime's catalogue and publication condition.
    Added, removed, reconfigured and restored accounts take effect without a
    server restart. Claude Code still reports usage during model turns only. *)

type background =
  | Started  (** A read was forked on the server's root switch. *)
  | Already_reading  (** A read for this scope is still running. *)
  | No_root_switch  (** No server root switch is installed (outside a server). *)
  | Scheduling_failed  (** The root owner could not schedule the read. *)

val read_codex_after_spent_usage_refusal :
  clock:_ Eio.Time.clock ->
  cwd:Eio.Fs.dir_ty Eio.Path.t ->
  scope:Runtime_quota_window.scope ->
  account:Runtime_codex_config.authorized_account ->
  (* The account the refused turn was authorized on. The read starts its CLI
     on this account. *)
  Runtime_execution.codex_app_server ->
  background
(** Read the account's usage after a spent-usage refusal, record it for the
    operator projection, and rest [scope] on its answer as
    {!read_after_account_refusal} does: the refusal names no metered limit,
    and the read lists every one of them ({!account_refusal_read_of_report}).
    Runs on the server's root switch, with at most one read per scope. Read
    failures are logged and leave the turn's observation as it was. *)

module For_testing : sig
  val start_background :
    scope:Runtime_quota_window.scope ->
    fork:((unit -> unit) -> unit) ->
    read:(unit -> unit) ->
    background
  (** Exercise the claim and fork boundary without a running server. *)

  val how_of_runtime : Runtime_instance.t -> how option
  (** How a runtime's account is read, if it can be read without a turn. *)
end

(** What a usage read said after the provider refused the account: an HTTP
    403, an HTTP 429 that states no wait, or a provider's hard quota that
    states no reset ({!read_after_account_refusal}); an HTTP 402 payment
    refusal names no usage window and is not read.
    Only windows whose role is
    {!Runtime_provider_usage_window.Gates_model_calls} count. *)
type account_refusal_read =
  | Spent_until of float
      (** The earliest time one spent limit has room again, Unix epoch
          seconds: per limit the latest stated reset of its spent gating
          windows, and across limits the earliest of those. A refusal that
          does not name its limit was refused by one of them, so it is not
          held past its own limit's reset. *)
  | Spent_without_reset  (** A spent gating window states no reset. *)
  | No_window_spent
      (** Every gating window has headroom, and the read rests nothing.
          After a 403 the refusal is not a spent quota (a blocked client, a
          suspended account); after a 429 it is a throttle, which the walk
          rests on the throttle floor; after a hard quota the refusal's own
          observation rests the scope on the hard-quota fallback. *)

val account_refusal_read_of_report :
  Runtime_provider_usage_window.report -> account_refusal_read
(** A window is spent when its utilization is a [Fraction] of at least 1.0,
    a [Percent] of at least 100, USD at its key limit, or zero remaining
    Credit. Windows that count other use (Z.AI's TIME_LIMIT, OpenRouter's
    free-model requests) and unclassified ones are ignored. *)

val read_after_account_refusal :
  fetch:(api_key:Llm_provider.Secret.t -> string -> (string, http_error) result) ->
  scope:Runtime_quota_window.scope ->
  http_read ->
  (account_refusal_read, http_error) result
(** Read [scope]'s usage once with the credential as materialized (a
    refreshable credential is not refreshed: the read fails instead), record
    the windows as {!read_scopes} does, and rest the scope on
    {!Runtime_quota_window} when a gating window is spent: [Spent_until t]
    is {!Runtime_quota_window.note_read_spent_until} until [t],
    [Spent_without_reset] is {!Runtime_quota_window.note_read_without_reset_at}.
    A [t] not after the answer's arrival names no rest and is returned and
    recorded as [Spent_without_reset].
    This read affects the walk order; the startup read ({!watch_declared}) stays an operator
    projection. A failed read rests nothing. *)

val http_read_of_runtime : Runtime_instance.t -> http_read option
(** The runtime's HTTP usage read when its provider declares [usage-read]. A
    process that {!Runtime_account_access.authorize_api} refuses has none:
    the read would send the key the operator declared (plan D4). *)

type account_refusal_skip =
  | Scope_rest_dated
      (** The scope already rests until a stated reset, e.g. from a sibling's
          read in the same walk. A refusal's undated rest is read: the read
          dates it. *)
  | Scope_read_found_no_reset
      (** A read already found the scope's gating window spent with no reset
          ({!Runtime_quota_window.note_read_without_reset_at}); another read
          would find the same while that rest lasts. *)
  | Running_read_rested_nothing
      (** A read for this scope was running. This call waited for it, and it
          left no quota mark. *)
  | No_net_or_clock  (** No Eio net or clock is installed. *)

type account_refusal_outcome =
  | Read of account_refusal_read
  | Read_failed of http_error
  | Read_raised of string  (** The exception's constructor name only. *)
  | Skipped of account_refusal_skip

val read_runtime_after_account_refusal :
  ?fetch:(api_key:Llm_provider.Secret.t -> string -> (string, http_error) result) ->
  Runtime_instance.t ->
  http_read ->
  account_refusal_outcome
(** {!read_after_account_refusal} for [rt]'s materialized scope with the
    usage read its provider declares ({!http_read_of_runtime}), in the
    caller's fiber, at most one per scope at a time (shared with
    {!read_codex_after_spent_usage_refusal}). A runtime whose provider
    declares none has no [http_read] and never reaches this read. A call that
    finds a read running for the scope waits for it, then reports the quota
    mark it left ([Scope_rest_dated] or [Scope_read_found_no_reset]) or that it
    left none ([Running_read_rested_nothing]); it does not read again. [fetch]
    defaults to one GET on the process's Eio net and clock. The outcome is
    logged without the body or the key, and returned. *)
