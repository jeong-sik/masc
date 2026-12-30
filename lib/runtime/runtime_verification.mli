(** A selected-runtime readiness measurement, with no domain tools or failover.
    The only host-declared tool returns an unpredictable in-memory challenge. A model
    reply is not verified unless it consumed that actual tool result. *)
type unavailable =
  | Missing_credential of string
      (** The runtime requires an environment credential that is unset.
          Carries the dispatch check's own account, which names the variable. *)
  | Invalid_credential of string
      (** The selected inline or file credential has no usable final secret.
          Carries the dispatch check's own account, which names the carrier,
          so an unavailable file value is not reported as a missing env. *)
  | Unsupported_runtime
  | Tools_not_declared
  | Invalid_configuration of string
  | Client_not_authenticated of string
      (** The official client started and answered, and reported no usable
          sign-in. Carries the client's own account of what it looked for. *)
  | Client_not_started of string
      (** The official client binary could not be launched at all. *)
  | Account_not_authorized of string
      (** {!Runtime_account_access.authorize} refused to start the client on
          the account for the request of this verification. Carries the
          refusal. *)

type failure =
  | Unavailable of unavailable
  | Rate_limited of string
      (** The provider throttled the request (HTTP 429). Temporary: the same
          choice works after a short wait. Read from the typed error, never
          from its wording. *)
  | Quota_exhausted of string
      (** The account's quota or balance is used up (HTTP 402 family), or an
          official client's plan usage window is spent, which can take hours
          or days to reopen. *)
  | Provider_overloaded of string
      (** The provider refused for its own capacity or failed with a server
          error. *)
  | Provider_auth_refused of string
      (** The provider refused the credential (HTTP 401) or account access
          (HTTP 403). The status alone does not identify why access was refused.
          Also a Claude Code turn that ended with no HTTP status after the
          client named [authentication_failed] (as a login past its time limit
          does) or [org_config_refused] before the session opened. *)
  | Key_refused of string
      (** The provider refused the API key of the account: HTTP 401 on a
          Claude Code account that runs on a key of a file
          ({!Runtime_claude_account.key_refused}; RFC
          a-persons-api-key-is-their-own-provider-account 3.5). The status
          decides, and no sentence of the provider is read. A 403 on such
          an account, and a 401 on an account of a login, stay
          [Provider_auth_refused]. *)
  | Provider_unreachable of string
      (** The transport could not reach the provider. *)
  | Model_not_found of string
      (** The endpoint does not serve the selected model (HTTP 404 family):
          a mistyped id or a model the endpoint does not list. *)
  | Provider_rejected of string
      (** The provider or client refused the verification request, carrying
          its own account of the refusal. Both a wire refusal and a request
          the provider never accepted arrive here, and the message alone sent
          operators to check credentials that were fine: twelve OpenRouter
          runtimes failed on one missing [reasoning-effort] key and reported
          provider_rejected with no detail (masc#35139). *)
  | Timed_out
  | Tool_not_called
  | Tool_result_not_consumed
  | Empty_response
  | Model_unreported

type observation =
  { model : string option
      (** Reported by the responding provider or client. A requested
          identity alone carries no observation. *)
  ; text : string
  }

type result = private
  { runtime_id : string
  ; selected_model : string
    (** Requested configured API identity; never inferred from a vendor alias. *)
  ; observed_model : string option
    (** Nonempty identity reported by the transport. Aliases are preserved,
        not claimed equivalent to the requested identity. *)
  ; response : bool
  ; tool_called : bool
  ; tool_roundtrip : bool
  ; failure : failure option
  }

val to_json : result -> Yojson.Safe.t

(** {!to_json} with a [null] [failure.detail]. The detail of a failure can name
    a path of the server, such as that of the official client or of an account
    home, so a person who calls their own account gets the code and the message
    only (issue #50018). *)
val to_member_json : result -> Yojson.Safe.t
val failure_code : failure -> string
val failure_message : failure -> string
val failure_detail : failure -> string option

val usage_limit : failure -> bool
(** A spent quota or a rate limit: the provider answered for the account and
    declined for its usage. [masc setup] accepts such an account unmeasured. *)

val failure_of_agent_core_error : ?on_a_key:bool -> Agent_core.Error.t -> failure
(** The verification failure for a refused Agent Core run, read from the
    error's typed route ([Keeper_runtime_failure_route.route_of_error]), so a
    rate limit, an exhausted quota, an overloaded provider, a refused
    credential, an unreachable endpoint and a model the endpoint does not serve
    each keep their own code. When the account goes by a key ([on_a_key],
    [false] by default), an HTTP 401 [Auth_failed] maps to {!Key_refused}. A
    route with none of those causes stays [Provider_rejected]. *)

type unmeasured =
  { runtime_id : string
  ; code : string
  ; message : string
  ; detail : string option
  }
(** The verifier selected no model and produced no measurement.
    The command owns this code independently of [failure]. *)

type report =
  | Measured of result
  | Unmeasured of unmeasured

val of_json : Yojson.Safe.t -> (report, string) Stdlib.result
(** Read back exactly what [report_to_json] wrote. Refuses,
    naming the reason, a document with another schema, a missing or extra key,
    a failure code this module does not write, a detail that the code never
    carries (or a missing one it always carries), a status that disagrees with
    the failure, or checks that could not yield the reported result. Success
    requires an answer, a reported identity and consumption of the result
    of the actual tool call. A provider failure can follow a tool call.
    [failure.message] is
    presentation derived from the code and is required to be a string but not
    compared, so wording can change without invalidating a report. *)
val report_to_json : report -> Yojson.Safe.t
val report_exit_code : report -> int
(** The command writes this report and exits with this code. Both must
    agree before setup can publish a runtime, including one at its usage limit. *)
val exit_code : result -> int

val selected_model : provider:Runtime_schema.provider -> model:Runtime_schema.model_spec -> string
(** The request identity in the verification report. ACP's explicit choice
    to use the client's default has a canonical name. Only the transport
    can provide the separately observed identity. *)

val default_runtime_ids
  : default_runtime_id:string
  -> lanes:Runtime_lane.t list
  -> string list
(** What a call of the workspace default tries in turn: the targets of the
    lane named [default_runtime_id], preferring declared lanes over bare
    runtime IDs exactly as initial routing does, else [default_runtime_id]
    itself. Pass materialized lanes. *)

(** [timeout_s] is one window over a runtime's whole readiness run, on
    [clock], for every arm: for an HTTP binding that is the wait for its
    admission permit, both provider round trips and the tool call between
    them; a run still inside it when the window closes is [Timed_out], except
    that a Claude Code run whose latest report is an HTTP 401 or 403 retry
    is [Provider_auth_refused]. It is held by [measure] around each arm's
    [run], not declared per request, so nothing restarts it. *)
val verify
  :  secure_random:Eio.Flow.source_ty Eio.Resource.t
  -> sw:Eio.Switch.t
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> mgr:_ Eio.Process.mgr
  -> clock:_ Eio.Time.clock
  -> ?fs:Eio.Fs.dir_ty Eio.Path.t
  -> cwd:Eio.Fs.dir_ty Eio.Path.t
  -> cwd_path:string
  -> timeout_s:float
  -> account_request:Runtime_account_access.request
  -> Runtime_instance.t
  -> result

(** {!verify} the way the [runtime-verify] command runs it: installs the
    process env and clock a provider request reads
    ({!Eio_context.set_env}, {!Eio_context.set_clock},
    {!Time_compat.set_clock}) and verifies with the env's network, entropy
    and file system, working in [private_dir]; children start through
    {!Posix_spawn_process_mgr.mgr}, the manager the server starts them with.
    The command and the suite that stands in for it both call this, so the
    suite runs the command's shape rather than a copy of it. *)
val verify_as_command
  :  env:Eio_unix.Stdenv.base
  -> sw:Eio.Switch.t
  -> private_dir:string
  -> timeout_s:float
  -> account_request:Runtime_account_access.request
  -> Runtime_instance.t
  -> result

type probe = private { verification : result; challenge_returned : bool }
(** In-process evidence. [challenge_returned] requires both the actual call
    and its exact reply, even if the provider did not identify the model.
    It does not certify model identity. The challenge itself is not kept. *)

val probe_as_command
  :  env:Eio_unix.Stdenv.base
  -> sw:Eio.Switch.t
  -> private_dir:string
  -> timeout_s:float
  -> account_request:Runtime_account_access.request
  -> Runtime_instance.t
  -> probe
(** The same measurement as {!verify_as_command}, retaining the account
    check separately from the stricter model-identity verdict. *)

module For_testing : sig
  val measure
    :  runtime_id:string
    -> selected_model:string
    -> challenge:string
    -> run:
         (Runtime_official_client_tool.dynamic_tool
          -> prompt:string
          -> (observation, failure) Stdlib.result)
    -> result
end
