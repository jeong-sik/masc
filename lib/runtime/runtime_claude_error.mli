(** How a Claude Code run fails, the text of each failure, and the JSON readers that fail with it. *)

(** The reason Claude Code names in [startup_failure_reason] on an
    [error_during_execution] result frame emitted before the session starts.
    Measured on Claude Code 2.1.332 (2026-11-27): on [--resume], startup gates
    run before the CLI adopts the resumed session ID, so that frame carries the
    process's freshly minted UUID rather than the requested resume ID. *)
type startup_failure_reason =
  | Org_config_required_unavailable
      (** Organization policy limits or managed settings could not be loaded
          (network, proxy, or Anthropic error); retrying may succeed. *)
  | Org_config_refused
      (** Anthropic refused organization policy limits or managed settings for
          this sign-in (expired or revoked session, or org denies Claude Code);
          re-authentication or an admin change is needed. *)
  | Other_startup_failure of string
      (** Any other [startup_failure_reason] emitted by the CLI
          (for example [config_file_invalid]). *)

type error =
  | Invalid_config of string
  | Spawn_refused of Process_eio.spawn_refusal
      (** The CLI process could not be started; nothing was sent. *)
  | Protocol_error of
      { stage : string
      ; detail : string
      }
  | Subscription_required of string
  | Unsupported_control_request of string
  | Turn_transport_interrupted of
      { stage : string
      ; tool_effect_attempted : bool
      ; detail : string
      }
  | Context_window_exceeded of
      { message : string
      ; tool_effect_attempted : bool
      ; response_emitted : bool
      }
  | Turn_failed of string
  | Turn_failed_with_observation of
      { detail : string
      ; api_error_status : int option
        (** The result frame's structured HTTP status, when present. Keep it
            separate from the diagnostic so callers can distinguish account
            access from a generic provider rejection without reading prose. *)
      ; api_error_cause : Runtime_claude_turn.api_error_cause option
        (** The cause named by the root response's API diagnostic envelope
            that ended the turn; [None] when no such envelope ended it or the
            envelope named none. *)
      ; tool_effect_attempted : bool
      ; response_emitted : bool
      }
  | Startup_refused of
      { reason : startup_failure_reason
      ; api_error_status : int option
        (** Structured HTTP status on the startup refusal frame, when present. *)
      ; detail : string
      }
      (** The CLI refused to open the session before initialize completed and
          named [startup_failure_reason] on its result frame. No turn input
          was sent, no tool ran, and no response was emitted. *)
  | Stopped_by_host of
      { stop : Runtime_claude_turn.host_stop
      ; latest_request_input : Runtime_claude_turn.request_input option
        (** Input side of the newest assistant request seen before the host
            ended the turn. The result frame never arrives after a host
            stop, so the turn's spend is not observed; the assistant
            frames' output counts are streaming snapshots and do not
            replace it. *)
      }
  | Quota_blocked of
      { api_error_status : int option
      ; block : Runtime_claude_turn.quota_block
      ; tool_effect_attempted : bool
      ; response_emitted : bool
      }
  | Process_exited of
      { detail : string
      ; turn_admitted : bool
      }
      (** [turn_admitted] is false when the client died before the turn was
          admitted, which means no turn was submitted and another candidate may
          still be tried. *)
  | Unhandled_exception of string
      (** An exception nothing in the runtime expected, caught as the turn
          leaves it: a host-side failure such as a refused process signal,
          not something the client sent. The string is the exception. That
          catch-all re-raises [Out_of_memory], [Stack_overflow] and
          [Sys.Break] instead. *)
  | Timeout of Runtime_timeout_payload.t

val error_to_string : error -> string

exception Runtime_error of error

val error_kind : error -> string

val protocol_error : string -> string -> ('a, error) result

val session_id_mismatch_error :
  stage:string -> received:string -> expected:string -> ('a, error) result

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

val parse_json_value : stage:string -> string -> (Yojson.Safe.t, error) result

val optional_int :
  string -> string -> (string * Yojson.Safe.t) list -> (int option, error) result

val optional_string_list :
  string -> string -> (string * Yojson.Safe.t) list -> (string list, error) result

val text_value : string -> (string * Yojson.Safe.t) list -> (string, error) result
