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

let is_transport_live = function
  | Live _ -> true
  | Connecting | Reconnecting _ | Stale _ | Disconnected _
  | Workspace_mismatch _ ->
      false

let timeout_detail_say ~phase ~after_sec ~path =
  let sec_opt =
    match after_sec with
    | Some s when Float.is_finite s && s > 0.0 -> Some (Printf.sprintf "%.1fs" s)
    | Some _ | None -> None
  in
  let path_opt =
    match path with
    | Some p ->
        let trimmed = String.trim p in
        if String.equal trimmed "" then None else Some trimmed
    | None -> None
  in
  let suffix =
    match (sec_opt, path_opt) with
    | Some s, Some p -> Printf.sprintf " (%s · %s)" s p
    | Some s, None -> Printf.sprintf " (%s)" s
    | None, Some p -> Printf.sprintf " (%s)" p
    | None, None -> ""
  in
  let ko_base, en_base =
    match phase with
    | Timeout_connect -> ("연결 시간 초과", "Connect timed out")
    | Timeout_connect_cooldown ->
        ("연결 휴식 중", "Connect resting")
    | Timeout_response -> ("응답 시간 초과", "Response timed out")
    | Timeout_stream_header ->
        ("스트림 응답 대기 초과", "Stream header timed out")
    | Timeout_stream_idle ->
        ("스트림 유휴 시간 초과", "Stream idle timed out")
  in
  Say.make ~ko:(ko_base ^ suffix) ~en:(en_base ^ suffix)

let equal_incident_status a b =
  match a, b with
  | Resolved, Resolved
  | Retried, Retried
  | Superseded, Superseded
  | Dismissed, Dismissed ->
      true
  | Resolved, (Retried | Superseded | Dismissed)
  | Retried, (Resolved | Superseded | Dismissed)
  | Superseded, (Resolved | Retried | Dismissed)
  | Dismissed, (Resolved | Retried | Superseded) ->
      false
