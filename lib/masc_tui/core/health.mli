(** What waits on the operator, what went wrong, and how fresh a stream is.
    Three separate records: none of them is derived from another.

    - {!attention_kind}: items awaiting an operator decision now.
    - {!incident}: bounded trail of past failures. It says nothing about how a
      Keeper is doing now; the roster reports that.
    - {!source_freshness}: whether the SSE/HTTP stream is live. *)

type attention_kind =
  | Pending_ask of { ask_id : string; keeper : string }
  | Held_tool_approval of { request_id : string; keeper : string; tool : string }
  | Goal_confirmation of { goal_id : string }

type incident_source =
  | Source_keeper of string
  | Source_runtime of string
  | Source_sandbox of string
  | Source_client_http
  | Source_stream

type incident_status =
  | Resolved
  | Retried
  | Superseded
  | Dismissed

type incident = {
  id : int;
  occurred_at_unix : float;
  source : incident_source;
  summary : Say.t;
  detail : string;
  status : incident_status;
}

type timeout_phase =
  | Timeout_connect
  | Timeout_connect_cooldown
  | Timeout_response
  | Timeout_stream_header
  | Timeout_stream_idle

type transport_error =
  | Connect_refused
  | Timeout
  | Timeout_detail of {
      phase : timeout_phase;
      after_sec : float option;
      path : string option;
    }
  | Http_status of int
  | Stream_eof
  | Protocol_error of string
  | Other_io of string

type source_freshness =
  | Connecting
  | Live of { last_event_ns : Clock.Mono.t; revision : int }
  | Reconnecting of {
      last_live_ns : Clock.Mono.t option;
      attempt : int;
      reason : transport_error;
    }
  | Stale of { last_live_ns : Clock.Mono.t; age_sec : float }
  | Disconnected of { since_ns : Clock.Mono.t; reason : transport_error }
  | Workspace_mismatch of {
      expected_instance : string;
      observed_instance : string;
    }

val is_transport_live : source_freshness -> bool
val timeout_detail_say :
  phase:timeout_phase ->
  after_sec:float option ->
  path:string option ->
  Say.t
(** Format a {!Timeout_detail} phase with optional duration and sanitized path
    in Korean and English. *)

val equal_incident_status : incident_status -> incident_status -> bool
