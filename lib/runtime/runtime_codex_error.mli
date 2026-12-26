(** How a Codex run fails, what Codex says the cause was, the text of each failure, and the JSON readers that fail with it. *)

(** The provider's own classification of a failed turn: [CodexErrorInfo] in
    the app-server's generated protocol schema (codex-cli 0.156.0), minus
    [contextWindowExceeded], which arrives as {!error.Context_window_exceeded}.
    A value the schema does not name is carried whole in [Unrecognized]. *)
module Codex_error_info : sig
  type non_steerable_turn_kind =
    | Review
    | Compact

  type t =
    | Session_budget_exceeded
    | Usage_limit_exceeded
    | Rate_limit_exceeded
    | Server_overloaded
    | Cyber_policy
    | Misalignment_policy_violation
    | Internal_server_error
    | Unauthorized
    | Bad_request
    | Thread_rollback_failed
    | Sandbox_error
    | Other
    | Http_connection_failed of { http_status_code : int option }
    | Response_stream_connection_failed of { http_status_code : int option }
    | Response_stream_disconnected of { http_status_code : int option }
    | Response_too_many_failed_attempts of { http_status_code : int option }
    | Active_turn_not_steerable of { turn_kind : non_steerable_turn_kind }
    | Unrecognized of Yojson.Safe.t
end

type error =
  | Invalid_config of string
  | Spawn_refused of Process_eio.spawn_refusal
      (** The app-server process could not be started; nothing was sent. *)
  | Reasoning_effort_admission_failed of { model : string; detail : string }
      (* Account metadata refused an explicit effort before history or turn
         input was sent. Retrying this failure cannot replay a model turn. *)
  | Thread_not_isolated
      (** [native = Native_none] was asked and the [thread/start] answer does
          not confirm it: a Codex older than 0.179.0 ignores the request and
          keeps its own tools on. An ephemeral thread exists and no turn was
          sent. *)
  | Turn_input_write_failed of string
      (* The client and thread were initialized, but complete turn-input
         transmission is unconfirmed. Partial delivery must not be replayed
         as a proven pre-spawn failure. *)
  | Protocol_error of
      { stage : string
      ; detail : string
      }
  | Rpc_error of
      { method_ : string
      ; code : int option
      ; message : string
      ; data : Yojson.Safe.t option
      }
  | Account_read_failed of
      { code : int option
      ; message : string
      ; data : Yojson.Safe.t option
      }
      (** The startup handshake's [account/read], refused by the server. It
          is sent before [thread/resume] and [turn/start], so this exchange
          touched no session and a settled session's resume information
          must not be revised by it -- unlike an {!Rpc_error} on
          [thread/resume] itself, whose refusal really does leave the
          prior thread behind. *)
  | Subscription_required of string
  | Unsupported_server_request of string
  | Context_window_exceeded of
      { message : string
      ; tool_effect_attempted : bool
      ; response_emitted : bool
        (** Derived from observed streamed/final text at the producer; the
            keeper fence intentionally reads only [tool_effect_attempted]
            (see the Codex runtime). *)
      }
  | Turn_failed of
      { detail : string
      ; codex_error_info : Codex_error_info.t option
        (** [None] when the failed turn carried no [codexErrorInfo]. *)
      ; tool_effect_attempted : bool
      ; response_emitted : bool (** Includes completed media output. *)
      }
  | Stopped_by_host of Runtime_codex_turn.host_stop
  | Turn_interrupted
  | Runtime_shutting_down
      (** The MASC host entered graceful shutdown while this client was
          active. Kept distinct from {!Process_exited}: EOF is only the
          transport symptom here; host shutdown is the observed cause. *)
  | Process_exited of
      { detail : string
      ; turn_accepted : bool
      }
      (** [turn_accepted] is false when the client died before [turn/start] was
          accepted, which means no turn was submitted and another candidate may
          still be tried. *)
  | Timeout of Runtime_timeout_payload.t
      (** An admission-bounded step did not finish within
          [admission_timeout_s]. Codex producers set [turn_accepted = Some] so
          the keeper fence branch stays exact: [Some true] when the step was a
          stdin write or a callback after the complete [turn/start] write (the
          upstream turn may still be executing server-side, so the outcome is
          ambiguous and must not trigger lane rotation), [Some false] when
          nothing was started upstream and retrying elsewhere is safe. *)

type input_capacity = { actual_chars : int; max_chars : int }

val input_capacity_refusal : error -> input_capacity option
(** Decode only a structurally witnessed turn/start input limit refusal.
    Missing, ambiguous or malformed error data and other invalid-params errors
    remain ordinary RPC errors. Counts come from the server, never a local cap. *)

val error_to_string : error -> string

val refused_for_spent_usage : error -> bool
(** [true] when the account refused the turn because its usage is spent: the
    provider's own [usageLimitExceeded] or [sessionBudgetExceeded]. The
    refusal states its reset time only in message text, never in a typed
    field, so a caller that records it records an exhaustion with no end. *)

val error_kind : error -> string

val protocol_error : string -> string -> ('a, error) result

val invalid_utf8_field : ([> `Assoc of (string * 'a) list | `List of 'a list | `String of string ] as 'a) -> string option

(** {!Runtime_official_client_json.Make} failing with {!error}. *)
module Shared_json : sig
  exception Idle_timeout of float

  val with_idle_timeout : _ Eio.Time.clock -> float -> (unit -> 'a) -> 'a
  val with_optional_idle_timeout : _ Eio.Time.clock -> float option -> (unit -> 'a) -> 'a

  val validate_unique_object_keys
    :  stage:string
    -> path:string
    -> Yojson.Safe.t
    -> (unit, error) result

  val assoc_at : string -> Yojson.Safe.t -> ((string * Yojson.Safe.t) list, error) result

  val required_member
    :  string
    -> string
    -> (string * Yojson.Safe.t) list
    -> (Yojson.Safe.t, error) result

  val required_string
    :  string
    -> string
    -> (string * Yojson.Safe.t) list
    -> (string, error) result

  val optional_string
    :  string
    -> string
    -> (string * Yojson.Safe.t) list
    -> (string option, error) result

  val required_bool : string -> string -> (string * Yojson.Safe.t) list -> (bool, error) result

  val invoke_state_callback
    :  stage:string
    -> (unit -> (unit, string) result)
    -> (unit, error) result

  val admit_input : (unit -> (unit, string) result) option -> (unit, error) result
end

val required_string_any : string -> string -> (string * [> `String of 'a ]) list -> ('a, error) result

val required_int : string -> string -> (string * [> `Int of 'a ]) list -> ('a, error) result

val required_count : string -> string -> (string * [> `Int of int ]) list -> (int, error) result
