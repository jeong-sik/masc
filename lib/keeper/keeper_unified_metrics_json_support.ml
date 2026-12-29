(** Keeper_unified_metrics_json_support — decision and snapshot JSON helpers for Keeper_unified_metrics. *)

open Keeper_meta_contract


let decision_id ~(meta : keeper_meta) ~(ts : float) ~(suffix_seed : string) : string =
  let digest =
    Digest.to_hex
      (Digest.string
         (Printf.sprintf "%s|%s|%.6f|%s"
            meta.name (Keeper_id.Trace_id.to_string meta.runtime.trace_id) ts suffix_seed))
  in
  Printf.sprintf "dec-%Ld-%s"
    (Int64.of_float (ts *. 1000.0))
    (String.sub digest 0 8)

let provider_context_json ~(meta : keeper_meta) ?executed_runtime_id
    (result : Keeper_agent_run.run_result option) =
  (* A run names the runtime that answered it, which a retry on another model
     of the same account can make another one than its observation was opened
     for. The caller's [executed_runtime_id] covers a turn that has no run.
     Neither touches [runtime_id]: that is the keeper's lane whatever came
     back. *)
  let executed_runtime_id =
    match result with
    | Some run -> Some run.runtime_id
    | None -> executed_runtime_id
  in
  `Assoc
    [ ( "runtime_id"
      , Json_encode.string_opt
          (Result.to_option (runtime_route ~keeper_name:meta.name)) )
    ; ("executed_runtime_id", Json_encode.string_opt executed_runtime_id)
    ; ("selected_model", `Null)
    ]

let redacted_runtime_attempt_to_json
    (attempt : Runtime_observation.runtime_attempt) : Yojson.Safe.t =
  `Assoc
    [ "attempt_index", `Int attempt.attempt_index
    ; ( "latency_ms", Json_encode.int_opt attempt.latency_ms )
    ; ( "error", Json_encode.string_opt attempt.error )
    ]
;;

let redacted_runtime_observation_to_json
    (obs : Runtime_observation.runtime_observation) : Yojson.Safe.t =
  let fields =
    [ "runtime_id", `String obs.runtime_id
    ; "observation_id", `String obs.observation_id
    ; "host_acceptance", Runtime_observation.host_acceptance_to_json obs.host_acceptance
    ; "execution_evidence", Runtime_observation.execution_evidence_to_json obs.execution_evidence
    ; "selected_model", `Null
    ; ( "attempts"
      , `List (List.map redacted_runtime_attempt_to_json obs.attempts) )
    ; "attempt_details_available", `Bool obs.attempt_details_available
    ; "attempt_details_source", `String obs.attempt_details_source
    ]
  in
  match obs.codex_session with
  | None -> `Assoc fields
  | Some (Codex_start reason) ->
    `Assoc (("codex_start", `String (Runtime_observation.codex_start_to_string reason)) :: fields)
  | Some (Codex_resume delivery) ->
    `Assoc (("codex_resume", Runtime_prompt_delivery.to_json delivery) :: fields)
;;

let tool_surface_json (result : Keeper_agent_run.run_result option) =
  `Assoc
    [ ( "turn_lane",
        match result with
        | Some r -> Keeper_agent_tool_surface.turn_lane_to_yojson r.tool_surface.turn_lane
        | None -> `Null )
    ]
